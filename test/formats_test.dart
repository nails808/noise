import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:noise/audio_analysis.dart';
import 'package:noise/audio_codec.dart';
import 'package:noise/batch.dart';
import 'package:noise/ffmpeg.dart';
import 'package:noise/store.dart';
import 'package:path/path.dart' as p;

const requiredFormats = ['wav', 'mp3', 'flac', 'aiff', 'aif', 'm4a'];

/// 2 s stereo 44.1 kHz: 440/220 Hz sine + clicks every 0.5 s (120 BPM).
List<Float64List> fixtureChannels() {
  const rate = 44100;
  final left = Float64List(rate * 2);
  final right = Float64List(rate * 2);
  for (var i = 0; i < left.length; i++) {
    left[i] = 0.3 * math.sin(2 * math.pi * 440 * i / rate);
    right[i] = 0.3 * math.sin(2 * math.pi * 220 * i / rate);
    final sinceClick = i % (rate ~/ 2);
    if (sinceClick < 2000) {
      final click = 0.6 * math.exp(-sinceClick / 300);
      left[i] += click;
      right[i] += click;
    }
  }
  return [left, right];
}

/// Hand-built AIFC so sowt/fl32/24-bit/8-bit decoding is verified
/// with no FFmpeg involved.
Uint8List buildAifc({
  required String compression,
  required int bits,
  required List<int> sampleBytes,
  int channels = 1,
  int sampleRate = 44100,
}) {
  final frames = sampleBytes.length ~/ (channels * ((bits / 8).ceil()));
  final body = BytesBuilder();
  void str(String s) => body.add(s.codeUnits);
  void u32(int v) =>
      body.add((ByteData(4)..setUint32(0, v, Endian.big)).buffer.asUint8List());
  str('AIFC');
  str('FVER');
  u32(4);
  u32(0xA2805140);
  str('COMM');
  u32(24);
  final comm = ByteData(18)
    ..setInt16(0, channels, Endian.big)
    ..setUint32(2, frames, Endian.big)
    ..setInt16(6, bits, Endian.big);
  body.add(comm.buffer.asUint8List().sublist(0, 8));
  // 44100 as 80-bit extended: exponent 0x400E, mantissa 0xAC4400...
  body.add([0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0]);
  assert(sampleRate == 44100);
  str(compression);
  body.add([0, 0]); // empty compression name (pstring + pad)
  str('SSND');
  u32(8 + sampleBytes.length);
  u32(0);
  u32(0);
  body.add(sampleBytes);
  if (sampleBytes.length.isOdd) body.addByte(0);
  final bodyBytes = body.toBytes();
  return (BytesBuilder()
        ..add('FORM'.codeUnits)
        ..add(
          (ByteData(
            4,
          )..setUint32(0, bodyBytes.length, Endian.big)).buffer.asUint8List(),
        )
        ..add(bodyBytes))
      .toBytes();
}

void main() {
  late Directory tempDir;
  late bool hasFfmpeg;
  final fixturePaths = <String, String>{};

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('noise-formats-');
    hasFfmpeg = await ffmpegAvailable();
    if (!hasFfmpeg) return;
    final wavPath = p.join(tempDir.path, 'fixture_loop.wav');
    await File(wavPath).writeAsBytes(encodeWav16(fixtureChannels(), 44100));
    fixturePaths['wav'] = wavPath;
    final conversions = <String, List<String>>{
      'mp3': ['-c:a', 'libmp3lame', '-b:a', '320k'],
      'flac': ['-c:a', 'flac'],
      'm4a': ['-c:a', 'aac', '-b:a', '256k'],
      'aiff': ['-c:a', 'pcm_s16be'],
      'aif': ['-c:a', 'pcm_s16be'],
    };
    for (final entry in conversions.entries) {
      final out = p.join(tempDir.path, 'fixture_loop.${entry.key}');
      final result = await Process.run(locateFfmpeg(), [
        '-v',
        'error',
        '-y',
        '-i',
        wavPath,
        ...entry.value,
        out,
      ]);
      expect(
        result.exitCode,
        0,
        reason: 'fixture ${entry.key}: ${result.stderr}',
      );
      fixturePaths[entry.key] = out;
    }
  });

  tearDownAll(() async {
    ffmpegPathOverride = null;
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  void requireFfmpeg() {
    if (!hasFfmpeg) {
      markTestSkipped('FFmpeg not available (CI provides it)');
    }
  }

  group('pure Dart AIFF', () {
    test('encode/decode round trip with metadata', () {
      final bytes = encodeAiff16(
        fixtureChannels(),
        44100,
        metadata: const AudioMetadata(title: 'loop', comment: 'kick'),
      );
      final decoded = decodeAiff(bytes)!;
      expect(decoded.sampleRate, 44100);
      expect(decoded.channels, 2);
      expect(decoded.durationSec, closeTo(2, 0.01));
      expect(peakDb(decoded.mono), greaterThan(-12));
      expect(String.fromCharCodes(bytes), contains('NAME'));
    });

    test('decodes sowt little-endian AIFC', () {
      // Samples: 0, +0.5, -0.5, ~+1 as little-endian int16.
      final data = ByteData(8)
        ..setInt16(0, 0, Endian.little)
        ..setInt16(2, 16384, Endian.little)
        ..setInt16(4, -16384, Endian.little)
        ..setInt16(6, 32767, Endian.little);
      final decoded = decodeAiff(
        buildAifc(
          compression: 'sowt',
          bits: 16,
          sampleBytes: data.buffer.asUint8List(),
        ),
      )!;
      expect(decoded.sampleRate, 44100);
      expect(decoded.mono[1], closeTo(0.5, 0.001));
      expect(decoded.mono[2], closeTo(-0.5, 0.001));
      expect(decoded.mono[3], closeTo(1, 0.001));
    });

    test('decodes fl32, 24-bit and 8-bit AIFC/AIFF samples', () {
      final fl = ByteData(8)
        ..setFloat32(0, 0.25, Endian.big)
        ..setFloat32(4, -0.75, Endian.big);
      final flDecoded = decodeAiff(
        buildAifc(
          compression: 'fl32',
          bits: 32,
          sampleBytes: fl.buffer.asUint8List(),
        ),
      )!;
      expect(flDecoded.mono[0], closeTo(0.25, 0.001));
      expect(flDecoded.mono[1], closeTo(-0.75, 0.001));

      // 24-bit big-endian: +0.5 = 0x400000, -1 = 0x800000.
      final int24 = decodeAiff(
        buildAifc(
          compression: 'NONE',
          bits: 24,
          sampleBytes: [0x40, 0x00, 0x00, 0x80, 0x00, 0x00],
        ),
      )!;
      expect(int24.mono[0], closeTo(0.5, 0.001));
      expect(int24.mono[1], closeTo(-1, 0.001));

      // 8-bit signed: 64 -> +0.5, -128 -> -1.
      final int8 = decodeAiff(
        buildAifc(compression: 'NONE', bits: 8, sampleBytes: [64, 128]),
      )!;
      expect(int8.mono[0], closeTo(0.5, 0.01));
      expect(int8.mono[1], closeTo(-1, 0.01));
    });

    test('rejects non-AIFF and unknown compression', () {
      expect(decodeAiff(Uint8List.fromList([1, 2, 3, 4])), isNull);
      expect(
        decodeAiff(
          buildAifc(compression: 'ima4', bits: 16, sampleBytes: [0, 0]),
        ),
        isNull,
      );
    });

    test('WAV pipe header (0xFFFFFFFF sizes) still decodes', () {
      final bytes = encodeWav16(fixtureChannels(), 44100);
      final patched = Uint8List.fromList(bytes);
      final bd = ByteData.sublistView(patched);
      bd.setUint32(4, 0xFFFFFFFF, Endian.little); // RIFF size
      // data chunk is last: size field 4 bytes before sample data.
      final dataSizeOffset = bytes.length - 44100 * 2 * 2 * 2 - 4;
      bd.setUint32(dataSizeOffset, 0xFFFFFFFF, Endian.little);
      final decoded = decodeWav(patched)!;
      expect(decoded.durationSec, closeTo(2, 0.01));
      expect(decoded.channels, 2);
    });
  });

  group('ffmpeg location', () {
    test('NOISE_FFMPEG env wins', () {
      expect(
        locateFfmpeg(environment: {'NOISE_FFMPEG': '/opt/ff/ffmpeg'}),
        '/opt/ff/ffmpeg',
      );
    });

    test('macOS bundle Resources and Windows exe folder', () async {
      final dir = await Directory.systemTemp.createTemp('noise-locate-');
      addTearDown(() => dir.delete(recursive: true));
      final macosDir = Directory(
        p.join(dir.path, 'noise.app', 'Contents', 'MacOS'),
      );
      final resources = Directory(
        p.join(dir.path, 'noise.app', 'Contents', 'Resources'),
      );
      await macosDir.create(recursive: true);
      await resources.create(recursive: true);
      final bundled = File(p.join(resources.path, 'ffmpeg'));
      await bundled.writeAsString('');
      expect(
        locateFfmpeg(
          environment: const {},
          executablePath: p.join(macosDir.path, 'noise'),
          isWindows: false,
          isMacOS: true,
        ),
        bundled.path,
      );

      final winExe = File(p.join(dir.path, 'ffmpeg.exe'));
      await winExe.writeAsString('');
      expect(
        locateFfmpeg(
          environment: const {},
          executablePath: p.join(dir.path, 'noise.exe'),
          isWindows: true,
          isMacOS: false,
        ),
        winExe.path,
      );
    });
  });

  group('multi-format decode + analysis', () {
    for (final format in requiredFormats) {
      test('$format decodes and analyses', () async {
        requireFfmpeg();
        if (!hasFfmpeg) return;
        final path = fixturePaths[format]!;
        final decoded = await decodeAudioFile(path);
        expect(decoded, isNotNull, reason: format);
        expect(decoded!.sampleRate, 44100, reason: format);
        expect(decoded.channels, 2, reason: format);
        // MP3/AAC encoder delay + padding adds a few tens of ms.
        expect(decoded.durationSec, closeTo(2, 0.15), reason: format);
        expect(computePeaks(decoded.mono).reduce(math.max), greaterThan(0.1));
        expect(loudnessDb(decoded.mono), inInclusiveRange(-30, 0));

        final sample = await analyseFile(path);
        expect(sample.durationSec, closeTo(2, 0.15), reason: format);
        expect(sample.peaks.length, 120, reason: format);
        expect(sample.features.length, 10, reason: format);
        expect(sample.loudnessDb, inInclusiveRange(-30, 0), reason: format);
        expect(sample.type, 'loop', reason: format);
      });
    }

    test('uppercase extensions decode', () async {
      requireFfmpeg();
      if (!hasFfmpeg) return;
      for (final format in ['mp3', 'flac', 'm4a', 'aiff']) {
        final upper = p.join(tempDir.path, 'UPPER.${format.toUpperCase()}');
        await File(fixturePaths[format]!).copy(upper);
        final decoded = await decodeAudioFile(upper);
        expect(decoded, isNotNull, reason: upper);
        expect(decoded!.durationSec, closeTo(2, 0.15), reason: upper);
      }
    });

    test('decodeAudioBytes works for mp3/flac/m4a/aiff', () async {
      requireFfmpeg();
      if (!hasFfmpeg) return;
      for (final format in ['mp3', 'flac', 'm4a', 'aiff']) {
        final bytes = await File(fixturePaths[format]!).readAsBytes();
        final decoded = await decodeAudioBytes(bytes, '.$format');
        expect(decoded, isNotNull, reason: format);
        expect(decoded!.durationSec, closeTo(2, 0.15), reason: format);
      }
    });
  });

  group('multi-format batch', () {
    test('batch to each output format re-decodes at target rate', () async {
      requireFfmpeg();
      if (!hasFfmpeg) return;
      final source = await decodeAudioFile(fixturePaths['mp3']!);
      expect(source, isNotNull);
      // OGG needs libvorbis, which not every FFmpeg build ships;
      // the required six formats must always work.
      final encoders = await Process.run(locateFfmpeg(), [
        '-hide_banner',
        '-encoders',
      ]);
      final formats = [
        ...requiredFormats,
        'aac',
        if ('${encoders.stdout}'.contains('libvorbis')) 'ogg',
      ];
      for (final format in formats) {
        final (bytes, rate, resolved) = await processAudio(
          source!,
          BatchOptions(
            trimSilence: true,
            normaliseLoudness: true,
            targetLoudnessDb: -14,
            targetSampleRate: 48000,
            outputFormat: format,
          ),
          sourceFormat: 'mp3',
          metadata: metadataForSample(
            name: 'fixture_loop',
            tags: ['kick', 'loop'],
            bpm: 120,
            musicalKey: 'Am',
          ),
        );
        expect(resolved, format);
        expect(rate, 48000);
        final outPath = p.join(tempDir.path, 'batch-out.$format');
        await File(outPath).writeAsBytes(bytes);
        final decoded = await decodeAudioFile(outPath);
        expect(decoded, isNotNull, reason: format);
        expect(decoded!.sampleRate, 48000, reason: format);
        expect(decoded.durationSec, closeTo(2, 0.2), reason: format);
        expect(loudnessDb(decoded.mono), closeTo(-14, 2.5), reason: format);
        if (['mp3', 'flac', 'm4a'].contains(format)) {
          final probe = await Process.run(locateFfmpeg(), [
            '-i',
            outPath,
            '-f',
            'null',
            '-',
          ]);
          expect(
            '${probe.stderr}',
            contains('fixture_loop'),
            reason: '$format title metadata',
          );
        }
      }
    });

    test('keep-original preserves format incl. .aif', () async {
      requireFfmpeg();
      if (!hasFfmpeg) return;
      for (final format in requiredFormats) {
        final source = await decodeAudioFile(fixturePaths[format]!);
        final (bytes, _, resolved) = await processAudio(
          source!,
          BatchOptions(outputFormat: 'keep'),
          sourceFormat: format,
        );
        expect(resolved, format);
        final decoded = await decodeAudioBytes(bytes, format);
        expect(decoded, isNotNull, reason: format);
        expect(decoded!.durationSec, closeTo(2, 0.15), reason: format);
      }
    });

    test('trim/normalise/mono work for every input format', () async {
      requireFfmpeg();
      if (!hasFfmpeg) return;
      for (final format in requiredFormats) {
        final source = await decodeAudioFile(fixturePaths[format]!);
        final (bytes, _, _) = await processAudio(
          source!,
          BatchOptions(
            trimSilence: true,
            normalisePeak: true,
            targetPeakDb: -1,
            mono: true,
            outputFormat: 'wav',
          ),
          sourceFormat: format,
        );
        final decoded = decodeWav(bytes)!;
        expect(decoded.channels, 1, reason: format);
        expect(decoded.durationSec, closeTo(2, 0.2), reason: format);
        expect(peakDb(decoded.mono), closeTo(-1, 1.5), reason: format);
      }
    });
  });

  group('missing ffmpeg fallback', () {
    test('analysis falls back to heuristics, encode reports error', () async {
      final fake = File(p.join(tempDir.path, 'Kick_Loop_128bpm_F#m.mp3'));
      await fake.writeAsBytes([0, 1, 2, 3, 4, 5]);
      ffmpegPathOverride = p.join(tempDir.path, 'no-such-ffmpeg');
      addTearDown(() => ffmpegPathOverride = null);
      expect(await ffmpegAvailable(), isFalse);
      expect(await decodeAudioFile(fake.path), isNull);
      final sample = await analyseFile(fake.path);
      expect(sample.bpm, 128);
      expect(sample.musicalKey, 'F#m');
      expect(sample.tags, contains('kick'));
      expect(sample.durationSec, 0);
      // WAV/AIFF still work without FFmpeg.
      final wav = await decodeAudioBytes(
        encodeWav16(fixtureChannels(), 44100),
        'wav',
      );
      expect(wav, isNotNull);
      await expectLater(
        processAudio(
          wav!,
          BatchOptions(outputFormat: 'mp3'),
          sourceFormat: 'wav',
        ),
        throwsA(isA<FfmpegException>()),
      );
      // ...but batch to WAV/AIFF succeeds.
      final (aiffBytes, _, resolved) = await processAudio(
        wav,
        BatchOptions(outputFormat: 'aiff'),
        sourceFormat: 'wav',
      );
      expect(resolved, 'aiff');
      expect(decodeAiff(aiffBytes), isNotNull);
    });
  });
}

import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:noise/audio_analysis.dart';
import 'package:noise/batch.dart';
import 'package:noise/licence.dart';
import 'package:noise/models.dart';
import 'package:noise/store.dart';

Float64List sine(double freq, int rate, double seconds, [double amp = 0.5]) {
  final n = (rate * seconds).floor();
  final out = Float64List(n);
  for (var i = 0; i < n; i++) {
    out[i] = amp * math.sin(2 * math.pi * freq * i / rate);
  }
  return out;
}

void main() {
  group('wav codec', () {
    test('round trips 16-bit stereo', () {
      final left = sine(440, 44100, 0.5);
      final right = sine(220, 44100, 0.5);
      final bytes = encodeWav16([left, right], 44100);
      final wav = decodeWav(bytes)!;
      expect(wav.sampleRate, 44100);
      expect(wav.channels, 2);
      expect(wav.durationSec, closeTo(0.5, 0.01));
      expect(peakDb(wav.mono), greaterThan(-12));
    });
    test('rejects non-wav', () {
      expect(decodeWav(Uint8List.fromList([1, 2, 3, 4])), isNull);
    });
  });

  group('heuristics', () {
    test('parses bpm key type tags from filename', () {
      final h = heuristicsFromName('/packs/Techno/Loop_Kick_128bpm_F#m.wav', 4);
      expect(h.bpm, 128);
      expect(h.musicalKey, 'F#m');
      expect(h.type, 'loop');
      expect(h.tags, contains('kick'));
    });
    test('one-shot by duration', () {
      final h = heuristicsFromName('/x/snare_hit.wav', 0.3);
      expect(h.type, 'one-shot');
      expect(h.tags, contains('snare'));
    });
  });

  group('analysis', () {
    test('key detection finds A minor-ish content', () {
      // A minor arpeggio-ish mix: A C E
      final rate = 22050;
      final mix = Float64List(rate * 2);
      for (final f in [220.0, 261.63, 329.63]) {
        final s = sine(f, rate, 2, 0.25);
        for (var i = 0; i < mix.length; i++) {
          mix[i] += s[i];
        }
      }
      final (key, conf) = estimateKey(mix, rate);
      expect(key, isNotNull);
      expect(conf, greaterThan(0));
    });
    test('peaks and loudness', () {
      final s = sine(440, 44100, 1, 0.5);
      expect(computePeaks(s).length, 120);
      expect(loudnessDb(s), closeTo(-9, 1.5));
    });
    test('feature distance zero for identical', () {
      final s = sine(440, 44100, 1);
      final f = featureVector(s, 44100, 1);
      expect(featureDistance(f, f), 0);
    });
  });

  group('batch', () {
    test('trim silence', () {
      final data = Float64List.fromList([
        ...List.filled(100, 0.0),
        ...List.filled(100, 0.5),
        ...List.filled(100, 0.0),
      ]);
      final trimmed = trimSilence([data], -50);
      expect(trimmed[0].length, 100);
    });
    test('normalise loudness raises quiet file', () {
      final quiet = sine(440, 44100, 0.5, 0.01);
      final wav = WavData(44100, 1, quiet, [quiet]);
      final (bytes, _) = processWav(
        wav,
        BatchOptions(normaliseLoudness: true, targetLoudnessDb: -14),
      );
      final out = decodeWav(bytes)!;
      expect(loudnessDb(out.mono), closeTo(-14, 1.5));
    });
    test('rename pattern', () {
      expect(
        renderRenamePattern(
          '{pack}_{name}_{bpm}_{key}_{index}',
          name: 'Kick',
          bpm: 128,
          musicalKey: 'F#m',
          type: 'loop',
          index: 3,
          pack: 'Techno',
        ),
        'Techno_Kick_128_F#m_003',
      );
    });
    test('resample changes length', () {
      final s = sine(440, 44100, 1);
      final out = resample([s], 44100, 22050);
      expect(out[0].length, closeTo(22050, 2));
    });
  });

  group('library', () {
    test('json round trip preserves licence + usage', () {
      final lib = Library();
      lib.packs.add(
        Pack(
          id: 'p1',
          name: 'Techno',
          sourceStore: 'Splice',
          licenceType: 'royalty-free',
        ),
      );
      lib.samples.add(
        SampleItem(
          id: 's1',
          path: '/x/kick.wav',
          name: 'kick',
          hash: 'abc',
          packId: 'p1',
          tags: ['kick'],
        ),
      );
      lib.projects.add(Project(id: 'pr1', name: 'Release', sampleIds: ['s1']));
      final restored = Library.decode(lib.encode());
      expect(restored.packs.first.sourceStore, 'Splice');
      expect(restored.projects.first.sampleIds, ['s1']);
      expect(
        proofDossierCsv(restored, restored.projects.first),
        contains('Splice'),
      );
      expect(
        proofDossierHtml(restored, restored.projects.first),
        contains('licence proof'),
      );
    });
    test('duplicate groups by hash', () {
      final lib = Library();
      lib.samples.addAll([
        SampleItem(id: '1', path: '/a.wav', name: 'a', hash: 'h1'),
        SampleItem(id: '2', path: '/b.wav', name: 'b', hash: 'h1'),
        SampleItem(id: '3', path: '/c.wav', name: 'c', hash: 'h2'),
      ]);
      expect(duplicateGroups(lib).length, 1);
    });
    test('semantic search expansion', () {
      final s = SampleItem(
        id: '1',
        path: '/x.wav',
        name: 'loop1',
        tags: ['bass', 'loop'],
      );
      expect(matchesSearch(s, 'dark driving', null), isTrue);
      expect(matchesSearch(s, 'bright piano', null), isFalse);
    });
  });

  group('licence', () {
    test('grace period', () {
      final state = LicenceState(
        serial: 'ABC-123',
        lastValidatedAt: DateTime.now().subtract(const Duration(days: 3)),
      );
      expect(state.withinGrace, isTrue);
      state.lastValidatedAt = DateTime.now().subtract(const Duration(days: 9));
      expect(state.withinGrace, isFalse);
    });
    test('7-day trial expiry', () {
      final fresh = LicenceState(firstLaunchAt: DateTime.now());
      expect(fresh.inTrial, isTrue);
      expect(fresh.trialDaysRemaining, 7);
      final old = LicenceState(
        firstLaunchAt: DateTime.now().subtract(const Duration(days: 8)),
      );
      expect(old.inTrial, isFalse);
      expect(old.trialExpired, isTrue);
      expect(old.trialDaysRemaining, 0);
    });
    test('machine id is sha256 hex', () async {
      final id = await LicenceService.computeMachineId();
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(id), isTrue);
    });
  });
}

// trial tests appended in licence group via separate main check

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'audio_analysis.dart';

/// Bundled FFmpeg sidecar: decodes MP3/FLAC/M4A (plus OGG/AAC and any
/// compressed AIFC the pure-Dart decoder rejects) and encodes
/// MP3/FLAC/M4A/OGG/AAC for batch output. WAV and AIFF stay pure Dart
/// (see audio_analysis.dart); audio_codec.dart routes between them.
///
/// Binary lookup order:
///   1. $NOISE_FFMPEG (dev/CI override)
///   2. beside the executable — Windows: ffmpeg.exe in the exe folder;
///      macOS: ../Resources/ffmpeg inside the .app bundle
///   3. `ffmpeg` on PATH (dev machines)
class FfmpegException implements Exception {
  final String message;
  FfmpegException(this.message);
  @override
  String toString() => 'FFmpeg: $message';
}

/// Test hook: force a specific binary (e.g. a nonexistent path to
/// exercise the missing-FFmpeg fallback). Null in production.
String? ffmpegPathOverride;

String locateFfmpeg({
  Map<String, String>? environment,
  String? executablePath,
  bool? isWindows,
  bool? isMacOS,
}) {
  if (ffmpegPathOverride != null) return ffmpegPathOverride!;
  final env = environment ?? Platform.environment;
  final fromEnv = env['NOISE_FFMPEG'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  final exe = executablePath ?? Platform.resolvedExecutable;
  final exeDir = p.dirname(exe);
  final windows = isWindows ?? Platform.isWindows;
  final macos = isMacOS ?? Platform.isMacOS;
  final candidates = <String>[
    if (windows) p.join(exeDir, 'ffmpeg.exe'),
    if (macos) p.normalize(p.join(exeDir, '..', 'Resources', 'ffmpeg')),
    p.join(exeDir, windows ? 'ffmpeg.exe' : 'ffmpeg'),
  ];
  for (final candidate in candidates) {
    if (File(candidate).existsSync()) return candidate;
  }
  return windows ? 'ffmpeg.exe' : 'ffmpeg';
}

String? _availableFor;
Future<bool>? _availableFuture;

/// True when the located binary actually runs. Cached per path.
Future<bool> ffmpegAvailable() {
  final path = locateFfmpeg();
  if (_availableFor != path || _availableFuture == null) {
    _availableFor = path;
    _availableFuture = () async {
      try {
        final result = await Process.run(path, [
          '-version',
        ]).timeout(const Duration(seconds: 15));
        return result.exitCode == 0;
      } catch (_) {
        return false;
      }
    }();
  }
  return _availableFuture!;
}

class _RunResult {
  final int exitCode;
  final Uint8List stdout;
  final String stderr;
  _RunResult(this.exitCode, this.stdout, this.stderr);
}

Future<_RunResult> _runFfmpeg(
  List<String> args, {
  Uint8List? stdinBytes,
}) async {
  final binary = locateFfmpeg();
  Process process;
  try {
    process = await Process.start(binary, args);
  } on ProcessException catch (e) {
    throw FfmpegException(
      'could not run "$binary" (${e.message}). The bundled FFmpeg '
      'sidecar may be missing; WAV/AIFF still work without it.',
    );
  }
  final stdoutBuilder = BytesBuilder();
  final stderrBuilder = StringBuffer();
  final stdoutDone = process.stdout.listen(stdoutBuilder.add).asFuture<void>();
  final stderrDone = process.stderr
      .transform(utf8.decoder)
      .listen(stderrBuilder.write)
      .asFuture<void>();
  if (stdinBytes != null) {
    try {
      // Feed in chunks so a fast-exiting ffmpeg surfaces as a caught
      // broken pipe instead of an unhandled async error.
      const chunk = 256 * 1024;
      for (var i = 0; i < stdinBytes.length; i += chunk) {
        final end = i + chunk > stdinBytes.length
            ? stdinBytes.length
            : i + chunk;
        process.stdin.add(Uint8List.sublistView(stdinBytes, i, end));
        await process.stdin.flush();
      }
    } catch (_) {
      // Broken pipe: ffmpeg exited early; its stderr explains why.
    }
  }
  try {
    await process.stdin.close();
  } catch (_) {}
  int exitCode;
  try {
    exitCode = await process.exitCode.timeout(const Duration(minutes: 10));
  } on TimeoutException {
    process.kill(ProcessSignal.sigkill);
    throw FfmpegException('timed out after 10 minutes');
  }
  await stdoutDone;
  await stderrDone;
  return _RunResult(
    exitCode,
    stdoutBuilder.toBytes(),
    stderrBuilder.toString(),
  );
}

String _stderrTail(String stderr) {
  final lines = stderr.trim().split('\n');
  return lines.length <= 3
      ? stderr.trim()
      : lines.sublist(lines.length - 3).join('\n');
}

/// Decode any FFmpeg-readable audio file to PCM. FFmpeg emits WAV
/// (pcm_f32le) on stdout; the header sizes are 0xFFFFFFFF because a
/// pipe cannot seek, which [decodeWav] now handles by reading the
/// data chunk to end-of-stream.
Future<PcmData?> ffmpegDecodeFile(String path) async {
  final result = await _runFfmpeg([
    '-v',
    'error',
    '-nostdin',
    '-i',
    path,
    '-vn',
    '-map',
    '0:a:0',
    '-f',
    'wav',
    '-c:a',
    'pcm_f32le',
    'pipe:1',
  ]);
  if (result.exitCode != 0 || result.stdout.isEmpty) {
    throw FfmpegException(
      'could not decode ${p.basename(path)}: ${_stderrTail(result.stderr)}',
    );
  }
  return decodeWav(result.stdout);
}

/// Decode in-memory bytes. Written to a temp file first: container
/// demuxers (MP4/M4A especially, moov atom at end of file) need a
/// seekable input, which a stdin pipe is not.
Future<PcmData?> ffmpegDecodeBytes(Uint8List bytes, String extension) async {
  final dir = await Directory.systemTemp.createTemp('noise-decode-');
  try {
    final ext = extension.startsWith('.') ? extension : '.$extension';
    final file = File(p.join(dir.path, 'input$ext'));
    await file.writeAsBytes(bytes, flush: true);
    return await ffmpegDecodeFile(file.path);
  } finally {
    try {
      await dir.delete(recursive: true);
    } catch (_) {}
  }
}

/// Codec arguments per output format. WAV/AIFF are pure Dart and only
/// listed here for completeness if a caller insists on FFmpeg.
List<String> _codecArgs(String format, {bool mp3Fallback = false}) {
  switch (format) {
    case 'mp3':
      return mp3Fallback
          ? ['-c:a', 'libshine', '-b:a', '320k', '-id3v2_version', '3']
          : ['-c:a', 'libmp3lame', '-b:a', '320k', '-id3v2_version', '3'];
    case 'flac':
      return ['-c:a', 'flac'];
    case 'm4a':
      return ['-c:a', 'aac', '-b:a', '256k', '-movflags', '+faststart'];
    case 'aac':
      return ['-c:a', 'aac', '-b:a', '256k', '-f', 'adts'];
    case 'ogg':
      return ['-c:a', 'libvorbis', '-q:a', '6'];
    case 'aiff':
    case 'aif':
      return ['-c:a', 'pcm_s16be'];
    case 'wav':
      return ['-c:a', 'pcm_s16le'];
    default:
      throw FfmpegException('unsupported output format "$format"');
  }
}

List<String> _metadataArgs(AudioMetadata? metadata) {
  if (metadata == null || metadata.isEmpty) return const [];
  String clean(String s) => s.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
  return [
    if (metadata.title != null && metadata.title!.isNotEmpty) ...[
      '-metadata',
      'title=${clean(metadata.title!)}',
    ],
    if (metadata.comment != null && metadata.comment!.isNotEmpty) ...[
      '-metadata',
      'comment=${clean(metadata.comment!)}',
    ],
  ];
}

/// Encode interleaved PCM to [format] (mp3/flac/m4a/aac/ogg/aiff/wav).
/// Raw f32le PCM is piped via stdin; output goes to a temp file so
/// muxers that need seeking (MP4 faststart, FLAC metadata) produce
/// proper files, then the bytes are returned.
Future<Uint8List> ffmpegEncode(
  List<Float64List> channels,
  int sampleRate,
  String format, {
  AudioMetadata? metadata,
}) async {
  final ch = channels.length;
  final frames = ch == 0 ? 0 : channels[0].length;
  final pcm = ByteData(frames * ch * 4);
  var pos = 0;
  for (var f = 0; f < frames; f++) {
    for (var c = 0; c < ch; c++) {
      pcm.setFloat32(
        pos,
        channels[c][f].clamp(-1.0, 1.0).toDouble(),
        Endian.little,
      );
      pos += 4;
    }
  }
  final pcmBytes = pcm.buffer.asUint8List();

  Future<Uint8List> attempt({bool mp3Fallback = false}) async {
    final dir = await Directory.systemTemp.createTemp('noise-encode-');
    try {
      final outFile = File(p.join(dir.path, 'output.$format'));
      final result = await _runFfmpeg([
        '-v',
        'error',
        '-y',
        '-f',
        'f32le',
        '-ar',
        '$sampleRate',
        '-ac',
        '$ch',
        '-i',
        'pipe:0',
        '-vn',
        '-map_metadata',
        '-1',
        ..._metadataArgs(metadata),
        ..._codecArgs(format, mp3Fallback: mp3Fallback),
        outFile.path,
      ], stdinBytes: pcmBytes);
      if (result.exitCode != 0 || !await outFile.exists()) {
        throw FfmpegException(
          'could not encode $format: ${_stderrTail(result.stderr)}',
        );
      }
      return await outFile.readAsBytes();
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  try {
    return await attempt();
  } on FfmpegException {
    // Some FFmpeg builds ship libshine instead of libmp3lame.
    if (format == 'mp3') return attempt(mp3Fallback: true);
    rethrow;
  }
}

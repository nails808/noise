import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'audio_analysis.dart';
import 'ffmpeg.dart';

export 'ffmpeg.dart' show FfmpegException, ffmpegAvailable, locateFfmpeg;

/// Unified multi-format decode/encode.
///
/// Required formats: WAV, MP3, FLAC, AIFF, AIF, M4A (case-insensitive
/// extensions). OGG and AAC are recognised too, as before. WAV and
/// AIFF/AIF are pure Dart; the rest go through the bundled FFmpeg
/// sidecar (ffmpeg.dart). Decoding never throws: an undecodable file
/// or a missing FFmpeg returns null and callers fall back to filename
/// heuristics. Encoding throws [FfmpegException] so batch can report
/// exactly what failed.
const supportedFormats = {
  'wav',
  'mp3',
  'flac',
  'aiff',
  'aif',
  'm4a',
  'ogg',
  'aac',
};

/// Formats offered as explicit batch output choices (plus
/// "keep original", which can also preserve .aif/.ogg/.aac).
const batchOutputFormats = ['wav', 'mp3', 'flac', 'aiff', 'm4a'];

String normalizeFormat(String extOrFormat) =>
    extOrFormat.trim().toLowerCase().replaceFirst(RegExp(r'^\.'), '');

String formatOfPath(String path) => normalizeFormat(p.extension(path));

bool isPureDartFormat(String format) =>
    const {'wav', 'aiff', 'aif'}.contains(normalizeFormat(format));

bool needsFfmpeg(String format) => !isPureDartFormat(format);

String extensionForFormat(String format) => '.${normalizeFormat(format)}';

/// Resolve a batch output choice: 'keep'/null/'' keeps the source
/// format (falling back to WAV for unknown sources); anything else
/// must be a supported format.
String resolveOutputFormat(String? requested, String sourceFormat) {
  final req = requested == null ? '' : normalizeFormat(requested);
  if (req.isEmpty || req == 'keep') {
    final source = normalizeFormat(sourceFormat);
    return supportedFormats.contains(source) ? source : 'wav';
  }
  if (!supportedFormats.contains(req)) {
    throw ArgumentError('Unsupported output format "$requested"');
  }
  return req;
}

/// Sniff WAV/AIFF magic regardless of extension (misnamed files).
PcmData? _sniffPureDart(Uint8List bytes) {
  if (bytes.length < 12) return null;
  final head = String.fromCharCodes(bytes.sublist(0, 4));
  if (head == 'RIFF') return decodeWav(bytes);
  if (head == 'FORM') return decodeAiff(bytes);
  return null;
}

Future<PcmData?> decodeAudioBytes(Uint8List bytes, String ext) async {
  final format = normalizeFormat(ext);
  try {
    switch (format) {
      case 'wav':
        return decodeWav(bytes) ?? _sniffPureDart(bytes);
      case 'aiff':
      case 'aif':
        // Compressed AIFC (ADPCM etc.) falls through to FFmpeg.
        return decodeAiff(bytes) ?? await ffmpegDecodeBytes(bytes, format);
      default:
        return _sniffPureDart(bytes) ??
            await ffmpegDecodeBytes(bytes, format.isEmpty ? 'bin' : format);
    }
  } catch (_) {
    // Missing/broken FFmpeg or corrupt file: heuristics take over.
    return _sniffPureDart(bytes);
  }
}

Future<PcmData?> decodeAudioFile(String path) async {
  final format = formatOfPath(path);
  try {
    if (isPureDartFormat(format)) {
      final bytes = await File(path).readAsBytes();
      final decoded = format == 'wav' ? decodeWav(bytes) : decodeAiff(bytes);
      if (decoded != null) return decoded;
      // e.g. compressed AIFC: let FFmpeg have a go at the real file.
      return await ffmpegDecodeFile(path);
    }
    try {
      return await ffmpegDecodeFile(path);
    } catch (_) {
      // Misnamed WAV/AIFF, or FFmpeg missing: sniff the magic bytes.
      return _sniffPureDart(await File(path).readAsBytes());
    }
  } catch (_) {
    return null;
  }
}

/// Encode processed PCM to [format]. WAV/AIFF are pure Dart (16-bit);
/// MP3 320 kbps, FLAC lossless, M4A AAC 256 kbps via FFmpeg.
Future<Uint8List> encodeAudio(
  List<Float64List> channels,
  int sampleRate,
  String format, {
  AudioMetadata? metadata,
}) async {
  final fmt = normalizeFormat(format);
  switch (fmt) {
    case 'wav':
      return encodeWav16(channels, sampleRate, metadata: metadata);
    case 'aiff':
    case 'aif':
      return encodeAiff16(channels, sampleRate, metadata: metadata);
    default:
      if (!supportedFormats.contains(fmt)) {
        throw ArgumentError('Unsupported output format "$format"');
      }
      return ffmpegEncode(channels, sampleRate, fmt, metadata: metadata);
  }
}

/// Batch metadata from a sample: title is the name, comment carries
/// tags/BPM/key so exported files stay self-describing in a DAW.
AudioMetadata metadataForSample({
  required String name,
  List<String> tags = const [],
  double? bpm,
  String? musicalKey,
}) {
  final parts = <String>[
    if (tags.isNotEmpty) tags.join(' '),
    if (bpm != null) '${bpm.round()} BPM',
    if (musicalKey != null && musicalKey.isNotEmpty) musicalKey,
  ];
  return AudioMetadata(
    title: name,
    comment: parts.isEmpty ? null : parts.join(' · '),
  );
}

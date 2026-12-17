import 'dart:math' as math;
import 'dart:typed_data';
import 'audio_analysis.dart';

/// Batch processing (gap 4): trim silence, normalise, convert, rename.
/// Operates on decoded WAV audio; output is 16-bit WAV.
class BatchOptions {
  bool trimSilence;
  double trimThresholdDb;
  bool normalisePeak;
  double targetPeakDb;
  bool normaliseLoudness;
  double targetLoudnessDb;
  int? targetSampleRate;
  bool mono;
  String renamePattern; // {name} {bpm} {key} {type} {index} {pack}
  BatchOptions({
    this.trimSilence = false,
    this.trimThresholdDb = -50,
    this.normalisePeak = false,
    this.targetPeakDb = -1,
    this.normaliseLoudness = false,
    this.targetLoudnessDb = -14,
    this.targetSampleRate,
    this.mono = false,
    this.renamePattern = '',
  });
}

List<Float64List> trimSilence(List<Float64List> channels, double thresholdDb) {
  if (channels.isEmpty || channels[0].isEmpty) return channels;
  final threshold = math.pow(10, thresholdDb / 20).toDouble();
  final frames = channels[0].length;
  var start = 0;
  var end = frames;
  bool silent(int f) => channels.every((c) => c[f].abs() <= threshold);
  while (start < frames && silent(start)) {
    start++;
  }
  while (end > start && silent(end - 1)) {
    end--;
  }
  if (start >= end) return channels;
  return channels.map((c) => Float64List.sublistView(c, start, end)).toList();
}

List<Float64List> applyGainDb(List<Float64List> channels, double gainDb) {
  final g = math.pow(10, gainDb / 20).toDouble();
  return channels.map((c) {
    final out = Float64List(c.length);
    for (var i = 0; i < c.length; i++) {
      out[i] = (c[i] * g).clamp(-1.0, 1.0);
    }
    return out;
  }).toList();
}

List<Float64List> resample(
  List<Float64List> channels,
  int fromRate,
  int toRate,
) {
  if (fromRate == toRate || channels.isEmpty) return channels;
  final ratio = toRate / fromRate;
  return channels.map((c) {
    final outLen = (c.length * ratio).floor();
    final out = Float64List(outLen);
    for (var i = 0; i < outLen; i++) {
      final pos = i / ratio;
      final idx = pos.floor();
      final frac = pos - idx;
      final a = c[idx];
      final b = idx + 1 < c.length ? c[idx + 1] : a;
      out[i] = a + (b - a) * frac;
    }
    return out;
  }).toList();
}

/// Process one WAV; returns (wavBytes, sampleRate).
(Uint8List, int) processWav(WavData wav, BatchOptions opts) {
  var channels = wav.channelData.map((c) => Float64List.fromList(c)).toList();
  var rate = wav.sampleRate;
  if (opts.trimSilence) {
    channels = trimSilence(channels, opts.trimThresholdDb);
  }
  if (opts.mono && channels.length > 1) {
    channels = [wav.mono];
    if (opts.trimSilence) {
      // Re-trim mono to match channel trim length handling.
      channels = trimSilence(channels, opts.trimThresholdDb);
    }
  }
  final monoNow = channels.length == 1 ? channels[0] : _mixdown(channels);
  if (opts.normaliseLoudness) {
    final current = loudnessDb(monoNow);
    if (current > -59) {
      channels = applyGainDb(channels, opts.targetLoudnessDb - current);
    }
  }
  if (opts.normalisePeak) {
    final current = peakDb(_mixdown(channels));
    // Peak of mixdown underestimates per-channel peak; use channel max.
    var peak = 0.0;
    for (final c in channels) {
      for (final v in c) {
        peak = math.max(peak, v.abs());
      }
    }
    final peakNow = peak <= 0 ? -60.0 : 20 * math.log(peak) / math.ln10;
    if (peakNow > -59 && current > -59) {
      channels = applyGainDb(channels, opts.targetPeakDb - peakNow);
    }
  }
  if (opts.targetSampleRate != null && opts.targetSampleRate != rate) {
    channels = resample(channels, rate, opts.targetSampleRate!);
    rate = opts.targetSampleRate!;
  }
  return (encodeWav16(channels, rate), rate);
}

Float64List _mixdown(List<Float64List> channels) {
  if (channels.isEmpty) return Float64List(0);
  final out = Float64List(channels[0].length);
  for (var i = 0; i < out.length; i++) {
    var s = 0.0;
    for (final c in channels) {
      s += c[i];
    }
    out[i] = s / channels.length;
  }
  return out;
}

/// Batch rename pattern: {name} {bpm} {key} {type} {index} {pack}
String renderRenamePattern(
  String pattern, {
  required String name,
  double? bpm,
  String? musicalKey,
  required String type,
  required int index,
  String pack = '',
}) {
  var out = pattern
      .replaceAll('{name}', name)
      .replaceAll('{bpm}', bpm == null ? '' : bpm.round().toString())
      .replaceAll('{key}', musicalKey ?? '')
      .replaceAll('{type}', type)
      .replaceAll('{index}', index.toString().padLeft(3, '0'))
      .replaceAll('{pack}', pack);
  out = out.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  out = out.replaceAll(RegExp(r'[\s_-]+'), '_');
  out = out.replaceAll(RegExp(r'^_+|_+$'), '');
  return out.isEmpty ? name : out;
}

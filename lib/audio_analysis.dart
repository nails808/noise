import 'dart:math' as math;
import 'dart:typed_data';

/// Pure-Dart WAV decoding + analysis. Non-WAV files fall back to
/// filename heuristics in [heuristicsFromName]; analysis fields stay
/// editable in the UI so wrong guesses are correctable and stick.
class WavData {
  final int sampleRate;
  final int channels;
  final Float64List mono; // normalised -1..1
  final List<Float64List> channelData;
  WavData(this.sampleRate, this.channels, this.mono, this.channelData);
  double get durationSec => sampleRate == 0 ? 0 : mono.length / sampleRate;
}

WavData? decodeWav(Uint8List bytes) {
  if (bytes.length < 44) return null;
  final bd = ByteData.sublistView(bytes);
  String tag(int o) => String.fromCharCodes(bytes.sublist(o, o + 4));
  if (tag(0) != 'RIFF' || tag(8) != 'WAVE') return null;
  var offset = 12;
  int? format, channels, sampleRate, bitsPerSample;
  int? dataStart, dataLength;
  while (offset + 8 <= bytes.length) {
    final id = tag(offset);
    final size = bd.getUint32(offset + 4, Endian.little);
    final body = offset + 8;
    if (id == 'fmt ' && size >= 16) {
      format = bd.getUint16(body, Endian.little);
      channels = bd.getUint16(body + 2, Endian.little);
      sampleRate = bd.getUint32(body + 4, Endian.little);
      bitsPerSample = bd.getUint16(body + 14, Endian.little);
      if (format == 0xFFFE && size >= 40) {
        format = bd.getUint16(body + 24, Endian.little);
      }
    } else if (id == 'data') {
      dataStart = body;
      dataLength = math.min(size, bytes.length - body);
    }
    offset = body + size + (size.isOdd ? 1 : 0);
  }
  if (format == null ||
      channels == null ||
      sampleRate == null ||
      bitsPerSample == null ||
      dataStart == null ||
      dataLength == null) {
    return null;
  }
  final bytesPerSample = (bitsPerSample / 8).ceil();
  if (bytesPerSample == 0 || channels == 0) return null;
  final frames = dataLength ~/ (bytesPerSample * channels);
  final channelData = List.generate(channels, (_) => Float64List(frames));
  final mono = Float64List(frames);
  for (var f = 0; f < frames; f++) {
    var sum = 0.0;
    for (var c = 0; c < channels; c++) {
      final pos = dataStart + (f * channels + c) * bytesPerSample;
      double v = 0;
      if (format == 3) {
        v = bitsPerSample == 64
            ? bd.getFloat64(pos, Endian.little)
            : bd.getFloat32(pos, Endian.little);
      } else if (bitsPerSample == 8) {
        v = (bytes[pos] - 128) / 128.0;
      } else if (bitsPerSample == 16) {
        v = bd.getInt16(pos, Endian.little) / 32768.0;
      } else if (bitsPerSample == 24) {
        var x = bytes[pos] | (bytes[pos + 1] << 8) | (bytes[pos + 2] << 16);
        if (x & 0x800000 != 0) x -= 0x1000000;
        v = x / 8388608.0;
      } else if (bitsPerSample == 32) {
        v = bd.getInt32(pos, Endian.little) / 2147483648.0;
      }
      channelData[c][f] = v.clamp(-1.0, 1.0);
      sum += channelData[c][f];
    }
    mono[f] = sum / channels;
  }
  return WavData(sampleRate, channels, mono, channelData);
}

Uint8List encodeWav16(List<Float64List> channels, int sampleRate) {
  final ch = channels.length;
  final frames = ch == 0 ? 0 : channels[0].length;
  final dataLen = frames * ch * 2;
  final out = BytesBuilder();
  void str(String s) => out.add(s.codeUnits);
  void u32(int v) {
    final b = ByteData(4)..setUint32(0, v, Endian.little);
    out.add(b.buffer.asUint8List());
  }

  void u16(int v) {
    final b = ByteData(2)..setUint16(0, v, Endian.little);
    out.add(b.buffer.asUint8List());
  }

  str('RIFF');
  u32(36 + dataLen);
  str('WAVE');
  str('fmt ');
  u32(16);
  u16(1);
  u16(ch);
  u32(sampleRate);
  u32(sampleRate * ch * 2);
  u16(ch * 2);
  u16(16);
  str('data');
  u32(dataLen);
  final data = ByteData(dataLen);
  var p = 0;
  for (var f = 0; f < frames; f++) {
    for (var c = 0; c < ch; c++) {
      final v = (channels[c][f].clamp(-1.0, 1.0) * 32767).round();
      data.setInt16(p, v, Endian.little);
      p += 2;
    }
  }
  out.add(data.buffer.asUint8List());
  return out.toBytes();
}

List<double> computePeaks(Float64List mono, [int buckets = 120]) {
  if (mono.isEmpty) return List.filled(buckets, 0);
  final peaks = <double>[];
  final per = mono.length / buckets;
  for (var i = 0; i < buckets; i++) {
    final start = (i * per).floor();
    final end = math.min(mono.length, ((i + 1) * per).ceil());
    var peak = 0.0;
    for (var j = start; j < end; j++) {
      peak = math.max(peak, mono[j].abs());
    }
    peaks.add(double.parse(peak.toStringAsFixed(4)));
  }
  return peaks;
}

double peakDb(Float64List mono) {
  var peak = 0.0;
  for (final v in mono) {
    peak = math.max(peak, v.abs());
  }
  return peak <= 0 ? -60 : 20 * math.log(peak) / math.ln10;
}

/// Approximate integrated loudness (RMS-based, dBFS) for matched preview.
double loudnessDb(Float64List mono) {
  if (mono.isEmpty) return -60;
  var sum = 0.0;
  for (final v in mono) {
    sum += v * v;
  }
  final rms = math.sqrt(sum / mono.length);
  return rms <= 0 ? -60 : 20 * math.log(rms) / math.ln10;
}

/// Onset-envelope autocorrelation BPM estimate. Returns (bpm, confidence).
(double?, double) estimateBpm(Float64List mono, int sampleRate) {
  if (mono.length < sampleRate) return (null, 0);
  const hop = 512;
  final frames = mono.length ~/ hop;
  final env = Float64List(frames);
  var prev = 0.0;
  for (var i = 0; i < frames; i++) {
    var e = 0.0;
    for (var j = 0; j < hop; j++) {
      final v = mono[i * hop + j];
      e += v * v;
    }
    e = math.sqrt(e / hop);
    env[i] = math.max(0, e - prev);
    prev = e;
  }
  final fps = sampleRate / hop;
  double bestScore = 0;
  double? bestBpm;
  for (var bpm = 60.0; bpm <= 200; bpm += 0.5) {
    final lag = (fps * 60 / bpm).round();
    if (lag <= 0 || lag >= frames) continue;
    var score = 0.0;
    for (var i = lag; i < frames; i++) {
      score += env[i] * env[i - lag];
    }
    score /= (frames - lag);
    // Mild preference for the 90-160 range common in electronic music.
    final weighted = score * (bpm >= 90 && bpm <= 160 ? 1.15 : 1.0);
    if (weighted > bestScore) {
      bestScore = weighted;
      bestBpm = bpm;
    }
  }
  if (bestBpm == null) return (null, 0);
  var energy = 0.0;
  for (final v in env) {
    energy += v * v;
  }
  final conf = energy == 0
      ? 0.0
      : (bestScore / (energy / frames)).clamp(0.0, 1.0).toDouble();
  return (bestBpm, conf);
}

const noteNames = [
  'C',
  'C#',
  'D',
  'D#',
  'E',
  'F',
  'F#',
  'G',
  'G#',
  'A',
  'A#',
  'B',
];
// Krumhansl-Schmuckler key profiles.
const _majorProfile = [
  6.35,
  2.23,
  3.48,
  2.33,
  4.38,
  4.09,
  2.52,
  5.19,
  2.39,
  3.66,
  2.29,
  2.88,
];
const _minorProfile = [
  6.33,
  2.68,
  3.52,
  5.38,
  2.60,
  3.53,
  2.54,
  4.75,
  3.98,
  2.69,
  3.34,
  3.17,
];

/// Chroma-based key estimate via Goertzel filters per pitch class.
/// Returns (key like "F#m" / "C", confidence).
(String?, double) estimateKey(Float64List mono, int sampleRate) {
  if (mono.length < sampleRate ~/ 2) return (null, 0);
  final chroma = Float64List(12);
  // Analyse up to 8 seconds from the middle for speed.
  final maxLen = sampleRate * 8;
  final start = mono.length > maxLen ? (mono.length - maxLen) ~/ 2 : 0;
  final len = math.min(mono.length - start, maxLen);
  for (var pc = 0; pc < 12; pc++) {
    var total = 0.0;
    for (var octave = 2; octave <= 5; octave++) {
      final midi = 12 * (octave + 1) + pc;
      final freq = 440.0 * math.pow(2, (midi - 69) / 12);
      if (freq > sampleRate / 2) continue;
      final w = 2 * math.pi * freq / sampleRate;
      final coeff = 2 * math.cos(w);
      var s0 = 0.0, s1 = 0.0, s2 = 0.0;
      for (var i = 0; i < len; i++) {
        s0 = mono[start + i] + coeff * s1 - s2;
        s2 = s1;
        s1 = s0;
      }
      total +=
          math.sqrt(math.max(0, s1 * s1 + s2 * s2 - coeff * s1 * s2)) / len;
    }
    chroma[pc] = total;
  }
  final maxC = chroma.reduce(math.max);
  if (maxC <= 0) return (null, 0);
  double corr(List<double> profile, int shift) {
    var num = 0.0, denA = 0.0, denB = 0.0;
    final meanC = chroma.reduce((a, b) => a + b) / 12;
    final meanP = profile.reduce((a, b) => a + b) / 12;
    for (var i = 0; i < 12; i++) {
      final a = chroma[(i + shift) % 12] - meanC;
      final b = profile[i] - meanP;
      num += a * b;
      denA += a * a;
      denB += b * b;
    }
    return (denA == 0 || denB == 0) ? 0 : num / math.sqrt(denA * denB);
  }

  var best = -2.0;
  String? bestKey;
  for (var shift = 0; shift < 12; shift++) {
    final maj = corr(_majorProfile, shift);
    if (maj > best) {
      best = maj;
      bestKey = noteNames[shift];
    }
    final min = corr(_minorProfile, shift);
    if (min > best) {
      best = min;
      bestKey = '${noteNames[shift]}m';
    }
  }
  return (bestKey, best.clamp(0.0, 1.0).toDouble());
}

/// Feature vector for similarity search / map: spectral-ish band energies,
/// loudness, duration, zero-crossing rate, crest factor.
List<double> featureVector(
  Float64List mono,
  int sampleRate,
  double durationSec,
) {
  if (mono.isEmpty) return List.filled(10, 0);
  // Simple one-pole band split approximations.
  double lp(double alpha) {
    var y = 0.0, e = 0.0;
    for (final v in mono) {
      y += alpha * (v - y);
      e += y * y;
    }
    return math.sqrt(e / mono.length);
  }

  final low = lp(0.02);
  final midLow = lp(0.1);
  final mid = lp(0.35);
  final total = math.sqrt(mono.fold(0.0, (a, v) => a + v * v) / mono.length);
  var zc = 0;
  for (var i = 1; i < mono.length; i++) {
    if ((mono[i] >= 0) != (mono[i - 1] >= 0)) zc++;
  }
  final peak = mono.fold(0.0, (a, v) => math.max(a, v.abs()));
  double n(double v) => total == 0 ? 0 : (v / total).clamp(0.0, 2.0).toDouble();
  return [
    n(low),
    n(midLow - low),
    n(mid - midLow),
    n(total - mid),
    (loudnessDb(mono) + 60) / 60,
    math.min(durationSec, 30) / 30,
    zc / mono.length * 10,
    total == 0 ? 0 : (peak / total / 10).clamp(0.0, 2.0).toDouble(),
    peak,
    total * 4,
  ];
}

double featureDistance(List<double> a, List<double> b) {
  if (a.isEmpty || b.isEmpty) return double.infinity;
  var sum = 0.0;
  final n = math.min(a.length, b.length);
  for (var i = 0; i < n; i++) {
    final d = a[i] - b[i];
    sum += d * d;
  }
  return math.sqrt(sum);
}

class Heuristics {
  double? bpm;
  String? musicalKey;
  String type;
  List<String> tags;
  Heuristics(this.bpm, this.musicalKey, this.type, this.tags);
}

const _tagWords = {
  'kick': 'kick',
  'bd': 'kick',
  'snare': 'snare',
  'sd': 'snare',
  'clap': 'clap',
  'hat': 'hihat',
  'hihat': 'hihat',
  'hh': 'hihat',
  'perc': 'percussion',
  'shaker': 'percussion',
  'tom': 'tom',
  'bass': 'bass',
  'sub': 'bass',
  '808': 'bass',
  'reese': 'bass',
  'synth': 'synth',
  'lead': 'lead',
  'pad': 'pad',
  'arp': 'arp',
  'chord': 'chords',
  'stab': 'stab',
  'vox': 'vocal',
  'vocal': 'vocal',
  'fx': 'fx',
  'riser': 'fx',
  'impact': 'fx',
  'sweep': 'fx',
  'loop': 'loop',
  'drum': 'drums',
  'top': 'top-loop',
  'groove': 'groove',
  'piano': 'piano',
  'guitar': 'guitar',
  'string': 'strings',
  'brass': 'brass',
  'foley': 'foley',
  'amb': 'ambience',
  'atmos': 'ambience',
  'texture': 'texture',
  'glitch': 'glitch',
};

/// Filename/path heuristics: BPM, key, loop vs one-shot, auto-tags.
/// Honest scope: rule-based tagging, not ML classification.
Heuristics heuristicsFromName(String path, double durationSec) {
  final lower = path.toLowerCase();
  final name = lower.split(RegExp(r'[/\\]')).last;
  double? bpm;
  final bpmMatch =
      RegExp(r'(\d{2,3})\s*bpm').firstMatch(lower) ??
      RegExp(r'bpm\s*(\d{2,3})').firstMatch(lower);
  if (bpmMatch != null) {
    final v = double.parse(bpmMatch.group(1)!);
    if (v >= 40 && v <= 240) bpm = v;
  }
  String? key;
  final keyMatch =
      RegExp(r'(?<![a-z])([a-g])(#|b)?\s?(maj|min|major|minor|m)?(?![a-z])')
          .allMatches(name)
          .where((m) => m.group(2) != null || m.group(3) != null)
          .firstOrNull;
  if (keyMatch != null) {
    var root = keyMatch.group(1)!.toUpperCase();
    final acc = keyMatch.group(2);
    if (acc == '#') root += '#';
    if (acc == 'b') {
      const flats = {'D': 'C#', 'E': 'D#', 'G': 'F#', 'A': 'G#', 'B': 'A#'};
      root = flats[root] ?? root;
    }
    final mode = keyMatch.group(3) ?? '';
    final minor = mode == 'm' || mode.startsWith('min');
    key = minor ? '${root}m' : root;
  }
  var type = 'unknown';
  if (lower.contains('loop') || lower.contains('groove')) {
    type = 'loop';
  } else if (lower.contains('one') && lower.contains('shot') ||
      lower.contains('oneshot') ||
      lower.contains('hit')) {
    type = 'one-shot';
  } else if (durationSec > 0) {
    type = durationSec >= 1.5 ? 'loop' : 'one-shot';
  }
  final tags = <String>{};
  final tokens = lower.split(RegExp(r'[^a-z0-9]+'));
  for (final t in tokens) {
    final mapped = _tagWords[t];
    if (mapped != null) tags.add(mapped);
  }
  if (type == 'loop') tags.add('loop');
  if (type == 'one-shot') tags.add('one-shot');
  return Heuristics(bpm, key, type, tags.toList()..sort());
}

import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'audio_analysis.dart';
import 'audio_codec.dart';
import 'models.dart';

const audioExtensions = {
  '.wav',
  '.aif',
  '.aiff',
  '.mp3',
  '.flac',
  '.ogg',
  '.m4a',
  '.aac',
};

/// JSON library store with atomic writes + rolling backup.
class LibraryStore {
  final Directory dir;
  Library library = Library();
  LibraryStore(this.dir);

  File get _file => File(p.join(dir.path, 'library.json'));
  File get _backup => File(p.join(dir.path, 'library.backup.json'));

  Future<void> load() async {
    await dir.create(recursive: true);
    if (await _file.exists()) {
      try {
        library = Library.decode(await _file.readAsString());
        return;
      } catch (_) {
        if (await _backup.exists()) {
          library = Library.decode(await _backup.readAsString());
          return;
        }
      }
    }
    library = Library();
  }

  Future<void> save() async {
    await dir.create(recursive: true);
    if (await _file.exists()) {
      await _file.copy(_backup.path);
    }
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(library.encode());
    await tmp.rename(_file.path);
  }

  Future<File> backupTo(String destPath) async {
    final f = File(destPath);
    await f.writeAsString(library.encode());
    return f;
  }

  Future<void> restoreFrom(String srcPath) async {
    library = Library.decode(await File(srcPath).readAsString());
    await save();
  }

  String exportCsv() {
    final rows = <String>[
      'name,path,type,bpm,key,favourite,rating,tags,pack,source,licence',
    ];
    String esc(String s) => '"${s.replaceAll('"', '""')}"';
    for (final s in library.samples) {
      final pack = library.packById(s.packId);
      rows.add(
        [
          esc(s.name),
          esc(s.path),
          s.type,
          s.bpm?.round().toString() ?? '',
          s.musicalKey ?? '',
          s.favourite ? '1' : '0',
          s.rating.toString(),
          esc(s.tags.join(' ')),
          esc(pack?.name ?? ''),
          esc(pack?.sourceStore ?? ''),
          esc(pack?.licenceType ?? ''),
        ].join(','),
      );
    }
    return rows.join('\n');
  }
}

String newId() =>
    DateTime.now().microsecondsSinceEpoch.toRadixString(36) +
    (DateTime.now().millisecond * 7919).toRadixString(36);

/// Scan folders recursively, analyse new files, update missing flags.
/// Returns (added, updatedMissing).
Future<(int, int)> scanRoots(
  Library library,
  List<String> roots, {
  void Function(String message)? onProgress,
}) async {
  var added = 0;
  final byPath = {for (final s in library.samples) s.path: s};
  for (final root in roots) {
    if (!library.roots.contains(root)) library.roots.add(root);
    final dir = Directory(root);
    if (!await dir.exists()) continue;
    // Each top-level folder under a root becomes a pack candidate.
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();
      if (!audioExtensions.contains(ext)) continue;
      if (byPath.containsKey(entity.path)) {
        byPath[entity.path]!.missing = false;
        continue;
      }
      onProgress?.call('Analysing ${p.basename(entity.path)}');
      final sample = await analyseFile(entity.path, root);
      // Assign pack from first folder under root.
      final rel = p.relative(entity.path, from: root);
      final parts = p.split(rel);
      if (parts.length > 1) {
        final packName = parts.first;
        var pack = library.packs.where((pk) => pk.name == packName).firstOrNull;
        if (pack == null) {
          pack = Pack(id: newId(), name: packName);
          library.packs.add(pack);
        }
        sample.packId = pack.id;
      }
      library.samples.add(sample);
      byPath[sample.path] = sample;
      added++;
    }
  }
  var missing = 0;
  for (final s in library.samples) {
    final exists = await File(s.path).exists();
    s.missing = !exists;
    if (s.missing) missing++;
  }
  return (added, missing);
}

Future<SampleItem> analyseFile(String path, [String? root]) async {
  final file = File(path);
  final bytes = await file.readAsBytes();
  final hash = sha256.convert(bytes).toString();
  final sample = SampleItem(
    id: newId(),
    path: path,
    name: p.basenameWithoutExtension(path),
    hash: hash,
    sizeBytes: bytes.length,
  );
  final ext = p.extension(path).toLowerCase();
  // WAV/AIFF decode pure-Dart from the bytes already read for hashing;
  // MP3/FLAC/M4A/OGG/AAC decode from the file via the FFmpeg sidecar.
  // If decoding fails (e.g. FFmpeg missing), duration/features stay
  // empty and filename heuristics below still populate BPM/key/tags.
  final audio = isPureDartFormat(ext)
      ? await decodeAudioBytes(bytes, ext)
      : await decodeAudioFile(path);
  if (audio != null) {
    sample.durationSec = audio.durationSec;
    sample.peaks = computePeaks(audio.mono);
    sample.loudnessDb = loudnessDb(audio.mono);
    sample.features = featureVector(
      audio.mono,
      audio.sampleRate,
      audio.durationSec,
    );
    final (bpm, bpmConf) = estimateBpm(audio.mono, audio.sampleRate);
    sample.bpm = bpm;
    sample.bpmConfidence = bpmConf;
    final (key, keyConf) = estimateKey(audio.mono, audio.sampleRate);
    sample.musicalKey = key;
    sample.keyConfidence = keyConf;
  }
  final h = heuristicsFromName(path, sample.durationSec);
  // Filename metadata wins for BPM/key when present (packs encode it).
  if (h.bpm != null) {
    sample.bpm = h.bpm;
    sample.bpmConfidence = 0.95;
  }
  if (h.musicalKey != null) {
    sample.musicalKey = h.musicalKey;
    sample.keyConfidence = 0.95;
  }
  sample.type = h.type;
  sample.tags = h.tags;
  return sample;
}

/// Exact-duplicate groups by content hash.
Map<String, List<SampleItem>> duplicateGroups(Library library) {
  final groups = <String, List<SampleItem>>{};
  for (final s in library.samples) {
    if (s.hash.isEmpty) continue;
    groups.putIfAbsent(s.hash, () => []).add(s);
  }
  groups.removeWhere((_, v) => v.length < 2);
  return groups;
}

/// Relink missing samples by searching [searchRoot] for files whose hash
/// (preferred) or name+size matches. Preserves all metadata. Returns count.
Future<int> relinkMissing(Library library, String searchRoot) async {
  final missing = library.samples.where((s) => s.missing).toList();
  if (missing.isEmpty) return 0;
  final byHash = <String, String>{};
  final byNameSize = <String, String>{};
  final dir = Directory(searchRoot);
  if (!await dir.exists()) return 0;
  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    if (!audioExtensions.contains(p.extension(entity.path).toLowerCase())) {
      continue;
    }
    final stat = await entity.stat();
    byNameSize['${p.basename(entity.path)}|${stat.size}'] = entity.path;
    try {
      final bytes = await entity.readAsBytes();
      byHash[sha256.convert(bytes).toString()] = entity.path;
    } catch (_) {}
  }
  var relinked = 0;
  for (final s in missing) {
    String? found;
    if (s.hash.isNotEmpty) found = byHash[s.hash];
    found ??= byNameSize['${p.basename(s.path)}|${s.sizeBytes}'];
    if (found != null) {
      s.path = found;
      s.missing = false;
      relinked++;
    }
  }
  return relinked;
}

/// Semantic keyword expansion for natural-language-ish search.
/// Honest scope: curated synonym mapping, not an ML embedding model.
const semanticMap = {
  'dark': ['bass', 'pad', 'texture', 'ambience'],
  'bright': ['hihat', 'lead', 'arp'],
  'punchy': ['kick', 'snare', 'clap'],
  'deep': ['bass', 'pad', 'ambience'],
  'driving': ['loop', 'groove', 'bass'],
  'percussive': ['percussion', 'kick', 'snare', 'hihat', 'tom'],
  'melodic': ['synth', 'lead', 'pad', 'chords', 'arp', 'piano'],
  'atmospheric': ['ambience', 'pad', 'texture'],
  'aggressive': ['bass', 'stab', 'glitch', 'fx'],
  'soft': ['pad', 'piano', 'ambience'],
  'vocal': ['vocal'],
  'drums': ['kick', 'snare', 'hihat', 'percussion', 'drums', 'top-loop'],
  'tops': ['top-loop', 'hihat', 'percussion'],
};

bool matchesSearch(SampleItem s, String query, Pack? pack) {
  if (query.trim().isEmpty) return true;
  final haystack = [
    s.name,
    s.type,
    s.musicalKey ?? '',
    s.bpm?.round().toString() ?? '',
    ...s.tags,
    pack?.name ?? '',
    pack?.sourceStore ?? '',
  ].join(' ').toLowerCase();
  for (final term in query.toLowerCase().split(RegExp(r'\s+'))) {
    if (term.isEmpty) continue;
    if (haystack.contains(term)) continue;
    final expanded = semanticMap[term];
    if (expanded != null && expanded.any((t) => s.tags.contains(t))) {
      continue;
    }
    return false;
  }
  return true;
}

/// Proof dossier (HTML) for a project/release: samples + licence records.
String proofDossierHtml(Library library, Project project) {
  String esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
  final rows = StringBuffer();
  for (final id in project.sampleIds) {
    final s = library.sampleById(id);
    if (s == null) continue;
    final pack = library.packById(s.packId);
    rows.writeln(
      '<tr><td>${esc(s.name)}</td>'
      '<td>${esc(pack?.name ?? '—')}</td>'
      '<td>${esc(pack?.sourceStore ?? 'Unknown')}</td>'
      '<td>${esc(pack?.licenceType ?? 'Unknown')}</td>'
      '<td>${esc(pack?.purchaseDate ?? '')}</td>'
      '<td>${esc(pack?.receiptPath ?? '')}</td>'
      '<td>${esc(s.hash.length > 12 ? s.hash.substring(0, 12) : s.hash)}</td></tr>',
    );
  }
  return '''<!DOCTYPE html><html><head><meta charset="utf-8">
<title>Licence proof — ${esc(project.name)}</title>
<style>body{font-family:Arial,sans-serif;background:#000;color:#fff;padding:40px}
h1{font-size:32px}table{border-collapse:collapse;width:100%}
td,th{border:1px solid #333;padding:8px;text-align:left}
th{color:#ff2a2a}.meta{color:#999}</style></head><body>
<h1>noise — licence proof dossier</h1>
<p class="meta">Project: ${esc(project.name)} · Release: ${esc(project.releaseDate)} ·
Generated ${DateTime.now().toIso8601String().substring(0, 10)}</p>
<table><tr><th>Sample</th><th>Pack</th><th>Source</th><th>Licence</th>
<th>Purchased</th><th>Receipt</th><th>Hash</th></tr>
$rows</table></body></html>''';
}

String proofDossierCsv(Library library, Project project) {
  final rows = <String>[
    'sample,pack,source,licence,purchase_date,receipt,hash',
  ];
  String esc(String s) => '"${s.replaceAll('"', '""')}"';
  for (final id in project.sampleIds) {
    final s = library.sampleById(id);
    if (s == null) continue;
    final pack = library.packById(s.packId);
    rows.add(
      [
        esc(s.name),
        esc(pack?.name ?? ''),
        esc(pack?.sourceStore ?? ''),
        esc(pack?.licenceType ?? ''),
        esc(pack?.purchaseDate ?? ''),
        esc(pack?.receiptPath ?? ''),
        esc(s.hash),
      ].join(','),
    );
  }
  return rows.join('\n');
}

String encodeLibraryJson(Library library) =>
    const JsonEncoder.withIndent('  ').convert(library.toJson());

/// Near-duplicate groups: same name + size, different content hash
/// (renamed or re-exported copies).
Map<String, List<SampleItem>> nearDuplicateGroups(Library library) {
  final groups = <String, List<SampleItem>>{};
  for (final s in library.samples) {
    groups
        .putIfAbsent('${s.name.toLowerCase()}|${s.sizeBytes}', () => [])
        .add(s);
  }
  groups.removeWhere(
    (_, v) => v.length < 2 || v.map((e) => e.hash).toSet().length < 2,
  );
  return groups;
}

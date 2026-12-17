import 'dart:convert';

class SampleItem {
  String id;
  String path;
  String name;
  String hash;
  int sizeBytes;
  double durationSec;
  double? bpm;
  double bpmConfidence;
  String? musicalKey;
  double keyConfidence;
  String type; // loop | one-shot | unknown
  bool favourite;
  int rating;
  List<String> tags;
  String? packId;
  List<double> peaks;
  List<double> features;
  double loudnessDb;
  bool missing;
  DateTime addedAt;

  SampleItem({
    required this.id,
    required this.path,
    required this.name,
    this.hash = '',
    this.sizeBytes = 0,
    this.durationSec = 0,
    this.bpm,
    this.bpmConfidence = 0,
    this.musicalKey,
    this.keyConfidence = 0,
    this.type = 'unknown',
    this.favourite = false,
    this.rating = 0,
    List<String>? tags,
    this.packId,
    List<double>? peaks,
    List<double>? features,
    this.loudnessDb = -14,
    this.missing = false,
    DateTime? addedAt,
  }) : tags = tags ?? [],
       peaks = peaks ?? [],
       features = features ?? [],
       addedAt = addedAt ?? DateTime.now();

  Map<String, dynamic> toJson() => {
    'id': id,
    'path': path,
    'name': name,
    'hash': hash,
    'sizeBytes': sizeBytes,
    'durationSec': durationSec,
    'bpm': bpm,
    'bpmConfidence': bpmConfidence,
    'musicalKey': musicalKey,
    'keyConfidence': keyConfidence,
    'type': type,
    'favourite': favourite,
    'rating': rating,
    'tags': tags,
    'packId': packId,
    'peaks': peaks,
    'features': features,
    'loudnessDb': loudnessDb,
    'missing': missing,
    'addedAt': addedAt.toIso8601String(),
  };

  factory SampleItem.fromJson(Map<String, dynamic> j) => SampleItem(
    id: j['id'] as String,
    path: j['path'] as String,
    name: j['name'] as String,
    hash: (j['hash'] ?? '') as String,
    sizeBytes: (j['sizeBytes'] ?? 0) as int,
    durationSec: ((j['durationSec'] ?? 0) as num).toDouble(),
    bpm: (j['bpm'] as num?)?.toDouble(),
    bpmConfidence: ((j['bpmConfidence'] ?? 0) as num).toDouble(),
    musicalKey: j['musicalKey'] as String?,
    keyConfidence: ((j['keyConfidence'] ?? 0) as num).toDouble(),
    type: (j['type'] ?? 'unknown') as String,
    favourite: (j['favourite'] ?? false) as bool,
    rating: (j['rating'] ?? 0) as int,
    tags: ((j['tags'] ?? []) as List).map((e) => e.toString()).toList(),
    packId: j['packId'] as String?,
    peaks: ((j['peaks'] ?? []) as List)
        .map((e) => (e as num).toDouble())
        .toList(),
    features: ((j['features'] ?? []) as List)
        .map((e) => (e as num).toDouble())
        .toList(),
    loudnessDb: ((j['loudnessDb'] ?? -14) as num).toDouble(),
    missing: (j['missing'] ?? false) as bool,
    addedAt: DateTime.tryParse((j['addedAt'] ?? '') as String),
  );
}

class Pack {
  String id;
  String name;
  String sourceStore;
  String licenceType;
  String licenceNotes;
  String purchaseDate;
  String receiptPath;
  Pack({
    required this.id,
    required this.name,
    this.sourceStore = '',
    this.licenceType = '',
    this.licenceNotes = '',
    this.purchaseDate = '',
    this.receiptPath = '',
  });
  bool get licenceKnown => sourceStore.isNotEmpty || licenceType.isNotEmpty;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'sourceStore': sourceStore,
    'licenceType': licenceType,
    'licenceNotes': licenceNotes,
    'purchaseDate': purchaseDate,
    'receiptPath': receiptPath,
  };
  factory Pack.fromJson(Map<String, dynamic> j) => Pack(
    id: j['id'] as String,
    name: j['name'] as String,
    sourceStore: (j['sourceStore'] ?? '') as String,
    licenceType: (j['licenceType'] ?? '') as String,
    licenceNotes: (j['licenceNotes'] ?? '') as String,
    purchaseDate: (j['purchaseDate'] ?? '') as String,
    receiptPath: (j['receiptPath'] ?? '') as String,
  );
}

class Collection {
  String id;
  String name;
  List<String> sampleIds;
  Map<String, dynamic>? smartRules; // {tag, type, minBpm, maxBpm, favourite}
  Collection({
    required this.id,
    required this.name,
    List<String>? sampleIds,
    this.smartRules,
  }) : sampleIds = sampleIds ?? [];
  bool get isSmart => smartRules != null;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'sampleIds': sampleIds,
    'smartRules': smartRules,
  };
  factory Collection.fromJson(Map<String, dynamic> j) => Collection(
    id: j['id'] as String,
    name: j['name'] as String,
    sampleIds: ((j['sampleIds'] ?? []) as List)
        .map((e) => e.toString())
        .toList(),
    smartRules: j['smartRules'] as Map<String, dynamic>?,
  );
}

class Project {
  String id;
  String name;
  String releaseDate;
  List<String> sampleIds;
  Project({
    required this.id,
    required this.name,
    this.releaseDate = '',
    List<String>? sampleIds,
  }) : sampleIds = sampleIds ?? [];
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'releaseDate': releaseDate,
    'sampleIds': sampleIds,
  };
  factory Project.fromJson(Map<String, dynamic> j) => Project(
    id: j['id'] as String,
    name: j['name'] as String,
    releaseDate: (j['releaseDate'] ?? '') as String,
    sampleIds: ((j['sampleIds'] ?? []) as List)
        .map((e) => e.toString())
        .toList(),
  );
}

class Library {
  List<SampleItem> samples = [];
  List<Pack> packs = [];
  List<Collection> collections = [];
  List<Project> projects = [];
  List<String> roots = [];

  Map<String, dynamic> toJson() => {
    'version': 1,
    'samples': samples.map((e) => e.toJson()).toList(),
    'packs': packs.map((e) => e.toJson()).toList(),
    'collections': collections.map((e) => e.toJson()).toList(),
    'projects': projects.map((e) => e.toJson()).toList(),
    'roots': roots,
  };

  static Library fromJson(Map<String, dynamic> j) {
    final lib = Library();
    lib.samples = ((j['samples'] ?? []) as List)
        .map((e) => SampleItem.fromJson(e as Map<String, dynamic>))
        .toList();
    lib.packs = ((j['packs'] ?? []) as List)
        .map((e) => Pack.fromJson(e as Map<String, dynamic>))
        .toList();
    lib.collections = ((j['collections'] ?? []) as List)
        .map((e) => Collection.fromJson(e as Map<String, dynamic>))
        .toList();
    lib.projects = ((j['projects'] ?? []) as List)
        .map((e) => Project.fromJson(e as Map<String, dynamic>))
        .toList();
    lib.roots = ((j['roots'] ?? []) as List).map((e) => e.toString()).toList();
    return lib;
  }

  String encode() => const JsonEncoder.withIndent('  ').convert(toJson());
  static Library decode(String s) =>
      Library.fromJson(jsonDecode(s) as Map<String, dynamic>);

  Pack? packById(String? id) {
    for (final p in packs) {
      if (p.id == id) return p;
    }
    return null;
  }

  SampleItem? sampleById(String id) {
    for (final s in samples) {
      if (s.id == id) return s;
    }
    return null;
  }
}

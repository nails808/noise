import 'dart:io';
import 'dart:math' as math;
import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';
import 'audio_analysis.dart';
import 'audio_codec.dart';
import 'batch.dart';
import 'licence.dart';
import 'models.dart';
import 'store.dart';

const kRed = Color(0xFFFF2A2A);
const kBg = Colors.black;
const kPanel = Color(0xFF0D0D0D);
const kBorder = Color(0xFF262626);
const kGrey = Color(0xFF9A9A9A);

void main() => runApp(const NoiseApp());

class NoiseApp extends StatelessWidget {
  const NoiseApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'noise',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: kBg,
        colorScheme: const ColorScheme.dark(
          primary: kRed,
          surface: kPanel,
          onSurface: Colors.white,
        ),
        textTheme: ThemeData.dark().textTheme.apply(
          fontFamily: 'Helvetica',
          bodyColor: Colors.white,
          displayColor: Colors.white,
        ),
        inputDecorationTheme: const InputDecorationTheme(
          filled: true,
          fillColor: kPanel,
          border: OutlineInputBorder(borderSide: BorderSide(color: kBorder)),
          enabledBorder: OutlineInputBorder(
            borderSide: BorderSide(color: kBorder),
          ),
          focusedBorder: OutlineInputBorder(
            borderSide: BorderSide(color: kRed),
          ),
        ),
      ),
      home: const HomePage(),
    );
  }
}

enum View { library, packs, projects, health, batch, map, settings }

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  LibraryStore? store;
  LicenceService? licence;
  bool licensed = false;
  bool get trialActive => licence?.state.inTrial ?? false;
  bool get canUse => licensed || trialActive;
  // Single combined licence page for both platforms (the
  // noise-windows Gumroad product, repurposed). Parent may adjust
  // the surviving URL after Gumroad consolidation.
  static const buyUrl = 'https://nails808.gumroad.com/l/noise-windows';
  StreamSubscription<FileSystemEvent>? _watchSub;
  int minRating = 0;
  bool loading = true;
  String status = '';
  View view = View.library;
  String sidebarFilter =
      'all'; // all|favourites|loops|oneshots|unknown-licence|duplicates|missing|collection:<id>
  String query = '';
  String typeFilter = 'all';
  double? minBpm, maxBpm;
  String keyFilter = '';
  SampleItem? selected;
  final player = AudioPlayer();
  bool playing = false;
  bool loopPreview = false;
  bool loudnessMatch = true;
  double targetBpm = 128;
  bool tempoSync = false;
  int transposeSemis = 0;
  final Set<String> checked = {};

  Library get lib => store!.library;

  @override
  void initState() {
    super.initState();
    _init();
    player.onPlayerComplete.listen((_) {
      if (mounted) setState(() => playing = false);
    });
  }

  Future<void> _init() async {
    final docs = await getApplicationSupportDirectory();
    final dir = Directory(p.join(docs.path, 'noise'));
    store = LibraryStore(dir);
    await store!.load();
    licence = LicenceService(File(p.join(dir.path, 'licence.json')));
    await licence!.load();
    licensed = await licence!.validate();
    _startWatching();
    if (mounted) setState(() => loading = false);
  }

  Future<void> _save() async {
    await store!.save();
    if (mounted) setState(() {});
  }

  List<SampleItem> get visible {
    var items = lib.samples.where((s) {
      switch (sidebarFilter) {
        case 'favourites':
          if (!s.favourite) return false;
          break;
        case 'loops':
          if (s.type != 'loop') return false;
          break;
        case 'oneshots':
          if (s.type != 'one-shot') return false;
          break;
        case 'unknown-licence':
          final pack = lib.packById(s.packId);
          if (pack != null && pack.licenceKnown) return false;
          break;
        case 'duplicates':
          final dupIds = duplicateGroups(
            lib,
          ).values.expand((g) => g.map((e) => e.id)).toSet();
          if (!dupIds.contains(s.id)) return false;
          break;
        case 'missing':
          if (!s.missing) return false;
          break;
        default:
          if (sidebarFilter.startsWith('collection:')) {
            final id = sidebarFilter.substring(11);
            final col = lib.collections.where((c) => c.id == id).firstOrNull;
            if (col == null) return false;
            if (col.isSmart) {
              final r = col.smartRules!;
              if (r['tag'] != null && !s.tags.contains(r['tag'])) return false;
              if (r['type'] != null && s.type != r['type']) return false;
              if (r['favourite'] == true && !s.favourite) return false;
              if (r['minBpm'] != null &&
                  (s.bpm == null || s.bpm! < (r['minBpm'] as num))) {
                return false;
              }
              if (r['maxBpm'] != null &&
                  (s.bpm == null || s.bpm! > (r['maxBpm'] as num))) {
                return false;
              }
            } else if (!col.sampleIds.contains(s.id)) {
              return false;
            }
          }
      }
      if (typeFilter != 'all' && s.type != typeFilter) return false;
      if (s.rating < minRating) return false;
      if (minBpm != null && (s.bpm == null || s.bpm! < minBpm!)) return false;
      if (maxBpm != null && (s.bpm == null || s.bpm! > maxBpm!)) return false;
      if (keyFilter.isNotEmpty &&
          (s.musicalKey ?? '').toLowerCase() != keyFilter.toLowerCase()) {
        return false;
      }
      return matchesSearch(s, query, lib.packById(s.packId));
    }).toList();
    items.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return items;
  }

  Future<void> _play(SampleItem s) async {
    setState(() {
      selected = s;
      playing = true;
    });
    await player.stop();
    var rate = 1.0;
    if (tempoSync && s.bpm != null && s.bpm! > 0) {
      rate *= targetBpm / s.bpm!;
    }
    if (transposeSemis != 0) {
      rate *= math.pow(2, transposeSemis / 12).toDouble();
    }
    await player.setPlaybackRate(rate.clamp(0.25, 4.0));
    var volume = 1.0;
    if (loudnessMatch) {
      final gainDb = (-14 - s.loudnessDb).clamp(-12.0, 12.0);
      volume = math.pow(10, gainDb / 20).toDouble().clamp(0.05, 1.0);
    }
    await player.setVolume(volume);
    await player.setReleaseMode(
      loopPreview ? ReleaseMode.loop : ReleaseMode.stop,
    );
    // No extension filtering: DeviceFileSource hands the file to the
    // OS player (Media Foundation / AVFoundation), which covers
    // WAV/MP3/FLAC/AIFF/M4A. Tempo-sync and transpose above are
    // playback-rate based, so pitch and tempo move together, for
    // every format.
    await player.play(DeviceFileSource(s.path));
  }

  Future<void> _addFolder() async {
    final dir = await FilePicker.getDirectoryPath(
      dialogTitle: 'Add sample folder',
    );
    if (dir == null) return;
    setState(() => status = 'Scanning…');
    final (added, missing) = await scanRoots(
      lib,
      [dir],
      onProgress: (m) {
        if (mounted) setState(() => status = m);
      },
    );
    await _save();
    setState(() => status = 'Added $added samples · $missing missing');
  }

  void _startWatching() {
    _watchSub?.cancel();
    for (final root in lib.roots) {
      final dir = Directory(root);
      if (!dir.existsSync()) continue;
      _watchSub = dir.watch(recursive: true).listen((event) async {
        final (added, _) = await scanRoots(lib, [root]);
        if (added > 0) {
          await _save();
          if (mounted) {
            setState(() => status = 'Watch folder: $added new samples');
          }
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Scaffold(
        body: Center(
          child: Text(
            'noise',
            style: TextStyle(fontSize: 48, fontWeight: FontWeight.w900),
          ),
        ),
      );
    }
    if (!canUse) return _activationScreen();
    return Scaffold(
      body: Column(
        children: [
          _topBar(),
          Expanded(
            child: Row(
              children: [
                _sidebar(),
                Expanded(child: _mainView()),
                if (selected != null && view == View.library) _detailPanel(),
              ],
            ),
          ),
          _playerBar(),
          if (status.isNotEmpty)
            Container(
              width: double.infinity,
              color: kPanel,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Text(
                status,
                style: const TextStyle(color: kGrey, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  Widget _activationScreen() {
    final controller = TextEditingController();
    var error = '';
    return Scaffold(
      body: StatefulBuilder(
        builder: (context, setLocal) {
          return Center(
            child: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'noise',
                    style: TextStyle(
                      fontSize: 72,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -2,
                    ),
                  ),
                  const Text(
                    'THE SAMPLE MANAGER THAT KNOWS WHAT YOU OWN.',
                    style: TextStyle(
                      color: kRed,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                      letterSpacing: 1.5,
                    ),
                  ),
                  const SizedBox(height: 32),
                  TextField(
                    controller: controller,
                    decoration: const InputDecoration(
                      labelText: 'Licence key (from your Gumroad email)',
                    ),
                  ),
                  if (error.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(error, style: const TextStyle(color: kRed)),
                  ],
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: kRed),
                      onPressed: () async {
                        final (ok, msg) = await licence!.activate(
                          controller.text,
                        );
                        if (ok) {
                          setState(() => licensed = true);
                        } else {
                          setLocal(() => error = msg);
                        }
                      },
                      child: const Text(
                        'ACTIVATE',
                        style: TextStyle(fontWeight: FontWeight.w900),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    licence!.state.trialExpired
                        ? 'Your free 7-day trial has finished. Buy a serial '
                              'for \$29 to keep using noise - your library, tags '
                              'and licence records are exactly as you left them.'
                        : 'One serial per computer. Deactivate in Settings to move it.',
                    style: const TextStyle(color: kGrey, fontSize: 12),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () async {
                      if (Platform.isMacOS) {
                        await Process.run('open', [buyUrl]);
                      } else if (Platform.isWindows) {
                        await Process.run('cmd', ['/c', 'start', '', buyUrl]);
                      }
                    },
                    child: const Text(
                      'BUY A SERIAL - \$29',
                      style: TextStyle(fontWeight: FontWeight.w900),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _topBar() {
    Widget nav(String label, View v) => TextButton(
      onPressed: () => setState(() => view = v),
      child: Text(
        label,
        style: TextStyle(
          color: view == v ? kRed : Colors.white,
          fontWeight: FontWeight.w900,
          fontSize: 13,
        ),
      ),
    );
    return Container(
      color: kBg,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          const Text(
            'noise',
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w900,
              letterSpacing: -1,
            ),
          ),
          const SizedBox(width: 8),
          Container(width: 8, height: 8, color: kRed),
          const SizedBox(width: 24),
          nav('LIBRARY', View.library),
          nav('PACKS & LICENCES', View.packs),
          nav('PROJECTS', View.projects),
          nav('HEALTH', View.health),
          nav('BATCH', View.batch),
          nav('MAP', View.map),
          nav('SETTINGS', View.settings),
          const Spacer(),
          if (!licensed && trialActive) ...[
            Text(
              'TRIAL - ${licence!.state.trialDaysRemaining} DAYS LEFT',
              style: const TextStyle(
                color: kRed,
                fontWeight: FontWeight.w900,
                fontSize: 12,
              ),
            ),
            const SizedBox(width: 12),
            OutlinedButton(
              onPressed: () async {
                if (Platform.isMacOS) {
                  await Process.run('open', [buyUrl]);
                } else if (Platform.isWindows) {
                  await Process.run('cmd', ['/c', 'start', '', buyUrl]);
                }
              },
              child: const Text('BUY - \$29'),
            ),
            const SizedBox(width: 12),
          ],
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kRed),
            onPressed: _addFolder,
            child: const Text(
              'ADD FOLDER',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sidebar() {
    Widget item(String label, String filter, [int? count]) => ListTile(
      dense: true,
      selected: sidebarFilter == filter,
      selectedTileColor: kPanel,
      title: Text(
        label,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 13,
          color: sidebarFilter == filter ? kRed : Colors.white,
        ),
      ),
      trailing: count == null
          ? null
          : Text('$count', style: const TextStyle(color: kGrey, fontSize: 12)),
      onTap: () => setState(() {
        sidebarFilter = filter;
        view = View.library;
      }),
    );
    final dupCount = duplicateGroups(
      lib,
    ).values.fold(0, (a, g) => a + g.length);
    return Container(
      width: 220,
      color: kBg,
      child: ListView(
        children: [
          item('All samples', 'all', lib.samples.length),
          item(
            'Favourites',
            'favourites',
            lib.samples.where((s) => s.favourite).length,
          ),
          item(
            'Loops',
            'loops',
            lib.samples.where((s) => s.type == 'loop').length,
          ),
          item(
            'One-shots',
            'oneshots',
            lib.samples.where((s) => s.type == 'one-shot').length,
          ),
          item(
            'Unknown licence',
            'unknown-licence',
            lib.samples.where((s) {
              final pk = lib.packById(s.packId);
              return pk == null || !pk.licenceKnown;
            }).length,
          ),
          item('Duplicates', 'duplicates', dupCount),
          item(
            'Missing files',
            'missing',
            lib.samples.where((s) => s.missing).length,
          ),
          const Divider(color: kBorder),
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'COLLECTIONS',
              style: TextStyle(
                color: kGrey,
                fontSize: 11,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.5,
              ),
            ),
          ),
          for (final c in lib.collections)
            item(
              c.isSmart ? '${c.name} (smart)' : c.name,
              'collection:${c.id}',
            ),
          ListTile(
            dense: true,
            title: const Text(
              '+ New collection',
              style: TextStyle(
                color: kRed,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
            onTap: _newCollectionDialog,
          ),
          const Divider(color: kBorder),
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text(
              'PACKS',
              style: TextStyle(
                color: kGrey,
                fontSize: 11,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.5,
              ),
            ),
          ),
          for (final pk in lib.packs)
            ListTile(
              dense: true,
              title: Text(
                pk.name,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              subtitle: Text(
                pk.licenceKnown ? pk.sourceStore : 'licence unknown',
                style: TextStyle(
                  fontSize: 11,
                  color: pk.licenceKnown ? kGrey : kRed,
                ),
              ),
              onTap: () => setState(() {
                query = pk.name;
                view = View.library;
              }),
            ),
        ],
      ),
    );
  }

  Future<void> _newCollectionDialog() async {
    final nameCtl = TextEditingController();
    final tagCtl = TextEditingController();
    var smart = false;
    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          backgroundColor: kPanel,
          title: const Text(
            'New collection',
            style: TextStyle(fontWeight: FontWeight.w900),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtl,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              SwitchListTile(
                title: const Text('Smart (by tag)'),
                value: smart,
                onChanged: (v) => setLocal(() => smart = v),
              ),
              if (smart)
                TextField(
                  controller: tagCtl,
                  decoration: const InputDecoration(labelText: 'Tag'),
                ),
              if (!smart)
                const Text(
                  'Checked samples in the list are added.',
                  style: TextStyle(color: kGrey, fontSize: 12),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kRed),
              onPressed: () async {
                if (nameCtl.text.trim().isEmpty) return;
                lib.collections.add(
                  Collection(
                    id: newId(),
                    name: nameCtl.text.trim(),
                    sampleIds: smart ? [] : checked.toList(),
                    smartRules: smart
                        ? {'tag': tagCtl.text.trim().toLowerCase()}
                        : null,
                  ),
                );
                await _save();
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text('CREATE'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _mainView() {
    switch (view) {
      case View.library:
        return _libraryView();
      case View.packs:
        return _packsView();
      case View.projects:
        return _projectsView();
      case View.health:
        return _healthView();
      case View.batch:
        return _batchView();
      case View.map:
        return _mapView();
      case View.settings:
        return _settingsView();
    }
  }

  Widget _libraryView() {
    final items = visible;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: 'Search… try "dark driving loop"',
                    prefixIcon: Icon(Icons.search),
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => query = v),
                ),
              ),
              const SizedBox(width: 8),
              DropdownButton<String>(
                value: typeFilter,
                dropdownColor: kPanel,
                items: const [
                  DropdownMenuItem(value: 'all', child: Text('All types')),
                  DropdownMenuItem(value: 'loop', child: Text('Loops')),
                  DropdownMenuItem(value: 'one-shot', child: Text('One-shots')),
                ],
                onChanged: (v) => setState(() => typeFilter = v ?? 'all'),
              ),
              DropdownButton<int>(
                value: minRating,
                dropdownColor: kPanel,
                items: const [
                  DropdownMenuItem(value: 0, child: Text('Any rating')),
                  DropdownMenuItem(value: 3, child: Text('3 stars+')),
                  DropdownMenuItem(value: 4, child: Text('4 stars+')),
                  DropdownMenuItem(value: 5, child: Text('5 stars')),
                ],
                onChanged: (v) => setState(() => minRating = v ?? 0),
              ),
              SizedBox(
                width: 70,
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: 'BPM ≥',
                    isDense: true,
                  ),
                  keyboardType: TextInputType.number,
                  onChanged: (v) => setState(() => minBpm = double.tryParse(v)),
                ),
              ),
              SizedBox(
                width: 70,
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: 'BPM ≤',
                    isDense: true,
                  ),
                  keyboardType: TextInputType.number,
                  onChanged: (v) => setState(() => maxBpm = double.tryParse(v)),
                ),
              ),
              SizedBox(
                width: 70,
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: 'Key',
                    isDense: true,
                  ),
                  onChanged: (v) => setState(() => keyFilter = v),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Text(
                '${items.length} samples · ${checked.length} checked',
                style: const TextStyle(color: kGrey, fontSize: 12),
              ),
              const Spacer(),
              const Text(
                'Drag a row into your DAW',
                style: TextStyle(color: kGrey, fontSize: 12),
              ),
            ],
          ),
        ),
        Expanded(
          child: Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is! KeyDownEvent) return KeyEventResult.ignored;
              final idx = selected == null
                  ? -1
                  : items.indexWhere((e) => e.id == selected!.id);
              if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                  idx + 1 < items.length) {
                _play(items[idx + 1]);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowUp && idx > 0) {
                _play(items[idx - 1]);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.space &&
                  selected != null) {
                if (playing) {
                  player.stop();
                  setState(() => playing = false);
                } else {
                  _play(selected!);
                }
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: items.isEmpty
                ? const Center(
                    child: Text(
                      'No samples. Add a folder to get started.',
                      style: TextStyle(color: kGrey),
                    ),
                  )
                : ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (context, i) => _sampleRow(items[i]),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _sampleRow(SampleItem s) {
    final pack = lib.packById(s.packId);
    final row = Container(
      color: selected?.id == s.id ? kPanel : kBg,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          Checkbox(
            value: checked.contains(s.id),
            activeColor: kRed,
            onChanged: (v) => setState(() {
              if (v == true) {
                checked.add(s.id);
              } else {
                checked.remove(s.id);
              }
            }),
          ),
          IconButton(
            icon: Icon(
              selected?.id == s.id && playing ? Icons.stop : Icons.play_arrow,
              color: kRed,
            ),
            onPressed: () async {
              if (selected?.id == s.id && playing) {
                await player.stop();
                setState(() => playing = false);
              } else {
                await _play(s);
              }
            },
          ),
          SizedBox(
            width: 140,
            height: 36,
            child: CustomPaint(painter: _WavePainter(s.peaks, kRed)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.name,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: s.missing ? kRed : Colors.white,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  [
                    s.type,
                    if (s.bpm != null) '${s.bpm!.round()} BPM',
                    if (s.musicalKey != null) s.musicalKey!,
                    if (s.durationSec > 0)
                      '${s.durationSec.toStringAsFixed(1)}s',
                    if (pack != null) pack.name,
                    if (s.missing) 'MISSING',
                  ].join(' · '),
                  style: const TextStyle(color: kGrey, fontSize: 12),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          for (final t in s.tags.take(3))
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Chip(
                label: Text(t, style: const TextStyle(fontSize: 10)),
                backgroundColor: kPanel,
                side: const BorderSide(color: kBorder),
                visualDensity: VisualDensity.compact,
              ),
            ),
          IconButton(
            icon: Icon(
              s.favourite ? Icons.favorite : Icons.favorite_border,
              color: s.favourite ? kRed : kGrey,
              size: 18,
            ),
            onPressed: () async {
              s.favourite = !s.favourite;
              await _save();
            },
          ),
        ],
      ),
    );
    return DragItemWidget(
      dragItemProvider: (request) async {
        final item = DragItem();
        item.add(Formats.fileUri(Uri.file(s.path)));
        return item;
      },
      allowedOperations: () => [DropOperation.copy],
      child: DraggableWidget(
        child: InkWell(onTap: () => setState(() => selected = s), child: row),
      ),
    );
  }

  Widget _detailPanel() {
    final s = selected!;
    final pack = lib.packById(s.packId);
    final similar =
        lib.samples.where((o) => o.id != s.id && o.features.isNotEmpty).toList()
          ..sort(
            (a, b) => featureDistance(
              s.features,
              a.features,
            ).compareTo(featureDistance(s.features, b.features)),
          );
    return Container(
      width: 320,
      color: kPanel,
      padding: const EdgeInsets.all(16),
      child: ListView(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.name,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => selected = null),
              ),
            ],
          ),
          SizedBox(
            height: 80,
            child: CustomPaint(painter: _WavePainter(s.peaks, kRed)),
          ),
          const SizedBox(height: 12),
          Text(s.path, style: const TextStyle(color: kGrey, fontSize: 11)),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: _editField('BPM', s.bpm?.round().toString() ?? '', (
                  v,
                ) async {
                  s.bpm = double.tryParse(v);
                  s.bpmConfidence = 1;
                  await _save();
                }),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _editField('Key', s.musicalKey ?? '', (v) async {
                  s.musicalKey = v.isEmpty ? null : v;
                  s.keyConfidence = 1;
                  await _save();
                }),
              ),
            ],
          ),
          Text(
            'Detection confidence - BPM ${(s.bpmConfidence * 100).round()}% / '
            'Key ${(s.keyConfidence * 100).round()}%. '
            'Edit either value and your correction sticks.',
            style: const TextStyle(color: kGrey, fontSize: 11),
          ),
          Row(
            children: [
              TextButton(
                onPressed: () async {
                  if (s.bpm != null) s.bpm = s.bpm! / 2;
                  await _save();
                },
                child: const Text('½ BPM'),
              ),
              TextButton(
                onPressed: () async {
                  if (s.bpm != null) s.bpm = s.bpm! * 2;
                  await _save();
                },
                child: const Text('2× BPM'),
              ),
              DropdownButton<String>(
                value: s.type,
                dropdownColor: kPanel,
                items: const [
                  DropdownMenuItem(value: 'loop', child: Text('Loop')),
                  DropdownMenuItem(value: 'one-shot', child: Text('One-shot')),
                  DropdownMenuItem(value: 'unknown', child: Text('Unknown')),
                ],
                onChanged: (v) async {
                  s.type = v ?? s.type;
                  await _save();
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (var i = 1; i <= 5; i++)
                IconButton(
                  icon: Icon(
                    i <= s.rating ? Icons.star : Icons.star_border,
                    color: i <= s.rating ? kRed : kGrey,
                    size: 20,
                  ),
                  onPressed: () async {
                    s.rating = i;
                    await _save();
                  },
                ),
            ],
          ),
          _editField('Tags (comma separated)', s.tags.join(', '), (v) async {
            s.tags = v
                .split(',')
                .map((e) => e.trim().toLowerCase())
                .where((e) => e.isNotEmpty)
                .toList();
            await _save();
          }),
          const Divider(color: kBorder),
          const Text(
            'LICENCE',
            style: TextStyle(fontWeight: FontWeight.w900, color: kRed),
          ),
          if (pack == null)
            const Text('No pack assigned.', style: TextStyle(color: kGrey))
          else ...[
            Text('Pack: ${pack.name}'),
            Text(
              'Source: ${pack.sourceStore.isEmpty ? "unknown" : pack.sourceStore}',
            ),
            Text(
              'Licence: ${pack.licenceType.isEmpty ? "unknown" : pack.licenceType}',
            ),
          ],
          const Divider(color: kBorder),
          const Text(
            'USED IN',
            style: TextStyle(fontWeight: FontWeight.w900, color: kRed),
          ),
          for (final proj in lib.projects)
            CheckboxListTile(
              dense: true,
              title: Text(proj.name),
              value: proj.sampleIds.contains(s.id),
              activeColor: kRed,
              onChanged: (v) async {
                if (v == true) {
                  proj.sampleIds.add(s.id);
                } else {
                  proj.sampleIds.remove(s.id);
                }
                await _save();
              },
            ),
          const Divider(color: kBorder),
          const Text(
            'SIMILAR SOUNDS',
            style: TextStyle(fontWeight: FontWeight.w900, color: kRed),
          ),
          for (final o in similar.take(5))
            ListTile(
              dense: true,
              title: Text(o.name, style: const TextStyle(fontSize: 13)),
              trailing: const Icon(Icons.play_arrow, color: kRed, size: 18),
              onTap: () => _play(o),
            ),
        ],
      ),
    );
  }

  Widget _editField(
    String label,
    String value,
    Future<void> Function(String) onSubmit,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: TextFormField(
        initialValue: value,
        decoration: InputDecoration(labelText: label, isDense: true),
        onFieldSubmitted: onSubmit,
      ),
    );
  }

  Widget _packsView() {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'PACKS & LICENCES',
          style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900),
        ),
        const Text(
          'Know what you own. Assign source and licence per pack — '
          'every sample in it inherits the record.',
          style: TextStyle(color: kGrey),
        ),
        const SizedBox(height: 20),
        for (final pack in lib.packs) _packCard(pack),
        if (lib.packs.isEmpty)
          const Text(
            'No packs yet. Add a folder with subfolders per pack.',
            style: TextStyle(color: kGrey),
          ),
      ],
    );
  }

  Widget _packCard(Pack pack) {
    final count = lib.samples.where((s) => s.packId == pack.id).length;
    final storeCtl = TextEditingController(text: pack.sourceStore);
    final licenceCtl = TextEditingController(text: pack.licenceType);
    final dateCtl = TextEditingController(text: pack.purchaseDate);
    final notesCtl = TextEditingController(text: pack.licenceNotes);
    return Card(
      color: kPanel,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    pack.name,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                Text('$count samples', style: const TextStyle(color: kGrey)),
                const SizedBox(width: 12),
                Text(
                  pack.licenceKnown ? 'LICENCE RECORDED' : 'UNKNOWN LICENCE',
                  style: TextStyle(
                    color: pack.licenceKnown ? Colors.white : kRed,
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: storeCtl,
                    decoration: const InputDecoration(
                      labelText:
                          'Source store (Splice, Loopmasters, own recording…)',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: licenceCtl,
                    decoration: const InputDecoration(
                      labelText:
                          'Licence type (royalty-free, one-shot licence…)',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 140,
                  child: TextField(
                    controller: dateCtl,
                    decoration: const InputDecoration(
                      labelText: 'Purchased',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: notesCtl,
              decoration: const InputDecoration(
                labelText: 'Licence notes / terms',
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.attach_file, size: 16),
                  label: Text(
                    pack.receiptPath.isEmpty
                        ? 'Attach receipt'
                        : 'Receipt: ${p.basename(pack.receiptPath)}',
                  ),
                  onPressed: () async {
                    final res = await FilePicker.pickFiles();
                    final path = res?.files.single.path;
                    if (path != null) {
                      pack.receiptPath = path;
                      await _save();
                    }
                  },
                ),
                const Spacer(),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: kRed),
                  onPressed: () async {
                    pack.sourceStore = storeCtl.text.trim();
                    pack.licenceType = licenceCtl.text.trim();
                    pack.purchaseDate = dateCtl.text.trim();
                    pack.licenceNotes = notesCtl.text.trim();
                    await _save();
                    setState(() => status = 'Licence saved for ${pack.name}');
                  },
                  child: const Text('SAVE'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _projectsView() {
    final nameCtl = TextEditingController();
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'PROJECTS & RELEASES',
          style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900),
        ),
        const Text(
          'Track which samples you used where. Export a licence '
          'proof dossier for distributors and Content ID disputes.',
          style: TextStyle(color: kGrey),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: nameCtl,
                decoration: const InputDecoration(
                  labelText: 'New project / release name',
                  isDense: true,
                ),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kRed),
              onPressed: () async {
                if (nameCtl.text.trim().isEmpty) return;
                lib.projects.add(
                  Project(id: newId(), name: nameCtl.text.trim()),
                );
                await _save();
              },
              child: const Text('ADD'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        for (final proj in lib.projects)
          Card(
            color: kPanel,
            child: ListTile(
              title: Text(
                proj.name,
                style: const TextStyle(fontWeight: FontWeight.w900),
              ),
              subtitle: Text(
                '${proj.sampleIds.length} samples · '
                '${proj.sampleIds.where((id) {
                  final s = lib.sampleById(id);
                  final pk = s == null ? null : lib.packById(s.packId);
                  return pk == null || !pk.licenceKnown;
                }).length} unknown licence',
                style: const TextStyle(color: kGrey),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: () => _exportDossier(proj, html: true),
                    child: const Text('DOSSIER HTML'),
                  ),
                  TextButton(
                    onPressed: () => _exportDossier(proj, html: false),
                    child: const Text('CSV'),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _exportDossier(Project proj, {required bool html}) async {
    final path = await FilePicker.saveFile(
      dialogTitle: 'Save licence proof dossier',
      fileName: '${proj.name}-licence-proof.${html ? 'html' : 'csv'}',
    );
    if (path == null) return;
    await File(path).writeAsString(
      html ? proofDossierHtml(lib, proj) : proofDossierCsv(lib, proj),
    );
    setState(() => status = 'Dossier saved to $path');
  }

  Widget _healthView() {
    final dups = duplicateGroups(lib);
    final missing = lib.samples.where((s) => s.missing).length;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'LIBRARY HEALTH',
          style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900),
        ),
        const Text(
          'Never lose your organisation when files move.',
          style: TextStyle(color: kGrey),
        ),
        const SizedBox(height: 20),
        _healthCard(
          'Missing files',
          '$missing samples point at files '
              'that are not there. Relink by content hash — tags, '
              'collections and licence records are preserved.',
          [
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kRed),
              onPressed: () async {
                final dir = await FilePicker.getDirectoryPath(
                  dialogTitle: 'Where did the files move to?',
                );
                if (dir == null) return;
                final n = await relinkMissing(lib, dir);
                await _save();
                setState(() => status = 'Relinked $n samples');
              },
              child: const Text('RELINK…'),
            ),
          ],
        ),
        _healthCard(
          'Duplicates',
          '${dups.length} exact-duplicate groups. Review below — '
              'nothing is ever auto-deleted.',
          [],
        ),
        for (final group in dups.values)
          Card(
            color: kPanel,
            child: Column(
              children: [
                for (final s in group)
                  ListTile(
                    dense: true,
                    title: Text(s.name),
                    subtitle: Text(
                      s.path,
                      style: const TextStyle(color: kGrey, fontSize: 11),
                    ),
                    trailing: TextButton(
                      onPressed: () async {
                        // Remove from library only, never delete the file.
                        lib.samples.removeWhere((e) => e.id == s.id);
                        for (final c in lib.collections) {
                          c.sampleIds.remove(s.id);
                        }
                        for (final pr in lib.projects) {
                          pr.sampleIds.remove(s.id);
                        }
                        await _save();
                      },
                      child: const Text('REMOVE FROM LIBRARY'),
                    ),
                  ),
              ],
            ),
          ),
        _healthCard(
          'Near-duplicates',
          '${nearDuplicateGroups(lib).length} groups share a name and '
              'size but differ in content (renamed/re-exported copies).',
          [],
        ),
        _healthCard(
          'Backup & portable metadata',
          'Export your whole library (tags, collections, licences, '
              'usage) as JSON/CSV. Restore any time.',
          [
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: kRed),
                  onPressed: () async {
                    final path = await FilePicker.saveFile(
                      dialogTitle: 'Backup library',
                      fileName: 'noise-library-backup.json',
                    );
                    if (path == null) return;
                    await store!.backupTo(path);
                    setState(() => status = 'Backup saved to $path');
                  },
                  child: const Text('BACKUP JSON'),
                ),
                OutlinedButton(
                  onPressed: () async {
                    final res = await FilePicker.pickFiles(
                      type: FileType.custom,
                      allowedExtensions: ['json'],
                    );
                    final path = res?.files.single.path;
                    if (path == null) return;
                    await store!.restoreFrom(path);
                    await _save();
                    setState(() => status = 'Library restored');
                  },
                  child: const Text('RESTORE…'),
                ),
                OutlinedButton(
                  onPressed: () async {
                    final path = await FilePicker.saveFile(
                      dialogTitle: 'Export catalogue CSV',
                      fileName: 'noise-catalogue.csv',
                    );
                    if (path == null) return;
                    await File(path).writeAsString(store!.exportCsv());
                    setState(() => status = 'Catalogue exported');
                  },
                  child: const Text('EXPORT CSV'),
                ),
                OutlinedButton(
                  onPressed: () async {
                    final (added, miss) = await scanRoots(lib, lib.roots);
                    await _save();
                    setState(
                      () => status = 'Rescan: $added new, $miss missing',
                    );
                  },
                  child: const Text('RESCAN FOLDERS'),
                ),
              ],
            ),
          ],
        ),
        _healthCard(
          'Pack inventory',
          '${lib.packs.length} packs · '
              '${lib.packs.where((pk) => pk.licenceKnown).length} with '
              'licence recorded · ${lib.samples.length} samples total.',
          [],
        ),
      ],
    );
  }

  Widget _healthCard(String title, String body, List<Widget> actions) {
    return Card(
      color: kPanel,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 6),
            Text(body, style: const TextStyle(color: kGrey)),
            if (actions.isNotEmpty) ...[const SizedBox(height: 12), ...actions],
          ],
        ),
      ),
    );
  }

  // Batch state
  bool bTrim = true, bPeak = false, bLoud = true, bMono = false;
  double bTargetLoud = -14;
  int? bRate;
  String bOutputFormat = 'keep';
  final renameCtl = TextEditingController(text: '{pack}_{name}_{bpm}_{key}');

  Widget _batchView() {
    final targets = checked.isEmpty
        ? visible
        : lib.samples.where((s) => checked.contains(s.id)).toList();
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'BATCH',
          style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900),
        ),
        Text(
          'Process ${targets.length} ${checked.isEmpty ? "visible" : "checked"} '
          'samples (WAV, MP3, FLAC, AIFF, AIF, M4A). Originals are '
          'never touched — output goes to a folder you choose.',
          style: const TextStyle(color: kGrey),
        ),
        const SizedBox(height: 16),
        SwitchListTile(
          title: const Text('Trim silence'),
          value: bTrim,
          activeThumbColor: kRed,
          onChanged: (v) => setState(() => bTrim = v),
        ),
        SwitchListTile(
          title: const Text('Normalise loudness'),
          subtitle: Text('Target ${bTargetLoud.round()} dB'),
          value: bLoud,
          activeThumbColor: kRed,
          onChanged: (v) => setState(() => bLoud = v),
        ),
        Slider(
          value: bTargetLoud,
          min: -24,
          max: -6,
          activeColor: kRed,
          onChanged: (v) => setState(() => bTargetLoud = v),
        ),
        SwitchListTile(
          title: const Text('Normalise peak to −1 dB'),
          value: bPeak,
          activeThumbColor: kRed,
          onChanged: (v) => setState(() => bPeak = v),
        ),
        SwitchListTile(
          title: const Text('Convert to mono'),
          value: bMono,
          activeThumbColor: kRed,
          onChanged: (v) => setState(() => bMono = v),
        ),
        Row(
          children: [
            const Text('Sample rate: '),
            DropdownButton<int?>(
              value: bRate,
              dropdownColor: kPanel,
              items: const [
                DropdownMenuItem(value: null, child: Text('Keep')),
                DropdownMenuItem(value: 44100, child: Text('44.1 kHz')),
                DropdownMenuItem(value: 48000, child: Text('48 kHz')),
                DropdownMenuItem(value: 96000, child: Text('96 kHz')),
              ],
              onChanged: (v) => setState(() => bRate = v),
            ),
          ],
        ),
        Row(
          children: [
            const Text('Output format: '),
            DropdownButton<String>(
              value: bOutputFormat,
              dropdownColor: kPanel,
              items: const [
                DropdownMenuItem(value: 'keep', child: Text('Keep original')),
                DropdownMenuItem(value: 'wav', child: Text('WAV')),
                DropdownMenuItem(value: 'mp3', child: Text('MP3')),
                DropdownMenuItem(value: 'flac', child: Text('FLAC')),
                DropdownMenuItem(value: 'aiff', child: Text('AIFF')),
                DropdownMenuItem(value: 'm4a', child: Text('M4A')),
              ],
              onChanged: (v) => setState(() => bOutputFormat = v ?? 'keep'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        TextField(
          controller: renameCtl,
          decoration: const InputDecoration(
            labelText:
                'Rename pattern {pack} {name} {bpm} {key} {type} {index}',
            isDense: true,
          ),
        ),
        const SizedBox(height: 20),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: kRed),
          onPressed: () async {
            final outDir = await FilePicker.getDirectoryPath(
              dialogTitle: 'Output folder',
            );
            if (outDir == null) return;
            var done = 0, skipped = 0;
            String? lastError;
            // Originals are never overwritten, even if the output
            // folder is the samples' own folder and the format/name
            // would collide with a source file.
            String canon(String path) {
              final absolute = p.normalize(p.absolute(path));
              return (Platform.isWindows || Platform.isMacOS)
                  ? absolute.toLowerCase()
                  : absolute;
            }

            final sourcePaths = targets.map((s) => canon(s.path)).toSet();
            final writtenPaths = <String>{};
            for (var i = 0; i < targets.length; i++) {
              final s = targets[i];
              if (mounted) {
                setState(
                  () => status = 'Batch: ${i + 1}/${targets.length} ${s.name}',
                );
              }
              try {
                final audio = await decodeAudioFile(s.path);
                if (audio == null) {
                  skipped++;
                  lastError =
                      '${s.name}: could not decode '
                      '(FFmpeg sidecar missing or file corrupt)';
                  continue;
                }
                final (outBytes, _, outFormat) = await processAudio(
                  audio,
                  BatchOptions(
                    trimSilence: bTrim,
                    normalisePeak: bPeak,
                    normaliseLoudness: bLoud,
                    targetLoudnessDb: bTargetLoud,
                    targetSampleRate: bRate,
                    mono: bMono,
                    outputFormat: bOutputFormat,
                  ),
                  sourceFormat: formatOfPath(s.path),
                  metadata: metadataForSample(
                    name: s.name,
                    tags: s.tags,
                    bpm: s.bpm,
                    musicalKey: s.musicalKey,
                  ),
                );
                final pack = lib.packById(s.packId);
                final name = renameCtl.text.trim().isEmpty
                    ? s.name
                    : renderRenamePattern(
                        renameCtl.text,
                        name: s.name,
                        bpm: s.bpm,
                        musicalKey: s.musicalKey,
                        type: s.type,
                        index: i + 1,
                        pack: pack?.name ?? '',
                      );
                final ext = extensionForFormat(outFormat);
                var outPath = p.join(outDir, '$name$ext');
                if (sourcePaths.contains(canon(outPath))) {
                  outPath = p.join(outDir, '$name (noise)$ext');
                }
                var suffix = 2;
                while (writtenPaths.contains(canon(outPath)) ||
                    sourcePaths.contains(canon(outPath))) {
                  outPath = p.join(outDir, '$name (noise $suffix)$ext');
                  suffix++;
                }
                await File(outPath).writeAsBytes(outBytes);
                writtenPaths.add(canon(outPath));
                done++;
              } catch (e) {
                skipped++;
                lastError = '${s.name}: $e';
              }
            }
            setState(
              () => status =
                  'Batch done: $done written, $skipped skipped'
                  '${skipped > 0 && lastError != null ? ' — $lastError' : ''}',
            );
          },
          child: const Text(
            'PROCESS →',
            style: TextStyle(fontWeight: FontWeight.w900),
          ),
        ),
      ],
    );
  }

  Widget _mapView() {
    final items = lib.samples.where((s) => s.features.isNotEmpty).toList();
    return Column(
      children: [
        const Padding(
          padding: EdgeInsets.all(24),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'SOUND MAP',
                  style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900),
                ),
                Text(
                  'Similar sounds sit together. Click a dot to play.',
                  style: TextStyle(color: kGrey),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is! KeyDownEvent) return KeyEventResult.ignored;
              final idx = selected == null
                  ? -1
                  : items.indexWhere((e) => e.id == selected!.id);
              if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                  idx + 1 < items.length) {
                _play(items[idx + 1]);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowUp && idx > 0) {
                _play(items[idx - 1]);
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.space &&
                  selected != null) {
                if (playing) {
                  player.stop();
                  setState(() => playing = false);
                } else {
                  _play(selected!);
                }
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: items.isEmpty
                ? const Center(
                    child: Text(
                      'Analyse some samples first.',
                      style: TextStyle(color: kGrey),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      // 2D projection: low-vs-bright (x), percussive-vs-sustained (y)
                      Offset pos(SampleItem s) {
                        final f = s.features;
                        final x = (f[3] - f[0] + 1) / 2;
                        final y = 1 - (f[6].clamp(0.0, 1.0));
                        return Offset(
                          40 + x.clamp(0.0, 1.0) * (constraints.maxWidth - 80),
                          40 + y * (constraints.maxHeight - 80),
                        );
                      }

                      return Stack(
                        children: [
                          for (final s in items)
                            Positioned(
                              left: pos(s).dx - 6,
                              top: pos(s).dy - 6,
                              child: Tooltip(
                                message: s.name,
                                child: InkWell(
                                  onTap: () => _play(s),
                                  child: Container(
                                    width: 12,
                                    height: 12,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: selected?.id == s.id
                                          ? Colors.white
                                          : kRed.withValues(alpha: 0.75),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Widget _settingsView() {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'SETTINGS',
          style: TextStyle(fontSize: 32, fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 20),
        _healthCard(
          'Licence',
          licensed
              ? 'Serial ${licence!.maskedSerial} - one computer - '
                    'activated ${licence!.state.activatedAt?.toIso8601String().substring(0, 10) ?? ''}'
              : 'Free trial - ${licence!.state.trialDaysRemaining} of 7 '
                    'days remaining. Full version \$29, one serial per computer.',
          [
            OutlinedButton(
              onPressed: () async {
                final (ok, msg) = await licence!.deactivate();
                if (ok) {
                  setState(() => licensed = false);
                } else {
                  setState(() => status = msg);
                }
              },
              child: const Text('DEACTIVATE FROM THIS COMPUTER'),
            ),
          ],
        ),
        _healthCard(
          'Library folders',
          lib.roots.isEmpty ? 'None yet.' : lib.roots.join('\n'),
          [
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kRed),
              onPressed: _addFolder,
              child: const Text('ADD FOLDER'),
            ),
          ],
        ),
        _healthCard(
          'About',
          'noise 1.0.0 — offline sample manager. Your library never '
              'leaves this computer. Auto-tagging is rule + analysis based; '
              'BPM/key detection is editable and corrections stick.',
          [],
        ),
      ],
    );
  }

  Widget _playerBar() {
    final s = selected;
    return Container(
      color: kPanel,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          IconButton(
            icon: Icon(
              playing ? Icons.stop : Icons.play_arrow,
              color: kRed,
              size: 28,
            ),
            onPressed: s == null
                ? null
                : () async {
                    if (playing) {
                      await player.stop();
                      setState(() => playing = false);
                    } else {
                      await _play(s);
                    }
                  },
          ),
          Expanded(
            child: Text(
              s == null ? 'Select a sample' : s.name,
              style: const TextStyle(fontWeight: FontWeight.w800),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const Text('LOOP', style: TextStyle(fontSize: 11, color: kGrey)),
          Switch(
            value: loopPreview,
            activeThumbColor: kRed,
            onChanged: (v) => setState(() => loopPreview = v),
          ),
          const Text(
            'LOUDNESS MATCH',
            style: TextStyle(fontSize: 11, color: kGrey),
          ),
          Switch(
            value: loudnessMatch,
            activeThumbColor: kRed,
            onChanged: (v) => setState(() => loudnessMatch = v),
          ),
          const Text(
            'TEMPO SYNC',
            style: TextStyle(fontSize: 11, color: kGrey),
          ),
          Switch(
            value: tempoSync,
            activeThumbColor: kRed,
            onChanged: (v) => setState(() => tempoSync = v),
          ),
          SizedBox(
            width: 64,
            child: TextFormField(
              initialValue: targetBpm.round().toString(),
              decoration: const InputDecoration(
                labelText: 'BPM',
                isDense: true,
              ),
              keyboardType: TextInputType.number,
              onChanged: (v) => targetBpm = double.tryParse(v) ?? targetBpm,
            ),
          ),
          const SizedBox(width: 8),
          const Text('TRANSPOSE', style: TextStyle(fontSize: 11, color: kGrey)),
          IconButton(
            icon: const Icon(Icons.remove, size: 16),
            onPressed: () => setState(
              () => transposeSemis = math.max(-12, transposeSemis - 1),
            ),
          ),
          Text('$transposeSemis st'),
          IconButton(
            icon: const Icon(Icons.add, size: 16),
            onPressed: () => setState(
              () => transposeSemis = math.min(12, transposeSemis + 1),
            ),
          ),
        ],
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  final List<double> peaks;
  final Color color;
  _WavePainter(this.peaks, this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    if (peaks.isEmpty) {
      canvas.drawLine(
        Offset(0, size.height / 2),
        Offset(size.width, size.height / 2),
        Paint()..color = kBorder,
      );
      return;
    }
    final barW = size.width / peaks.length;
    for (var i = 0; i < peaks.length; i++) {
      final h = math.max(1.0, peaks[i] * size.height);
      canvas.drawRect(
        Rect.fromLTWH(
          i * barW,
          (size.height - h) / 2,
          math.max(1.0, barW - 0.5),
          h,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.peaks != peaks;
}

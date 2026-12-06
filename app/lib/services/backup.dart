import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../core/kv.dart';
import 'discover_model.dart';
import 'library_store.dart';

/// How an imported backup meets the library already on the device.
enum ImportMode {
  /// Nothing is lost: titles, folders and read chapters are combined, and the further-along
  /// reading position wins for each title. Settings and presets come from the backup.
  merge,

  /// The device ends up exactly like the backup.
  replace,
}

/// Something else that keeps its own saved file (e.g. reading history) and wants to be in backups.
class BackupPart {
  const BackupPart({required this.export, required this.import});
  final Map<String, dynamic> Function() export;
  final Future<void> Function(Map data, ImportMode mode) import;
}

/// What a backup file holds, for the confirm sheet before importing.
class BackupSummary {
  BackupSummary(this.created, this.saved, this.folders, this.chaptersRead, this.parts);
  final DateTime? created;
  final int saved;
  final int folders;
  final int chaptersRead;
  final List<String> parts;
}

/// One JSON file with everything the user set up: every title (saved or opened), its status,
/// folders, read chapters and exact page, per-title reader choices, all settings, Discover presets
/// and filters, the Updates list, plus any registered parts (history). Caches are left out.
///
/// The same [build] / [apply] pair is what account sync will upload and download later.
class Backup {
  Backup._();

  static const format = 'mio-backup';
  static const version = 1;

  /// KV keys that are rebuilt from the network and not worth saving. Everything else in KV is
  /// backed up, so new preferences are included without touching this file.
  /// Account sign-in and sync bookkeeping are per device and never leave it through a backup.
  static bool isCacheKey(String k) =>
      k.startsWith('malRatings') ||
      k.startsWith('titleFacts') ||
      k == 'sourceStats' ||
      k.startsWith('tags.') ||
      k.startsWith('account.') ||
      k.startsWith('sync.');

  static final Map<String, BackupPart> _parts = {};

  /// Other stores call this at startup to be included, e.g. `Backup.register('history', ...)`.
  static void register(String name, BackupPart part) => _parts[name] = part;

  /// Called after an import so in-memory models (Discover presets, filters) reread their prefs.
  static final List<void Function()> _afterImport = [];
  static void onImported(void Function() f) => _afterImport.add(f);

  static AppLifecycleListener? _lifecycle;

  /// Call once at launch, after LibraryStore.load() and KV.init(): makes today's automatic
  /// backup, refreshes it whenever the app goes to the background, and reloads Discover after imports.
  static void start() {
    if (_lifecycle != null) return;
    onImported(DiscoverModel.instance.reloadSaved);
    autoBackupIfDue();
    _lifecycle = AppLifecycleListener(onHide: autoBackupIfDue);
  }

  // ---- Build ----

  static Map<String, dynamic> build() => {
    'format': format,
    'version': version,
    'created': DateTime.now().toUtc().toIso8601String(),
    'library': LibraryStore.instance.snapshot(),
    'prefs': {
      for (final e in KV.all().entries)
        if (!isCacheKey(e.key)) e.key: e.value,
    },
    for (final e in _parts.entries) e.key: e.value.export(),
  };

  static String encode(Map<String, dynamic> b) => const JsonEncoder.withIndent(' ').convert(b);

  /// Parses a backup file. Also accepts a bare library file (mio_library.json or the Swift app's
  /// library.json), so an old library can be brought in the same way.
  static Map<String, dynamic> parse(String text) {
    final j = jsonDecode(text);
    if (j is! Map) throw const FormatException('Not a Mio backup');
    if (j['format'] == format) {
      final v = (j['version'] as num?)?.toInt() ?? 0;
      if (v > version) throw const FormatException('This backup is from a newer version of Mio. Update the app first.');
      if (j['library'] is! Map) throw const FormatException('Backup has no library');
      return Map<String, dynamic>.from(j);
    }
    if (j['series'] is List) return {'format': format, 'version': version, 'library': j};
    throw const FormatException('Not a Mio backup');
  }

  static BackupSummary summarize(Map b) {
    final lib = b['library'] as Map;
    final series = (lib['series'] as List? ?? []).whereType<Map>();
    return BackupSummary(
      DateTime.tryParse('${b['created']}')?.toLocal(),
      series.where((s) => s['inLibrary'] == true).length,
      (lib['folders'] as List? ?? []).length,
      series.fold(0, (n, s) => n + ((s['readChapters'] as List?)?.length ?? 0)),
      [for (final k in b.keys) if (_parts.containsKey(k)) k],
    );
  }

  // ---- Apply ----

  /// Imports a parsed backup. Always saves an automatic backup of the current state first, so an
  /// import can be undone from the automatic backups list.
  static Future<void> apply(Map b, ImportMode mode) async {
    await writeAuto(reason: 'before-import');
    final current = LibraryStore.instance.snapshot();
    final incoming = b['library'] as Map;
    await LibraryStore.instance.restore(mode == ImportMode.replace ? incoming : mergeLibrary(current, incoming));

    if (b['prefs'] is Map) {
      final prefs = b['prefs'] as Map;
      if (mode == ImportMode.replace) {
        for (final k in KV.all().keys) {
          if (!isCacheKey(k) && !prefs.containsKey(k)) KV.set(k, null);
        }
      }
      for (final e in prefs.entries) {
        final k = '${e.key}';
        if (isCacheKey(k)) continue;
        KV.set(k, mode == ImportMode.merge && k == 'discover.presets' ? mergePresets(KV.get<List>(k), e.value) : e.value);
      }
      await KV.flush();
    }
    for (final e in _parts.entries) {
      if (b[e.key] is Map) await e.value.import(b[e.key] as Map, mode);
    }
    for (final f in _afterImport) {
      f();
    }
  }

  /// Used by account sync: puts an already-merged library in place, then (if given) the synced
  /// preferences, then registered parts in merge mode. No safety backup here; sync makes its own.
  static Future<void> applyMerged(Map library, Map? prefs, Map parts) async {
    await LibraryStore.instance.restore(library);
    if (prefs != null) {
      for (final e in prefs.entries) {
        final k = '${e.key}';
        if (isCacheKey(k)) continue;
        KV.set(k, k == 'discover.presets' ? mergePresets(KV.get<List>(k), e.value) : e.value);
      }
      await KV.flush();
    }
    for (final e in _parts.entries) {
      if (parts[e.key] is Map) await e.value.import(parts[e.key] as Map, ImportMode.merge);
    }
    for (final f in _afterImport) {
      f();
    }
  }

  /// Combines two library snapshots without losing anything from either.
  static Map<String, dynamic> mergeLibrary(Map current, Map incoming) {
    List<Map> list(Map m, String k) => [for (final x in (m[k] as List? ?? [])) if (x is Map) x];

    // Series: same id, or any shared source link, is the same manga.
    final out = <String, Map<String, dynamic>>{};
    final byLink = <String, String>{};
    final idMap = <String, String>{}; // incoming id -> kept id
    Iterable<String> links(Map s) => [for (final l in (s['links'] as List? ?? [])) if (l is Map) '${l['source']}|${l['ref']}'];
    for (final s in list(current, 'series')) {
      final id = '${s['id']}';
      out[id] = Map<String, dynamic>.from(s);
      for (final l in links(s)) {
        byLink[l] = id;
      }
    }
    for (final s in list(incoming, 'series')) {
      final id = '${s['id']}';
      final match = out.containsKey(id) ? id : links(s).map((l) => byLink[l]).whereType<String>().firstOrNull;
      if (match == null) {
        out[id] = Map<String, dynamic>.from(s);
        for (final l in links(s)) {
          byLink[l] = id;
        }
      } else {
        out[match] = mergeSeries(out[match]!, s);
        idMap[id] = match;
      }
    }

    // Folders: same id or same name; members combined.
    final folders = <Map<String, dynamic>>[for (final f in list(current, 'folders')) Map<String, dynamic>.from(f)];
    for (final f in list(incoming, 'folders')) {
      final members = [for (final m in (f['seriesIDs'] as List? ?? [])) idMap['$m'] ?? '$m'];
      final name = '${f['name']}'.toLowerCase();
      final existing = folders.where((x) => x['id'] == f['id'] || '${x['name']}'.toLowerCase() == name).firstOrNull;
      if (existing == null) {
        folders.add({...f, 'seriesIDs': members});
      } else {
        existing['seriesIDs'] = {...(existing['seriesIDs'] as List? ?? []).map((e) => '$e'), ...members}.toList();
      }
    }

    // Updates: one per chapter; seen if seen on either side.
    final updates = <String, Map<String, dynamic>>{};
    for (final u in [...list(current, 'updates'), ...list(incoming, 'updates')]) {
      final sid = idMap['${u['seriesID']}'] ?? '${u['seriesID']}';
      final key = '$sid#${u['chapterKey']}';
      final prev = updates[key];
      updates[key] = {...?prev, ...u, 'seriesID': sid, 'seen': prev?['seen'] == true || u['seen'] == true};
    }

    // Settings: the backup's choices win; settings only this device knows about are kept.
    final settings = {...?(current['settings'] as Map?), ...?(incoming['settings'] as Map?)};

    final checks = [current['lastUpdateCheck'], incoming['lastUpdateCheck']].map((d) => '${d ?? ''}').toList()..sort();
    return {
      'series': out.values.toList(),
      'settings': settings,
      'folders': folders,
      'updates': updates.values.toList(),
      if (checks.last.isNotEmpty) 'lastUpdateCheck': checks.last,
    };
  }

  /// One title present on both sides. The side read more recently decides the reading position and
  /// status; read chapters, sources and tags are combined; nothing set on either side is dropped.
  static Map<String, dynamic> mergeSeries(Map a, Map b) {
    final aRead = '${a['lastRead'] ?? ''}', bRead = '${b['lastRead'] ?? ''}';
    final newer = bRead.compareTo(aRead) > 0 ? b : a;
    final older = identical(newer, a) ? b : a;
    // Start from the newer side; fill anything it lacks from the older one.
    final m = <String, dynamic>{...older, ...newer, 'id': a['id']};
    for (final e in older.entries) {
      if (m[e.key] == null) m[e.key] = e.value;
    }
    List union(String k) => {...(a[k] as List? ?? []), ...(b[k] as List? ?? [])}.toList();
    m['readChapters'] = union('readChapters');
    if (a['knownChapters'] != null || b['knownChapters'] != null) m['knownChapters'] = union('knownChapters');
    m['genres'] = union('genres');
    m['altTitles'] = union('altTitles');
    m['inLibrary'] = a['inLibrary'] == true || b['inLibrary'] == true;
    final added = [a['dateAdded'], b['dateAdded']].whereType<String>().toList()..sort();
    if (added.isNotEmpty) m['dateAdded'] = added.first;
    // Sources: one link per site; overrides combined with the newer side's picks winning.
    final linkBySource = <String, dynamic>{
      for (final l in [...(older['links'] as List? ?? []), ...(newer['links'] as List? ?? [])])
        if (l is Map) '${l['source']}': l,
    };
    m['links'] = linkBySource.values.toList();
    m['chapterOverrides'] = {...?(older['chapterOverrides'] as Map?), ...?(newer['chapterOverrides'] as Map?)};
    final counts = [a['chapterCount'], b['chapterCount']].whereType<num>();
    if (counts.isNotEmpty) m['chapterCount'] = counts.reduce((x, y) => x > y ? x : y);
    return m;
  }

  /// Presets with the same name: the backup's version wins; others from both sides are kept.
  static List mergePresets(List? current, Object? incoming) {
    final out = <String, dynamic>{};
    for (final p in [...?current, ...(incoming is List ? incoming : const [])]) {
      if (p is Map) out['${p['name']}'.toLowerCase()] = p;
    }
    return out.values.toList();
  }

  // ---- Files ----

  static String fileName([DateTime? at]) {
    final d = at ?? DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Mio Backup ${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}${two(d.minute)}.json';
  }

  /// Writes a backup to a temporary file for the share sheet / Save to Files.
  static Future<File> exportFile() async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/${fileName()}');
    await f.writeAsString(encode(build()), flush: true);
    return f;
  }

  // ---- Automatic backups ----

  static const keepDaily = 7;
  static const keepBeforeImport = 3;

  /// Documents/Backups, so they show in the Files app ("On My iPad › Mio Manga") on iOS.
  static Future<Directory> autoDir() async {
    final base = Platform.isIOS ? await getApplicationDocumentsDirectory() : await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/Backups');
    await dir.create(recursive: true);
    return dir;
  }

  static String _day(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Called at launch and when the app goes to the background: at most one daily backup per day
  /// (the latest state of that day wins), last [keepDaily] days kept.
  static Future<void> autoBackupIfDue() async {
    if (LibraryStore.instance.series.isEmpty) return; // never let an empty first launch push out real backups
    try {
      await writeAuto(reason: 'daily');
    } catch (_) {}
  }

  static Future<File> writeAuto({required String reason}) async {
    final dir = await autoDir();
    final now = DateTime.now();
    final name = reason == 'daily' ? 'daily-${_day(now)}.json' : '$reason-${now.millisecondsSinceEpoch}.json';
    final f = File('${dir.path}/$name');
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(encode(build()), flush: true);
    await tmp.rename(f.path);
    await _prune(dir);
    return f;
  }

  static Future<void> _prune(Directory dir) async {
    for (final (prefix, keep) in [('daily-', keepDaily), ('before-import-', keepBeforeImport)]) {
      final files = (await dir.list().toList()).whereType<File>().where((f) => f.uri.pathSegments.last.startsWith(prefix)).toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      for (final f in files.skip(keep)) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }

  /// Newest first.
  static Future<List<File>> autoBackups() async {
    final dir = await autoDir();
    final files = (await dir.list().toList()).whereType<File>().where((f) => f.path.endsWith('.json')).toList();
    final stats = {for (final f in files) f: f.statSync().modified};
    files.sort((a, b) => stats[b]!.compareTo(stats[a]!));
    return files;
  }
}

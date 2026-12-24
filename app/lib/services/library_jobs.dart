// Background work for saved titles: checking for new chapters, filling in genres,
// downloading chapters, and listing an author's works.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/http.dart';
import '../core/image_store.dart';
import '../models/models.dart';
import '../sources/mangadex.dart';
import '../sources/source.dart';
import 'chapter_service.dart';
import 'library_store.dart';
import 'mal.dart';
import 'source_quality.dart';
import 'tags.dart';

/// Checks saved titles for new chapters and fills in missing genres.
class LibraryUpdater extends ChangeNotifier {
  LibraryUpdater._();
  static final instance = LibraryUpdater._();

  LibraryStore get _store => LibraryStore.instance;

  bool checking = false;
  int done = 0, total = 0, failed = 0;
  bool fillingGenres = false;

  List<String> get readingIds => [
    for (final s in _store.library)
      if (s.readStatus == ReadStatus.reading) s.id,
  ];

  /// Checks for new chapters. [ids] null means every saved title.
  Future<void> check([List<String>? ids]) async {
    if (checking) return;
    final targets = [for (final id in (ids ?? [for (final s in _store.library) s.id])) ?_store.series[id]];
    checking = true;
    done = 0;
    failed = 0;
    total = targets.length;
    notifyListeners();
    final enabled = _store.settings.enabledOrder;
    // Four titles at a time so sites aren't flooded.
    for (var start = 0; start < targets.length; start += 4) {
      final chunk = targets.sublist(start, (start + 4).clamp(0, targets.length));
      await Future.wait(
        chunk.map((s) async {
          final (lists, _) = await ChapterService.fetchChapters(s, enabled);
          final order = _store.sourceOrder(s);
          final merged = SourceQuality.instance.apply(s, ChapterService.merge(lists, order, s.chapterOverrides), order);
          if (merged.isEmpty) {
            failed++;
          } else {
            await ChapterCache.write(s.id, lists);
            _store.applyImport(s.id, merged);
            _store.ingest(merged, s.id);
          }
        }),
      );
      done += chunk.length;
      notifyListeners();
    }
    _store.lastUpdateCheck = DateTime.now();
    _store.changed();
    checking = false;
    notifyListeners();
    await fillGenres();
  }

  /// Checks Reading titles when the last check is older than [maxAge].
  Future<void> checkIfStale({Duration maxAge = const Duration(minutes: 30)}) async {
    final last = _store.lastUpdateCheck;
    if (last != null && DateTime.now().difference(last) < maxAge) return;
    final ids = readingIds;
    if (ids.isEmpty) {
      await fillGenres();
    } else {
      await check(ids);
    }
  }

  /// Looks up genres for saved titles that have none, one at a time.
  Future<void> fillGenres() async {
    if (fillingGenres) return;
    final weekAgo = DateTime.now().subtract(const Duration(days: 7));
    final targets = _store.library
        .where((s) => s.genres.isEmpty && (s.genresChecked ?? DateTime(1970)).isBefore(weekAgo))
        .toList();
    if (targets.isEmpty) return;
    fillingGenres = true;
    notifyListeners();
    for (final s in targets) {
      await fillGenresFor(s.id);
    }
    fillingGenres = false;
    notifyListeners();
  }

  Future<void> fillGenresFor(String id) async {
    final s = _store.series[id];
    if (s == null || s.genres.isNotEmpty) return;
    final enabled = _store.settings.enabledOrder;
    final found = await GenreLookup.genres(s, _store.sourceOrder(s).where(enabled.contains).toList());
    _store.mutate(id, (s) {
      s.genres = found;
      s.genresChecked = DateTime.now();
    });
  }
}

class GenreLookup {
  /// Asks each linked site in order, then MyAnimeList by title.
  static Future<List<String>> genres(Series s, List<SourceID> order) async {
    int rank(SourceManga m) {
      final i = order.indexOf(m.source);
      return i < 0 ? 999 : i;
    }

    final links = [...s.links]..sort((a, b) => rank(a).compareTo(rank(b)));
    for (final link in links.where((l) => order.contains(l.source))) {
      try {
        final g = await withTimeout(15, () => fromSource(link));
        if (g.isNotEmpty) return g;
      } catch (_) {}
    }
    try {
      await JikanPacer.slot();
      final items = await withTimeout(12, () => MyAnimeList.search(s.title));
      final m = MyAnimeList.best(items, [s.title, ...s.altTitles]);
      if (m != null) return _clean(m.genreNames);
    } catch (_) {}
    return [];
  }

  static const _selectors = [
    '.genres-content a', '.wp-manga-tags-list a', // Madara
    '.mgen a', '.seriestugenre a', '.genxed a', // MangaThemesia
    '.detail-info-right-tag-list a', // MangaFox
    'li.genres a', '.genres-wrap a',
    '.variations-tableInfo td a[href*="genre"]', // Manganato family
    'ul.flex li a[href*="included_tag"]', // WeebCentral
  ];

  static Future<List<String>> fromSource(SourceManga m) async {
    if (m.source == 'mangadex') return MangaDexSource.genresOf(m.ref);
    final src = SourceRegistry.source(m.source);
    final url = src?.pageUrl(m);
    if (url == null) return [];
    final doc = await Http.document(url);
    for (final sel in _selectors) {
      final names = _clean([for (final a in doc.querySelectorAll(sel)) Soup.text(a)]);
      // A long list is a site-wide genre menu, not this title's genres.
      if (names.isNotEmpty && names.length <= 30) return names;
    }
    return [];
  }

  static List<String> _clean(List<String> names) {
    final seen = <String>{};
    return [
      for (final n in names)
        if (TagParse.cleanName(n.replaceAll(RegExp(r'^[\s,]+|[\s,]+$'), '')) case final c
            when c.isNotEmpty && c.length < 40 && seen.add(TagMerger.key(c)))
          c,
    ];
  }
}

// ---------------------------------------------------------------------------

class DownloadJob {
  DownloadJob(this.seriesId, this.seriesTitle, this.chapter, {this.auto = false});
  /// Queued by download-ahead, not by the user: removed again once the reader is past it.
  bool auto;
  final String seriesId;
  final String seriesTitle;
  final MergedChapter chapter;
  int done = 0, total = 0;
  String? error;
  String get id => '$seriesId|${chapter.key}';
  double get progress => total == 0 ? 0 : done / total;
}

/// Saves chapters for offline reading in Documents/Downloads (the same layout the Swift app
/// used, so its downloads carry over).
/// Pages of one chapter fetched at the same time (the image worker caps all downloads at 5).
const _pagesInParallel = 4;

class DownloadManager extends ChangeNotifier {
  DownloadManager._();
  static final instance = DownloadManager._();

  final List<DownloadJob> queue = [];

  /// seriesId -> downloaded chapter keys
  final Map<String, Set<String>> downloaded = {};
  final Map<String, String> titles = {};
  /// seriesId -> chapter keys downloaded automatically (marked by a `.auto` file).
  final Map<String, Set<String>> autoKeys = {};
  bool _running = false;
  late Directory _root;

  Future<void> init() async {
    final docs = await getApplicationDocumentsDirectory();
    _root = Directory('${docs.path}/Downloads');
    await _root.create(recursive: true);
    await for (final dir in _root.list()) {
      if (dir is! Directory) continue;
      try {
        final meta = jsonDecode(await File('${dir.path}/series.json').readAsString()) as Map;
        final id = meta['id'] as String;
        titles[id] = (meta['title'] as String?) ?? id;
        final keys = <String>{};
        await for (final ch in dir.list()) {
          final done = File('${ch.path}/.complete');
          if (ch is Directory && await done.exists()) {
            final k = (await done.readAsString()).trim();
            keys.add(k);
            if (await File('${ch.path}/.auto').exists()) (autoKeys[id] ??= {}).add(k);
          }
        }
        downloaded[id] = keys;
      } catch (_) {}
    }
    notifyListeners();
  }

  static String _safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  Directory _dir(String seriesId, String key) => Directory('${_root.path}/${_safe(seriesId)}/${_safe(key)}');

  bool isDownloaded(String seriesId, String key) => downloaded[seriesId]?.contains(key) ?? false;
  DownloadJob? job(String seriesId, String key) =>
      queue.where((j) => j.seriesId == seriesId && j.chapter.key == key).firstOrNull;
  List<DownloadJob> jobsFor(String seriesId) => queue.where((j) => j.seriesId == seriesId).toList();

  Future<List<PageRef>?> localPages(String seriesId, String key) async {
    if (!isDownloaded(seriesId, key)) return null;
    final d = _dir(seriesId, key);
    try {
      final files = [
        await for (final f in d.list())
          if (f is File && !f.uri.pathSegments.last.startsWith('.')) f.path,
      ]..sort();
      return files.isEmpty ? null : [for (final f in files) PageRef(f)];
    } catch (_) {
      return null;
    }
  }

  /// [auto] marks download-ahead requests; anything the user asks for stays until they delete it.
  void enqueue(Series s, List<MergedChapter> chapters, {bool auto = false}) {
    for (final c in chapters) {
      final existing = job(s.id, c.key);
      if (!auto) {
        // A manual request keeps a chapter that was only downloaded automatically.
        existing?.auto = false;
        if (autoKeys[s.id]?.remove(c.key) == true) {
          try {
            File('${_dir(s.id, c.key).path}/.auto').deleteSync();
          } catch (_) {}
        }
      }
      if (!isDownloaded(s.id, c.key) && existing == null) queue.add(DownloadJob(s.id, s.title, c, auto: auto));
    }
    titles[s.id] = s.title;
    notifyListeners();
    _runIfNeeded();
  }

  void retry(DownloadJob j) {
    j.error = null;
    notifyListeners();
    _runIfNeeded();
  }

  void retryAll(String seriesId) {
    for (final j in queue.where((j) => j.seriesId == seriesId)) {
      j.error = null;
    }
    notifyListeners();
    _runIfNeeded();
  }

  void cancel(DownloadJob j) {
    queue.remove(j);
    notifyListeners();
  }

  void cancelAll(String seriesId) {
    queue.removeWhere((j) => j.seriesId == seriesId);
    notifyListeners();
  }

  /// Removes automatic downloads the reader has moved 2 or more chapters beyond. [chapters] is
  /// the series' chapter list in reading order and [current] the index being read.
  Future<void> pruneAuto(String seriesId, List<MergedChapter> chapters, int current) async {
    final autos = autoKeys[seriesId];
    if (autos == null || autos.isEmpty) return;
    for (final key in autos.toList()) {
      final i = chapters.indexWhere((c) => c.key == key);
      if (i >= 0 && i <= current - 2) await delete(seriesId, key);
    }
  }

  /// Housekeeping for automatic downloads only (download-ahead and "Download unread"); chapters you
  /// picked by hand are never touched. A read chapter goes 3 days after the later of "downloaded" and
  /// "first seen as read", so the context chapters fetched for a trip are not removed at once. When a
  /// title is fully caught up its read automatic chapters go after 1 day instead.
  Future<void> sweep(LibraryStore store, {DateTime? now}) async {
    final t = now ?? DateTime.now();
    for (final id in autoKeys.keys.toList()) {
      final s = store.series[id];
      if (s == null) continue;
      final caughtUp = s.chapterCount > 0 && s.unreadCount == 0;
      final limit = caughtUp ? const Duration(days: 1) : const Duration(days: 3);
      for (final key in (autoKeys[id] ?? <String>{}).toList()) {
        if (!s.readChapters.contains(key)) continue;
        try {
          final dir = _dir(id, key).path;
          final readFile = File('$dir/.readat');
          if (!await readFile.exists()) {
            await readFile.writeAsString('${t.millisecondsSinceEpoch}');
            continue;
          }
          final readAt = DateTime.fromMillisecondsSinceEpoch(int.tryParse(await readFile.readAsString()) ?? t.millisecondsSinceEpoch);
          final downloadedAt = await File('$dir/.auto').lastModified();
          final base = readAt.isAfter(downloadedAt) ? readAt : downloadedAt;
          if (t.difference(base) >= limit) await delete(id, key);
        } catch (_) {}
      }
    }
  }

  /// Downloaded chapters of [seriesId] that are read, minus the two latest (kept for context).
  List<String> readDeletable(LibraryStore store, String seriesId) {
    final s = store.series[seriesId];
    final keys = downloaded[seriesId];
    if (s == null || keys == null) return [];
    double n(String k) => double.tryParse(k) ?? double.infinity;
    final read = keys.where(s.readChapters.contains).toList()..sort((a, b) => n(a).compareTo(n(b)));
    return read.length <= 2 ? [] : read.sublist(0, read.length - 2);
  }

  /// Deletes read downloads for one title (or all), sparing the two latest read chapters of each.
  Future<int> deleteRead(LibraryStore store, {String? seriesId}) async {
    var count = 0;
    for (final id in seriesId != null ? [seriesId] : downloaded.keys.toList()) {
      for (final k in readDeletable(store, id)) {
        await delete(id, k);
        count++;
      }
    }
    return count;
  }

  /// Bytes used by all downloads (counted on a background isolate).
  Future<int> diskUsage() async {
    final root = _root.path;
    try {
      return await Isolate.run(() {
        var total = 0;
        for (final f in Directory(root).listSync(recursive: true)) {
          if (f is File) total += f.lengthSync();
        }
        return total;
      });
    } catch (_) {
      return 0;
    }
  }

  Future<void> delete(String seriesId, String key) async {
    autoKeys[seriesId]?.remove(key);
    try {
      await _dir(seriesId, key).delete(recursive: true);
    } catch (_) {}
    downloaded[seriesId]?.remove(key);
    notifyListeners();
  }

  Future<void> deleteAll(String seriesId) async {
    try {
      await Directory('${_root.path}/${_safe(seriesId)}').delete(recursive: true);
    } catch (_) {}
    downloaded.remove(seriesId);
    autoKeys.remove(seriesId);
    titles.remove(seriesId);
    notifyListeners();
  }

  void _runIfNeeded() {
    if (_running) return;
    _running = true;
    _loop();
  }

  Future<void> _loop() async {
    while (true) {
      final j = queue.where((j) => j.error == null).firstOrNull;
      if (j == null) break;
      try {
        await _perform(j);
        queue.remove(j);
      } catch (e) {
        j.error = describe(e);
      }
      notifyListeners();
    }
    _running = false;
  }

  Future<void> _perform(DownloadJob j) async {
    final (_, pages) = await ChapterService.pages(j.chapter);
    final target = _dir(j.seriesId, j.chapter.key);
    await target.create(recursive: true);
    await File('${target.parent.path}/series.json').writeAsString(jsonEncode({'id': j.seriesId, 'title': j.seriesTitle}));
    j.total = pages.length;
    notifyListeners();
    // Several pages at once: the image worker handles 5 downloads in parallel, but fetching them
    // one after another left it mostly idle. Nothing here touches the UI isolate, and the reader
    // still gets priority because the worker serves the newest request first.
    var next = 0;
    Object? failure;
    Future<void> lane() async {
      while (failure == null && queue.contains(j)) {
        final i = next++;
        if (i >= pages.length) return;
        final page = pages[i];
        final path = Uri.parse(page.url).path.toLowerCase();
        final dot = path.lastIndexOf('.');
        final ext = dot >= 0 && const ['jpg', 'jpeg', 'png', 'webp', 'gif'].contains(path.substring(dot + 1))
            ? path.substring(dot + 1)
            : 'jpg';
        final dest = '${target.path}/${(i + 1).toString().padLeft(4, '0')}.$ext';
        Object? lastError;
        var saved = false;
        for (var attempt = 0; attempt < 3 && !saved; attempt++) {
          try {
            // Downloaded on the image worker thread (never the one that draws the screen) and
            // copied natively, so a download in progress can't be felt as scroll lag. A page the
            // reader already fetched is simply copied from the cache.
            final cached = await ImageStore.instance.file(page.url, headers: page.headers);
            await File(cached).copy(dest);
            // The Downloads copy is the one the reader uses; keeping the cache copy too doubles the space.
            await ImageStore.instance.drop(page.url);
            saved = true;
          } catch (e) {
            lastError = e;
            await Future.delayed(Duration(seconds: attempt + 1));
          }
        }
        if (!saved) {
          failure ??= lastError ?? SourceError('An image could not be read.');
          return;
        }
        j.done++;
        notifyListeners();
      }
    }

    j.done = 0;
    await Future.wait([for (var k = 0; k < _pagesInParallel; k++) lane()]);
    if (!queue.contains(j)) return; // cancelled
    if (failure != null) throw failure!;
    if (j.auto) await File('${target.path}/.auto').writeAsString('1');
    if (j.auto) (autoKeys[j.seriesId] ??= {}).add(j.chapter.key);
    await File('${target.path}/.complete').writeAsString(j.chapter.key);
    (downloaded[j.seriesId] ??= {}).add(j.chapter.key);
  }
}

// ---------------------------------------------------------------------------

/// Everything by one author: works from the enabled sites (merged per title) plus MyAnimeList's
/// list, so works your sites don't carry still show up.
class AuthorWorksModel extends ChangeNotifier {
  AuthorWorksModel(this.name);
  final String name;
  final List<SearchResult> results = [];
  List<RatedManga> malOnly = [];
  final Map<SourceID, String> failures = {};
  bool loading = false;
  List<RatedManga> _malWorks = [];

  Future<void> load(List<SourceID> sources) async {
    if (loading) return;
    loading = true;
    notifyListeners();
    final ids = sources.where((id) => SourceRegistry.source(id) is AuthorSearchable).toList();
    await Future.wait([
      for (final id in ids)
        withTimeout(15, () => (SourceRegistry.source(id) as AuthorSearchable).worksByAuthor(name)).then(
          (list) {
            for (final m in list) {
              ChapterService.add(m, results);
            }
            _updateMalOnly();
          },
          onError: (Object e) {
            failures[id] = describe(e);
            notifyListeners();
          },
        ),
      withTimeout(15, () => MyAnimeList.worksByPerson(name)).then((w) {
        _malWorks = w;
        _updateMalOnly();
      }, onError: (_) {}),
    ]);
    loading = false;
    notifyListeners();
  }

  void _updateMalOnly() {
    malOnly = _malWorks.where((m) => !results.any((r) => TitleMatcher.matches(r.allTitles, m.allTitles))).toList();
    notifyListeners();
  }
}

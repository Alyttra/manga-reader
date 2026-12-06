import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../core/http.dart';
import '../core/kv.dart';
import '../models/models.dart';
import '../sources/source.dart';

/// One search result: the same manga from every site that has it.
class SearchResult {
  SearchResult(this.links);
  final List<SourceManga> links;
  String get id => links[0].id;
  String get title => links[0].title;
  SourceManga? get cover => links.where((l) => l.coverUrl != null).firstOrNull;
  List<String> get allTitles => [for (final l in links) ...l.allTitles];
  int? get malId => links.map((l) => l.malId).whereType<int>().firstOrNull;
}

/// Search across sources, linking the same manga on other sites, and merging chapter lists.
class ChapterService {
  /// How long one site gets to answer a search before it's skipped.
  static const searchTimeout = 12.0;

  static Future<(bool ok, List<SourceManga> list, String? error)> searchOne(SourceID id, String query) async {
    final src = SourceRegistry.source(id);
    if (src == null) return (true, <SourceManga>[], null);
    try {
      final list = await SourceStats.instance.timed(id, () => withTimeout(searchTimeout, () => src.search(query)));
      return (true, list, null);
    } catch (e) {
      return (false, <SourceManga>[], describe(e));
    }
  }

  /// Adds one site's hit to the results, joining the result for the same title from another site.
  static void add(SourceManga m, List<SearchResult> results) {
    if (results.any((r) => r.links.any((l) => l.source == m.source && l.ref == m.ref))) return;
    final titles = m.allTitles;
    for (final r in results) {
      if (!r.links.any((l) => l.source == m.source) && TitleMatcher.matches(r.allTitles, titles)) {
        r.links.add(m);
        return;
      }
    }
    results.add(SearchResult([m]));
  }

  /// Looks for this manga on enabled sources it isn't linked to yet. Only exact title matches are linked.
  static Future<List<SourceManga>> findOnOtherSources(Series s, List<SourceID> sources) async {
    final missing = sources.where((id) => s.link(id) == null).toList();
    final titles = [s.title, ...s.altTitles];
    final found = await Future.wait(
      missing.map((id) async {
        final (ok, hits, _) = await searchOne(id, s.title);
        if (!ok) return null;
        return hits.where((h) => TitleMatcher.matches(titles, h.allTitles)).firstOrNull;
      }),
    );
    return found.whereType<SourceManga>().toList();
  }

  static Future<(Map<SourceID, List<SourceChapter>>, Map<SourceID, String>)> fetchChapters(
    Series s,
    List<SourceID> sources,
  ) async {
    final links = s.links.where((l) => sources.contains(l.source)).toList();
    final lists = <SourceID, List<SourceChapter>>{};
    final failures = <SourceID, String>{};
    await Future.wait(
      links.map((link) async {
        final src = SourceRegistry.source(link.source);
        if (src == null) return;
        try {
          lists[link.source] = await withTimeout(30, () => src.chapters(link));
        } catch (e) {
          failures[link.source] = describe(e);
        }
      }),
    );
    return (lists, failures);
  }

  /// One list, one entry per chapter, each filled from the best source that has it.
  static List<MergedChapter> merge(
    Map<SourceID, List<SourceChapter>> lists,
    List<SourceID> order,
    Map<String, SourceID> overrides,
  ) {
    final groups = <String, List<SourceChapter>>{};
    for (final list in lists.values) {
      for (final c in list) {
        (groups[c.mergeKey] ??= []).add(c);
      }
    }
    final merged = [
      for (final e in groups.entries)
        MergedChapter(
          key: e.key,
          number: e.value.map((c) => c.number).whereType<double>().firstOrNull,
          options: rank(e.value, order, overrides[e.key]),
        ),
    ];
    merged.sort((a, b) {
      if (a.number != null && b.number != null) return a.number!.compareTo(b.number!);
      if (a.number != null) return -1;
      if (b.number != null) return 1;
      return a.key.compareTo(b.key);
    });
    return merged;
  }

  static List<SourceChapter> rank(List<SourceChapter> options, List<SourceID> order, SourceID? pinned) {
    int score(SourceChapter c) {
      if (c.source == pinned) return -1;
      final i = order.indexOf(c.source);
      return i < 0 ? 1000 : i;
    }

    final indexed = options.indexed.toList()
      ..sort((a, b) {
        final c = score(a.$2).compareTo(score(b.$2));
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    return [for (final e in indexed) e.$2];
  }

  /// Loads a chapter's pages, falling back to the next source if the first one fails.
  static Future<(SourceChapter, List<PageRef>)> pages(MergedChapter chapter) async {
    Object lastError = SourceError('No source could load this chapter.');
    for (final option in chapter.options) {
      final src = SourceRegistry.source(option.source);
      if (src == null) continue;
      try {
        final pages = await withTimeout(30, () => src.pages(option));
        if (pages.isNotEmpty) return (option, pages);
        lastError = SourceError.noPages();
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError;
  }
}

/// Each series' per-site chapter lists, kept on disk so a series opens instantly;
/// the lists are then refreshed quietly in the background.
class ChapterCache {
  static final Map<String, Map<SourceID, List<SourceChapter>>> _memory = {};
  static Directory? _dir;

  static Future<File> _file(String seriesId) async {
    if (_dir == null) {
      final base = await getApplicationSupportDirectory();
      _dir = Directory('${base.path}/mio-chapters');
      await _dir!.create(recursive: true);
    }
    final safe = seriesId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return File('${_dir!.path}/$safe.json');
  }

  static Future<Map<SourceID, List<SourceChapter>>?> read(String seriesId) async {
    final mem = _memory[seriesId];
    if (mem != null) return mem;
    try {
      final f = await _file(seriesId);
      if (!await f.exists()) return null;
      final raw = await compute(_decode, await f.readAsString());
      return _memory[seriesId] = raw;
    } catch (_) {
      return null;
    }
  }

  static Map<SourceID, List<SourceChapter>> _decode(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    return {
      for (final e in j.entries) e.key: [for (final c in (e.value as List)) SourceChapter.fromJson(c as Map)],
    };
  }

  static Future<void> write(String seriesId, Map<SourceID, List<SourceChapter>> lists) async {
    _memory[seriesId] = lists;
    try {
      final f = await _file(seriesId);
      final data = jsonEncode({
        for (final e in lists.entries) e.key: [for (final c in e.value) c.toJson()],
      });
      await f.writeAsString(data);
    } catch (_) {}
  }
}

enum StatOutcome { ok, failed, timedOut }

/// How long each site takes to answer, from its last 20 requests, for Settings › Sources.
class SourceStats extends ChangeNotifier {
  SourceStats._() {
    final raw = KV.get<Map>('sourceStats');
    if (raw != null) {
      for (final e in raw.entries) {
        _samples[e.key as String] = [
          for (final s in (e.value as List)) ((s[0] as num).toDouble(), StatOutcome.values[s[1] as int]),
        ];
      }
    }
  }
  static final instance = SourceStats._();

  final Map<SourceID, List<(double, StatOutcome)>> _samples = {};

  void record(SourceID id, double seconds, StatOutcome outcome) {
    final list = _samples.putIfAbsent(id, () => []);
    list.add((seconds, outcome));
    if (list.length > 20) list.removeRange(0, list.length - 20);
    KV.set('sourceStats', {
      for (final e in _samples.entries) e.key: [for (final s in e.value) [s.$1, s.$2.index]],
    });
    notifyListeners();
  }

  double? typicalSeconds(SourceID id) {
    final ok = [for (final s in _samples[id] ?? const <(double, StatOutcome)>[]) if (s.$2 == StatOutcome.ok) s.$1]..sort();
    return ok.isEmpty ? null : ok[ok.length ~/ 2];
  }

  int _count(SourceID id, [StatOutcome? o]) =>
      (_samples[id] ?? const <(double, StatOutcome)>[]).where((s) => o == null || s.$2 == o).length;

  /// "0.8 s typical · 2 of 20 timed out"
  String? summary(SourceID id) {
    final n = _count(id);
    if (n == 0) return null;
    final parts = <String>[];
    final t = typicalSeconds(id);
    if (t != null) parts.add('${t.toStringAsFixed(1)} s typical');
    final to = _count(id, StatOutcome.timedOut);
    if (to > 0) parts.add('$to of $n timed out');
    final failed = _count(id, StatOutcome.failed);
    if (failed > 0) parts.add('$failed failed');
    return parts.join(' · ');
  }

  bool isSlow(SourceID id) {
    final n = _count(id);
    return (typicalSeconds(id) ?? 0) > 5 || (n >= 4 && _count(id, StatOutcome.timedOut) * 4 >= n);
  }

  Future<T> timed<T>(SourceID id, Future<T> Function() work) async {
    final sw = Stopwatch()..start();
    try {
      final v = await work();
      record(id, sw.elapsedMilliseconds / 1000, StatOutcome.ok);
      return v;
    } catch (e) {
      record(id, sw.elapsedMilliseconds / 1000, e is TimeoutError ? StatOutcome.timedOut : StatOutcome.failed);
      rethrow;
    }
  }
}

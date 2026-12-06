import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';
import '../sources/source.dart';
import 'tags.dart';

/// One reading session of one chapter: "read ch. 41 of X on Tuesday, from site Y, 12 minutes".
/// Title and tags are copied in, so history still reads and searches correctly after a title
/// leaves the library. Statistics, MAL sync and recommendations are built on this log.
class HistoryEntry {
  HistoryEntry({
    required this.id,
    required this.seriesId,
    required this.seriesTitle,
    required this.chapterKey,
    required this.chapterTitle,
    this.chapterNumber,
    required this.source,
    required this.start,
    required this.end,
    this.seconds = 0,
    this.lastPage = 0,
    this.pageCount,
    this.finished = false,
    this.tags = const [],
  });

  final String id;
  final String seriesId;
  String seriesTitle;
  final String chapterKey;
  String chapterTitle;
  double? chapterNumber;
  SourceID source;
  final DateTime start;
  DateTime end;

  /// Active reading time. Gaps of more than two minutes between page turns are not counted.
  int seconds;
  int lastPage;
  int? pageCount;
  bool finished;

  /// The title's pooled genres and tags (display names), as known when it was read.
  List<String> tags;

  Map<String, dynamic> toJson() => {
    'id': id,
    'seriesId': seriesId,
    'seriesTitle': seriesTitle,
    'chapterKey': chapterKey,
    'chapterTitle': chapterTitle,
    if (chapterNumber != null) 'chapterNumber': chapterNumber,
    'source': source,
    'start': start.millisecondsSinceEpoch,
    'end': end.millisecondsSinceEpoch,
    'seconds': seconds,
    'lastPage': lastPage,
    if (pageCount != null) 'pageCount': pageCount,
    'finished': finished,
    'tags': tags,
  };

  static HistoryEntry? fromJson(Map j) {
    final id = j['id'], sid = j['seriesId'], key = j['chapterKey'], start = j['start'];
    if (id is! String || sid is! String || key is! String || start is! num) return null;
    final s = DateTime.fromMillisecondsSinceEpoch(start.toInt());
    final e = j['end'];
    return HistoryEntry(
      id: id,
      seriesId: sid,
      seriesTitle: j['seriesTitle'] is String ? j['seriesTitle'] as String : '',
      chapterKey: key,
      chapterTitle: j['chapterTitle'] is String ? j['chapterTitle'] as String : key,
      chapterNumber: (j['chapterNumber'] as num?)?.toDouble(),
      source: j['source'] is String ? j['source'] as String : '',
      start: s,
      end: e is num ? DateTime.fromMillisecondsSinceEpoch(e.toInt()) : s,
      seconds: (j['seconds'] as num?)?.toInt() ?? 0,
      lastPage: (j['lastPage'] as num?)?.toInt() ?? 0,
      pageCount: (j['pageCount'] as num?)?.toInt(),
      finished: j['finished'] == true,
      tags: [for (final t in (j['tags'] as List? ?? [])) if (t is String) t],
    );
  }
}

/// Search settings for the History screen. Every part is optional; they combine with AND.
class HistoryQuery {
  String text = '';
  Set<String> include = {}; // tag keys (TagMerger.key)
  Set<String> exclude = {};
  DateTime? from; // inclusive, local day start
  DateTime? to; // inclusive, local day

  bool get isEmpty => text.trim().isEmpty && include.isEmpty && exclude.isEmpty && from == null && to == null;

  bool matches(HistoryEntry e) {
    if (from != null && e.end.isBefore(from!)) return false;
    if (to != null && !e.start.isBefore(DateTime(to!.year, to!.month, to!.day + 1))) return false;
    if (include.isNotEmpty || exclude.isNotEmpty) {
      final keys = {for (final t in e.tags) TagMerger.key(t)};
      if (!include.every(keys.contains)) return false;
      if (exclude.any(keys.contains)) return false;
    }
    // Every typed word must appear somewhere in the title, chapter name or site name.
    final words = [for (final w in text.split(RegExp(r'\s+'))) TitleMatcher.normalize(w)]..removeWhere((w) => w.isEmpty);
    if (words.isNotEmpty) {
      final hay = TitleMatcher.normalize('${e.seriesTitle} ${e.chapterTitle} ${SourceRegistry.name(e.source)}');
      if (!words.every(hay.contains)) return false;
    }
    return true;
  }
}

/// The dated reading log, kept in its own file (mio_history.json) so it never slows the library
/// save. Newest first. Capped at [maxEntries]; the oldest entries are dropped past that.
class HistoryStore extends ChangeNotifier {
  HistoryStore._();
  static final instance = HistoryStore._();

  static const maxEntries = 20000;

  /// Re-opening the same chapter within this gap continues the same entry instead of adding one.
  static const _resumeGap = Duration(minutes: 30);

  /// Page turns further apart than this don't count as reading time (put down the iPad).
  static const _idleGap = Duration(minutes: 2);

  List<HistoryEntry> entries = [];
  File? _file;
  Timer? _saveTimer;

  HistoryEntry? _active;
  DateTime? _lastTick;

  Future<void> load() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    _file = File('${dir.path}/mio_history.json');
    try {
      if (await _file!.exists()) {
        final j = jsonDecode(await _file!.readAsString());
        if (j is Map) entries = _parse(j);
      }
    } catch (_) {}
    _sort();
  }

  static List<HistoryEntry> _parse(Map j) => [
    for (final e in (j['entries'] as List? ?? []))
      if (e is Map) ?HistoryEntry.fromJson(e),
  ];

  // ---- Recording (called by the reader) ----

  /// A chapter became the current one in the reader. Closes the previous session first.
  void open({required Series series, required MergedChapter chapter, required SourceID source, int? pageCount, int page = 0}) {
    close();
    final now = DateTime.now();
    final recent = entries.where((e) => e.seriesId == series.id && e.chapterKey == chapter.key).firstOrNull;
    if (recent != null && now.difference(recent.end) < _resumeGap) {
      _active = recent
        ..source = source
        ..pageCount = pageCount ?? recent.pageCount
        ..end = now;
    } else {
      _active = HistoryEntry(
        id: '${now.microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}',
        seriesId: series.id,
        seriesTitle: series.title,
        chapterKey: chapter.key,
        chapterTitle: chapter.displayTitle,
        chapterNumber: chapter.number,
        source: source,
        start: now,
        end: now,
        lastPage: page,
        pageCount: pageCount,
        tags: [...series.genres],
      );
      entries.insert(0, _active!);
      if (entries.length > maxEntries) entries.removeRange(maxEntries, entries.length);
    }
    _lastTick = now;
    _changed();
  }

  /// The reader moved to page [index] (0-based) of the active chapter.
  void page(int index, {int? pageCount}) {
    final e = _active;
    if (e == null) return;
    _tick();
    if (pageCount != null) e.pageCount = pageCount;
    if (index > e.lastPage) e.lastPage = index;
    final n = e.pageCount;
    if (n != null && n > 0 && e.lastPage >= n - 1) e.finished = true;
    _changed();
  }

  /// Marks the active chapter as finished (e.g. the reader scrolled past its end).
  void finish() {
    final e = _active;
    if (e == null) return;
    _tick();
    e.finished = true;
    _changed();
  }

  /// The reader left the chapter, closed, or the app went to the background.
  void close() {
    if (_active == null) return;
    _tick();
    _active = null;
    _lastTick = null;
    _changed();
    unawaited(save());
  }

  void _tick() {
    final e = _active, last = _lastTick;
    if (e == null) return;
    final now = DateTime.now();
    if (last != null) {
      final gap = now.difference(last);
      e.seconds += (gap > _idleGap ? _idleGap : gap).inSeconds;
    }
    e.end = now;
    _lastTick = now;
  }

  // ---- Editing ----

  void delete(String id) {
    if (_active?.id == id) _active = null;
    entries.removeWhere((e) => e.id == id);
    _changed();
  }

  void deleteSeries(String seriesId) {
    if (_active?.seriesId == seriesId) _active = null;
    entries.removeWhere((e) => e.seriesId == seriesId);
    _changed();
  }

  void clear() {
    _active = null;
    entries.clear();
    _changed();
  }

  // ---- Queries ----

  List<HistoryEntry> search(HistoryQuery q) => q.isEmpty ? entries : entries.where(q.matches).toList();

  /// Every tag that appears in the history, by key, with a display name and how often it occurs.
  Map<String, ({String name, int count})> tagCounts() {
    final out = <String, ({String name, int count})>{};
    for (final e in entries) {
      for (final t in {for (final t in e.tags) TagMerger.key(t): t}.entries) {
        if (t.key.isEmpty) continue;
        final prev = out[t.key];
        out[t.key] = (name: prev?.name ?? t.value, count: (prev?.count ?? 0) + 1);
      }
    }
    return out;
  }

  // ---- Backup ----

  Map<String, dynamic> toJson() => {
    'version': 1,
    'entries': [for (final e in entries) e.toJson()],
  };

  /// Import from a backup: adds entries not already here (by id), never removes any.
  Future<void> mergeJson(Map j) async {
    final have = {for (final e in entries) e.id};
    entries.addAll(_parse(j).where((e) => have.add(e.id)));
    _sort();
    if (entries.length > maxEntries) entries.removeRange(maxEntries, entries.length);
    _changed();
    await save();
  }

  void _sort() => entries.sort((a, b) => b.start.compareTo(a.start));

  // ---- Saving ----

  void _changed() {
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 3), save);
  }

  Future<void> save() async {
    _saveTimer?.cancel();
    final f = _file;
    if (f == null) return;
    await compute(_write, (f.path, toJson()));
  }

  static Future<void> _write((String, Map<String, dynamic>) args) async {
    final (path, snap) = args;
    final tmp = File('$path.tmp');
    await tmp.writeAsString(jsonEncode(snap), flush: true);
    await tmp.rename(path);
  }
}

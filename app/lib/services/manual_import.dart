import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'chapter_service.dart';
import 'library_store.dart';
import 'source_quality.dart';

enum ImportState { matching, matched, failed }

/// Matches titles added in Manual Library Import to their chapters in the background, three at a
/// time, so the user can keep adding titles. A title that fails stays pending and is matched the
/// next time its page opens or the app starts.
class ManualImport extends ChangeNotifier {
  ManualImport._();
  static final instance = ManualImport._();

  LibraryStore get _store => LibraryStore.instance;

  final Map<String, ImportState> states = {};

  /// The chapter each title was matched to, for the import screen.
  final Map<String, MergedChapter> matched = {};
  final List<String> _queue = [];
  int _running = 0;
  static const _parallel = 3;

  void enqueue(String id) {
    states[id] = ImportState.matching;
    matched.remove(id);
    _queue.remove(id);
    _queue.add(id);
    notifyListeners();
    _pump();
  }

  /// Picks up imports left pending by an earlier session.
  void resumePending() {
    for (final s in _store.series.values) {
      if (s.importChapter != null && !states.containsKey(s.id)) enqueue(s.id);
    }
  }

  void _pump() {
    while (_running < _parallel && _queue.isNotEmpty) {
      final id = _queue.removeAt(0);
      _running++;
      unawaited(
        _match(id).whenComplete(() {
          _running--;
          _pump();
        }),
      );
    }
  }

  Future<void> _match(String id) async {
    var ok = false;
    try {
      ok = await _tryMatch(id);
    } catch (_) {}
    // Already applied elsewhere (e.g. its page was opened) counts as done.
    if (!ok && _store.series[id]?.importChapter == null) ok = true;
    states[id] = ok ? ImportState.matched : ImportState.failed;
    notifyListeners();
  }

  Future<bool> _tryMatch(String id) async {
    final enabled = _store.settings.enabledOrder;
    var s = _store.series[id];
    if (s == null) return false;
    var (lists, _) = await ChapterService.fetchChapters(s, enabled);
    if (lists.values.every((l) => l.isEmpty)) {
      // No linked site had chapters: look on the other enabled sites once.
      final found = await ChapterService.findOnOtherSources(s, enabled);
      if (found.isEmpty) return false;
      _store.mutate(id, (s) {
        for (final m in found) {
          s.setLink(m);
        }
      });
      s = _store.series[id]!;
      (lists, _) = await ChapterService.fetchChapters(s, enabled);
    }
    final order = _store.sourceOrder(s);
    final merged = SourceQuality.instance.apply(s, ChapterService.merge(lists, order, s.chapterOverrides), order);
    if (merged.isEmpty) return false;
    await ChapterCache.write(id, lists);
    final hit = _store.applyImport(id, merged);
    // Read marks go in first, so chapters below the typed one never show as updates.
    _store.ingest(merged, id);
    if (hit != null) matched[id] = hit;
    return hit != null || _store.series[id]?.importChapter == null;
  }
}

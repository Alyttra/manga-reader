import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../core/http.dart';
import '../core/kv.dart';
import '../models/models.dart';
import '../sources/source.dart';
import 'chapter_service.dart';

/// What one sample page of a copy (a source + scanlation group) looked like.
class CopyQuality {
  const CopyQuality({required this.width, required this.height, required this.bytes, required this.seconds, required this.checked});
  final int width;
  final int height;
  final int bytes;
  final double seconds;
  final DateTime checked;

  /// Higher = lighter compression at the same size.
  double get bytesPerPixel => width * height == 0 ? 0 : bytes / (width * height);

  String get label => '$width×$height';

  Map<String, dynamic> toJson() => {'w': width, 'h': height, 'b': bytes, 's': seconds, 't': checked.millisecondsSinceEpoch};

  static CopyQuality? fromJson(Object? j) {
    if (j is! Map) return null;
    return CopyQuality(
      width: (j['w'] as num?)?.toInt() ?? 0,
      height: (j['h'] as num?)?.toInt() ?? 0,
      bytes: (j['b'] as num?)?.toInt() ?? 0,
      seconds: (j['s'] as num?)?.toDouble() ?? 0,
      checked: DateTime.fromMillisecondsSinceEpoch((j['t'] as num?)?.toInt() ?? 0),
    );
  }
}

/// Judges which copy of a chapter is best, by checking ONE sample page per copy, once per title.
/// Quality is assumed to stay the same for the rest of that group's work on the site.
/// Translation quality is never judged. The user's own picks always win over this.
class SourceQuality extends ChangeNotifier {
  SourceQuality._() {
    final raw = KV.get<Map>(_key);
    if (raw != null) {
      for (final e in raw.entries) {
        final m = <String, CopyQuality>{};
        for (final c in ((e.value as Map?) ?? {}).entries) {
          final q = CopyQuality.fromJson(c.value);
          if (q != null) m[c.key as String] = q;
        }
        _data[e.key as String] = m;
      }
    }
  }
  static final instance = SourceQuality._();
  static const _key = 'sourceQuality';

  /// Which page of the shared chapter is sampled (0-based): page 4, past credits and covers.
  static const samplePage = 3;

  /// At most this many copies are checked per title.
  static const maxProbes = 10;

  /// When false (Settings), copies are ordered by source order only.
  static bool enabled = true;

  final Map<String, Map<String, CopyQuality>> _data = {};
  final Set<String> _running = {};

  static String copyKey(SourceID source, String? group) => '$source|${group ?? ''}';

  bool isChecking(String seriesId) => _running.contains(seriesId);

  Map<String, CopyQuality> forSeries(String seriesId) => _data[seriesId] ?? const {};

  /// This copy's result, or the same site's result for another group when this one wasn't checked.
  CopyQuality? of(String seriesId, SourceChapter c) {
    final m = forSeries(seriesId);
    return m[copyKey(c.source, c.group)] ?? m.entries.where((e) => e.key.startsWith('${c.source}|')).map((e) => e.value).firstOrNull;
  }

  void _save() {
    KV.set(_key, {
      for (final e in _data.entries) e.key: {for (final c in e.value.entries) c.key: c.value.toJson()},
    });
    notifyListeners();
  }

  void forget(String seriesId) {
    _data.remove(seriesId);
    _save();
  }

  /// For each copy, the earliest chapter it shares with another copy (ideally chapter 1).
  /// Copies that never share a chapter with another one don't need ranking and are skipped.
  static Map<String, SourceChapter> pickSamples(List<MergedChapter> chapters, {Set<String> skip = const {}}) {
    final sorted = [...chapters]..sort((a, b) => (a.number ?? double.infinity).compareTo(b.number ?? double.infinity));
    final out = <String, SourceChapter>{};
    for (final ch in sorted) {
      final keys = {for (final o in ch.options) copyKey(o.source, o.group)};
      if (keys.length < 2) continue;
      for (final o in ch.options) {
        final k = copyKey(o.source, o.group);
        if (skip.contains(k) || out.containsKey(k)) continue;
        out[k] = o;
      }
      if (out.length >= maxProbes) break;
    }
    return out;
  }

  /// Checks copies of this title that haven't been checked yet. Cheap to call often.
  Future<void> probeIfNeeded(String seriesId, List<MergedChapter> chapters, {bool force = false}) async {
    if (!enabled || _running.contains(seriesId)) return;
    if (force) _data.remove(seriesId);
    final known = forSeries(seriesId).keys.toSet();
    final todo = pickSamples(chapters, skip: known);
    if (todo.isEmpty) {
      if (force) _save();
      return;
    }
    _running.add(seriesId);
    notifyListeners();
    try {
      // One at a time, so it never competes with the page you're reading.
      for (final e in todo.entries) {
        final q = await _probe(e.value);
        if (q != null) (_data[seriesId] ??= {})[e.key] = q;
      }
    } finally {
      _running.remove(seriesId);
      _save();
    }
  }

  static Future<CopyQuality?> _probe(SourceChapter c) async {
    final src = SourceRegistry.source(c.source);
    if (src == null) return null;
    try {
      final first = (c.parts ?? [c]).first;
      final pages = await withTimeout(30, () => src.pages(first));
      if (pages.isEmpty) return null;
      final page = pages[min(samplePage, pages.length - 1)];
      final sw = Stopwatch()..start();
      final res = await Http.send(Uri.parse(page.url), headers: page.headers);
      final seconds = sw.elapsedMilliseconds / 1000;
      final size = await imageSize(res.bodyBytes);
      if (size == null) return null;
      return CopyQuality(width: size.$1, height: size.$2, bytes: res.bodyBytes.length, seconds: seconds, checked: DateTime.now());
    } catch (_) {
      return null;
    }
  }

  /// Reads an image's size from its header without decoding the pixels.
  static Future<(int, int)?> imageSize(Uint8List bytes) async {
    try {
      final buf = await ui.ImmutableBuffer.fromUint8List(bytes);
      final d = await ui.ImageDescriptor.encoded(buf);
      final r = (d.width, d.height);
      d.dispose();
      buf.dispose();
      return r;
    } catch (_) {
      return null;
    }
  }

  /// Orders one chapter's copies, best first:
  /// your pin for this chapter, then this title's preferred source, then the sharpest copy,
  /// then the least compressed, then reliable sites before flaky ones, then your source order.
  static List<SourceChapter> rank(
    List<SourceChapter> options,
    List<SourceID> order, {
    SourceID? pinned,
    SourceID? preferred,
    CopyQuality? Function(SourceChapter)? quality,
    bool Function(SourceID)? unreliable,
  }) {
    final q = [for (final o in options) enabled ? quality?.call(o) : null];
    final known = q.whereType<CopyQuality>().where((x) => x.width > 0).toList();
    // Steps measured from the best copy: within 15% of the widest counts as equally sharp,
    // within 50% of the least compressed as equally clean.
    final maxW = known.isEmpty ? 1 : known.map((x) => x.width).reduce(max);
    final maxB = known.isEmpty ? 1.0 : known.map((x) => x.bytesPerPixel).reduce(max);
    int? sizeTier(CopyQuality? x) => x == null || x.width <= 0 ? null : (log(maxW / x.width) / log(1.15)).floor();
    int? compTier(CopyQuality? x) =>
        x == null || x.bytesPerPixel <= 0 ? null : (log(maxB / x.bytesPerPixel) / log(1.5)).floor();
    // Unchecked copies sit with the weakest checked one, so they never jump ahead on a guess.
    final worstSize = known.isEmpty ? 0 : known.map((x) => sizeTier(x)!).reduce(max);
    final worstComp = known.isEmpty ? 0 : known.map((x) => compTier(x) ?? 0).reduce(max);
    List<num> key(int i) {
      final c = options[i];
      final oi = order.indexOf(c.source);
      return [
        c.source == pinned ? 0 : (c.source == preferred ? 1 : 2),
        sizeTier(q[i]) ?? worstSize,
        compTier(q[i]) ?? worstComp,
        (enabled && (unreliable?.call(c.source) ?? false)) ? 1 : 0,
        oi < 0 ? 1000 : oi,
        i,
      ];
    }

    final idx = List.generate(options.length, (i) => i)
      ..sort((a, b) {
        final ka = key(a), kb = key(b);
        for (var j = 0; j < ka.length; j++) {
          final c = ka[j].compareTo(kb[j]);
          if (c != 0) return c;
        }
        return 0;
      });
    return [for (final i in idx) options[i]];
  }

  /// Re-orders every chapter's copies for one title.
  List<MergedChapter> apply(Series s, List<MergedChapter> chapters, List<SourceID> order) {
    final preferred = s.preferredSources?.firstOrNull;
    return [
      for (final m in chapters)
        MergedChapter(
          key: m.key,
          number: m.number,
          aliases: m.aliases,
          doubts: m.doubts,
          sourceKeys: m.sourceKeys,
          options: rank(
            m.options,
            order,
            pinned: s.chapterOverrides[m.key],
            preferred: preferred,
            quality: (c) => of(s.id, c),
            unreliable: SourceStats.instance.isSlow,
          ),
        ),
    ];
  }
}

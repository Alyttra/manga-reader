// Lines up the same chapter across sources, even when sites number them differently.
//
// The one hard rule: every chapter a site lists ends up somewhere in the result. When the merger
// isn't sure two copies are the same chapter it keeps them apart and says why (MergedChapter.doubts),
// so the worst case is a visible duplicate, never a hidden or skipped chapter.

import '../models/models.dart';

class ChapterMerger {
  ChapterMerger._(this._order, this._overrides, this._name);

  /// One list, one entry per chapter, each with its copies best first.
  static List<MergedChapter> merge(
    Map<SourceID, List<SourceChapter>> lists,
    List<SourceID> order,
    Map<String, SourceID> overrides, {
    String Function(SourceID)? name,
  }) => ChapterMerger._(order, overrides, name ?? (id) => id)._run(lists);

  final List<SourceID> _order;
  final Map<String, SourceID> _overrides;
  final String Function(SourceID) _name;

  int _rankOf(SourceID id) {
    final i = _order.indexOf(id);
    return i < 0 ? 1 << 20 : i;
  }

  List<MergedChapter> _run(Map<SourceID, List<SourceChapter>> lists) {
    final sources = [
      for (final e in lists.entries)
        if (e.value.isNotEmpty) e.key,
    ]..sort((a, b) {
        final c = _rankOf(a).compareTo(_rankOf(b));
        return c != 0 ? c : a.compareTo(b);
      });
    if (sources.isEmpty) return [];

    final entries = <SourceID, List<_Entry>>{
      for (final id in sources) id: [for (final c in lists[id]!) _Entry(c)],
    };

    // 1. Sites that restart numbering every volume get one running number, but only when another
    //    site numbers straight through. Otherwise there's nothing to line up against.
    final resets = {for (final id in sources) if (_restartsPerVolume(entries[id]!)) id};
    final reference = sources.firstWhere((id) => !resets.contains(id), orElse: () => sources.first);
    if (!resets.contains(reference)) {
      for (final id in resets) {
        _renumberVolumes(id, entries[id]!);
      }
    }

    // 2. A whole site off by a fixed amount (prologue counted as 1, etc.), found by chapter titles.
    final refTitles = _uniqueTitles(entries[reference]!);
    for (final id in sources) {
      if (id != reference) _alignByTitle(id, entries[id]!, refTitles);
    }

    // 3. Renumbered chapters stay apart unless their title confirms where they belong.
    for (final id in resets) {
      if (id == reference) continue;
      for (final e in entries[id]!) {
        if (e.renumberedFrom == null) continue;
        final t = _titleKey(e.c.title);
        final refNumber = t == null ? null : refTitles[t];
        if (refNumber != null && refNumber == e.number) continue;
        e.apart = true;
        e.doubts.add(
          '${_name(id)} numbers chapters per volume (${e.renumberedFrom}). '
          'Placed by its position, not confirmed by title.',
        );
      }
    }

    // 4. Split chapters: one site has 10.1 + 10.2 where another has a whole 10.
    _joinSplits(sources, entries);

    // 5. Chapters without a number join a numbered chapter whose title matches exactly.
    _placeUnnumbered(sources, entries);

    // 6. Group, then pull out extras that landed on a regular chapter's number.
    final groups = <String, List<_Entry>>{};
    for (final id in sources) {
      for (final e in entries[id]!) {
        (groups[e.groupKey] ??= []).add(e);
      }
    }
    _separateExtras(groups);

    final mainKeys = groups.keys.toSet();
    final merged = [
      for (final g in groups.entries)
        MergedChapter(
          key: g.key,
          number: g.value.map((e) => e.number).whereType<double>().firstOrNull,
          options: rank([for (final e in g.value) e.chapter], _order, _overrides[g.key]),
          aliases: {
            for (final e in g.value)
              for (final a in e.aliases)
                if (!mainKeys.contains(a)) a,
          },
          doubts: [
            for (final e in g.value) ...e.doubts,
          ],
          sourceKeys: {for (final e in g.value) e.c.mergeKey},
        ),
    ];
    merged.sort((a, b) {
      if (a.number != null && b.number != null) {
        final c = a.number!.compareTo(b.number!);
        if (c != 0) return c;
        if (a.uncertain != b.uncertain) return a.uncertain ? 1 : -1;
        return a.key.compareTo(b.key);
      }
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

  // ---- Volume renumbering ----

  static double? _volume(String? v) => v == null ? null : double.tryParse(v.trim());

  /// True when at least two whole chapter numbers repeat in different volumes.
  static bool _restartsPerVolume(List<_Entry> list) {
    final vols = <double, Set<double>>{};
    for (final e in list) {
      final n = e.number, v = _volume(e.c.volume);
      if (n == null || v == null || n != n.roundToDouble()) continue;
      (vols[n] ??= {}).add(v);
    }
    return vols.values.where((s) => s.length > 1).length >= 2;
  }

  void _renumberVolumes(SourceID id, List<_Entry> list) {
    final maxPerVolume = <double, double>{};
    for (final e in list) {
      final v = _volume(e.c.volume), n = e.number;
      if (v == null || n == null) continue;
      final m = maxPerVolume[v];
      if (m == null || n > m) maxPerVolume[v] = n;
    }
    final vols = maxPerVolume.keys.toList()..sort();
    final offset = <double, double>{};
    var running = 0.0;
    for (final v in vols) {
      offset[v] = running;
      running += maxPerVolume[v]!.floorToDouble();
    }
    for (final e in list) {
      final v = _volume(e.c.volume), n = e.number;
      if (v == null || n == null) continue;
      e.renumberedFrom = 'Vol. ${ChapterKey.format(v)} Ch. ${ChapterKey.format(n)}';
      e.number = n + offset[v]!;
      e.note = 'Listed as ${e.renumberedFrom} on ${_name(id)}';
    }
  }

  // ---- Title matching ----

  static final _numberWords = RegExp(
    r'\b(?:vol(?:ume)?|chapter|chap|ch|episode|ep|part|pt)\.?\s*[0-9]+(?:\.[0-9]+)?\b',
    caseSensitive: false,
  );

  /// A chapter title reduced to its words, or null when it's too short or only a number.
  static String? _titleKey(String? title) {
    if (title == null) return null;
    final t = TitleMatcher.normalize(title.replaceAll(_numberWords, ' '));
    if (t.length < 5 || RegExp(r'^[0-9]+$').hasMatch(t)) return null;
    return t;
  }

  /// Title → number for titles that appear on exactly one numbered chapter.
  static Map<String, double> _uniqueTitles(List<_Entry> list) {
    final seen = <String, double?>{};
    for (final e in list) {
      final t = _titleKey(e.c.title);
      if (t == null || e.number == null) continue;
      seen[t] = seen.containsKey(t) && seen[t] != e.number ? null : e.number;
    }
    return {
      for (final e in seen.entries)
        if (e.value != null) e.key: e.value!,
    };
  }

  /// Shifts a whole site when at least 3 title matches agree on the same offset (and 80% of all
  /// matches do). A shifted chapter whose own title points somewhere else is kept apart.
  void _alignByTitle(SourceID id, List<_Entry> list, Map<String, double> refTitles) {
    final deltas = <double, int>{};
    var total = 0;
    for (final e in list) {
      final t = _titleKey(e.c.title);
      final r = t == null ? null : refTitles[t];
      if (r == null || e.number == null) continue;
      final d = double.parse((r - e.number!).toStringAsFixed(3));
      deltas[d] = (deltas[d] ?? 0) + 1;
      total++;
    }
    if (deltas.isEmpty) return;
    final best = deltas.entries.reduce((a, b) => a.value >= b.value ? a : b);
    if (best.key == 0 || best.value < 3 || best.value < total * 0.8) return;
    for (final e in list) {
      final n = e.number;
      if (n == null) continue;
      e.number = n + best.key;
      e.note = 'Numbered ${ChapterKey.format(n)} on ${_name(id)}; lined up by chapter titles';
      final t = _titleKey(e.c.title);
      final r = t == null ? null : refTitles[t];
      if (r != null && r != e.number) {
        e.apart = true;
        e.doubts.add('${_name(id)} numbers this ${ChapterKey.format(n)}, but its title matches chapter ${ChapterKey.format(r)}.');
      }
    }
  }

  // ---- Split chapters ----

  /// Fraction digits of n when it's N.1 … N.9, else null.
  static int? _part(double n) {
    final tenths = ((n - n.floorToDouble()) * 10);
    final r = tenths.roundToDouble();
    if ((tenths - r).abs() > 1e-6 || r < 1 || r > 9) return null;
    return r.toInt();
  }

  void _joinSplits(List<SourceID> sources, Map<SourceID, List<_Entry>> entries) {
    // Whole and decimal numbers each site has.
    final whole = <SourceID, Set<double>>{};
    final keysBySource = <SourceID, Set<String>>{};
    for (final id in sources) {
      for (final e in entries[id]!) {
        if (e.apart) continue;
        final n = e.number;
        if (n != null && n == n.roundToDouble()) (whole[id] ??= {}).add(n);
        (keysBySource[id] ??= {}).add(e.groupKey);
      }
    }
    for (final id in sources) {
      final list = entries[id]!;
      final byBase = <double, List<_Entry>>{};
      for (final e in list) {
        final n = e.number;
        if (e.apart || n == null || _part(n) == null) continue;
        (byBase[n.floorToDouble()] ??= []).add(e);
      }
      for (final b in byBase.entries) {
        final base = b.key;
        if (whole[id]?.contains(base) ?? false) continue;
        final all = b.value..sort((a, c) => a.number!.compareTo(c.number!));
        // Must start .1, .2, … .k with k ≥ 2: a lone 10.5 is an extra, not half of 10. A stray
        // 10.5 next to 10.1 + 10.2 stays a chapter of its own.
        final present = {for (final p in all) _part(p.number!)!};
        var k = 0;
        while (present.contains(k + 1)) {
          k++;
        }
        if (k < 2) continue;
        final parts = [for (final p in all) if (_part(p.number!)! <= k) p];
        final numbers = {for (final p in parts) _part(p.number!)!};
        final otherHasWhole = sources.any((o) => o != id && (whole[o]?.contains(base) ?? false));
        if (!otherHasWhole) continue;
        // If another site lists the whole chapter AND these parts on their own, the parts are
        // real chapters there. Sites that only split it (like this one) don't count.
        final partKeys = {for (final p in parts) p.groupKey};
        if (sources.any((o) =>
            o != id &&
            (whole[o]?.contains(base) ?? false) &&
            (keysBySource[o]?.any(partKeys.contains) ?? false))) {
          continue;
        }

        // One copy per group, so two groups' 10.1 + 10.2 become two joined copies.
        final byGroup = <String?, List<_Entry>>{};
        for (final p in parts) {
          (byGroup[p.c.group] ??= []).add(p);
        }
        for (final g in byGroup.values) {
          final gNums = {for (final p in g) _part(p.number!)!};
          if (gNums.length != numbers.length) continue; // this group doesn't have every part
          final joined = _Entry(
            g.first.c.copyWith(
              number: base,
              parts: [for (final p in g) p.chapter],
              note: 'Joined from ${g.map((p) => ChapterKey.format(p.number!)).join(' + ')} on ${_name(id)}',
            ),
          )
            ..number = base
            ..aliases.addAll(g.map((p) => p.groupKey));
          list.removeWhere(g.contains);
          list.add(joined);
        }
      }
    }
  }

  // ---- Chapters without a number ----

  void _placeUnnumbered(List<SourceID> sources, Map<SourceID, List<_Entry>> entries) {
    final titleToKeys = <String, Set<String>>{};
    final keyNumber = <String, double>{};
    for (final id in sources) {
      for (final e in entries[id]!) {
        final t = _titleKey(e.c.title);
        if (t == null || e.number == null || e.apart) continue;
        (titleToKeys[t] ??= {}).add(e.groupKey);
        keyNumber[e.groupKey] = e.number!;
      }
    }
    for (final id in sources) {
      for (final e in entries[id]!) {
        if (e.number != null || e.apart) continue;
        final t = _titleKey(e.c.title);
        final keys = t == null ? null : titleToKeys[t];
        if (keys == null || keys.length != 1) continue;
        e.aliases.add(e.groupKey);
        e.number = keyNumber[keys.first];
        e.note = 'No chapter number on ${_name(id)}; matched by title';
      }
    }
  }

  // ---- Extras ----

  static final _extraWords = RegExp(
    r'\b(?:extra|extras|omake|special|side ?story|bonus|afterword|interlude|illustrations?)\b',
    caseSensitive: false,
  );

  static bool _isExtra(SourceChapter c) => c.title != null && _extraWords.hasMatch(c.title!);

  void _separateExtras(Map<String, List<_Entry>> groups) {
    final add = <String, List<_Entry>>{};
    for (final g in groups.entries) {
      final list = g.value;
      if (list.map((e) => e.c.source).toSet().length < 2) continue;
      // 16.5 on two sites is the same bonus chapter even when only one calls it an extra.
      final n = list.map((e) => e.number).whereType<double>().firstOrNull;
      if (n != null && n != n.roundToDouble()) continue;
      final extras = list.where((e) => _isExtra(e.c)).toList();
      if (extras.isEmpty || extras.length == list.length) continue;
      // Only when a whole site disagrees; one group's odd title on the same site isn't enough.
      final extraSources = extras.map((e) => e.c.source).toSet();
      final regularSources = list.where((e) => !_isExtra(e.c)).map((e) => e.c.source).toSet();
      if (extraSources.any(regularSources.contains)) continue;
      for (final e in extras) {
        list.remove(e);
        e.apart = true;
        e.doubts.add(
          '${_name(e.c.source)} calls this an extra, but other sites\' chapter ${g.key} is a regular chapter.',
        );
        (add[e.groupKey] ??= []).add(e);
      }
    }
    groups.addAll(add);
  }
}

class _Entry {
  _Entry(this.c) : number = c.number;
  final SourceChapter c;
  double? number;
  String? note;
  String? renumberedFrom;
  bool apart = false;
  final List<String> doubts = [];
  final Set<String> aliases = {};

  String get _baseKey {
    if (number != null) return ChapterKey.format(number!);
    final t = TitleMatcher.normalize(c.title ?? '');
    return t.isEmpty ? 'oneshot' : 't:$t';
  }

  /// Doubtful copies get a key of their own so they never share an entry with a real chapter.
  String get groupKey => apart ? '${c.source}~${c.volume == null ? '' : 'v${c.volume}.'}${c.mergeKey}' : _baseKey;

  SourceChapter get chapter =>
      (number == c.number && note == null) ? c : c.copyWith(number: number, note: note);
}

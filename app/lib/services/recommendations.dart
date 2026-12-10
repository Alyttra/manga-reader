// Personal recommendations, built from what's already in the library. Titles you're Reading or
// have Read add weight to their tags; Dropped titles take it away. Those weights pick MyAnimeList
// genres to search, rank what comes back, and anything already in the library is hidden.
// "Because you read X" rows come from MyAnimeList's own per-title recommendation lists.

import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/http.dart';
import '../core/kv.dart';
import '../models/models.dart';
import 'discover_model.dart';
import 'library_store.dart';
import 'mal.dart';
import 'tags.dart';

/// One recommended title, with the tags that made it a match.
class Pick {
  Pick(this.manga, this.score, this.because);
  final RatedManga manga;
  final double score;
  final List<String> because;
}

/// "Because you read X": MyAnimeList's recommendations for one library title.
class SeedRow {
  SeedRow(this.seedTitle, this.items);
  final String seedTitle;
  final List<RatedManga> items;
}

/// The pure part: taste weights and ranking. Kept free of I/O so it can be tested.
class Taste {
  Taste(this.weights, this.names);

  /// Tag key → weight. Positive means you like it, negative means you dropped titles with it.
  final Map<String, double> weights;

  /// Tag key → a readable name, taken from your titles.
  final Map<String, String> names;

  /// Format tags say how a title is drawn or published, not what it's about.
  static const ignored = {
    'longstrip', 'webtoon', 'webtoons', 'fullcolor', 'manga', 'manhwa', 'manhua', 'oneshot', '4koma',
    'webcomic', 'adaptation', 'doujinshi', 'awardwinning', 'officialcolored', 'anthology',
  };

  static const recentDays = 60;
  static const famousFloor = 30000;
  static const famePenalty = 0.6;

  static Taste of(Iterable<Series> all, {DateTime? now}) {
    final t = now ?? DateTime.now();
    final w = <String, double>{};
    final names = <String, String>{};
    for (final s in all) {
      if (!s.inLibrary) continue;
      var base = switch (s.readStatus) {
        ReadStatus.reading || ReadStatus.completed => 1.0,
        ReadStatus.dropped => -1.0,
        ReadStatus.planning || null => 0.0,
      };
      if (base == 0) continue;
      if (s.lastRead != null && t.difference(s.lastRead!).inDays < recentDays) base *= 1.5;
      final keys = <String>{};
      for (final g in s.genres) {
        final k = TagMerger.key(g);
        if (k.isEmpty || ignored.contains(k)) continue;
        if (keys.add(k)) names.putIfAbsent(k, () => g);
      }
      if (keys.isEmpty) continue;
      // A title with 40 tags shouldn't outweigh one with 5.
      final per = base / sqrt(keys.length);
      for (final k in keys) {
        w[k] = (w[k] ?? 0) + per;
      }
    }
    return Taste(w, names);
  }

  bool get isEmpty => !weights.values.any((v) => v > 0);

  /// Liked tags, strongest first.
  List<String> get liked => (weights.entries.where((e) => e.value > 0).toList()..sort((a, b) => b.value.compareTo(a.value)))
      .map((e) => e.key)
      .toList();

  /// Tags that come mostly from dropped titles.
  List<String> get disliked =>
      (weights.entries.where((e) => e.value <= -0.5).toList()..sort((a, b) => a.value.compareTo(b.value)))
          .map((e) => e.key)
          .toList();

  String nameOf(String key) => names[key] ?? key;

  /// How well a title fits: matching tag weights (spread over how many tags it has), plus a
  /// little for a good MyAnimeList score, minus a penalty for being very famous.
  Pick rank(RatedManga m) {
    final keys = {for (final g in m.genreNames) TagMerger.key(g)}..removeWhere((k) => k.isEmpty || ignored.contains(k));
    var match = 0.0;
    for (final k in keys) {
      match += weights[k] ?? 0;
    }
    if (keys.isNotEmpty) match /= sqrt(keys.length);
    final quality = ((m.score ?? 6.5) - 6.5).clamp(-2.0, 3.0);
    final because = keys.where((k) => (weights[k] ?? 0) > 0).toList()..sort((a, b) => weights[b]!.compareTo(weights[a]!));
    // Famous titles are ones you've likely seen already, so they lose ground: nothing under
    // 30k readers, then 0.6 off per tenfold increase above that (so 300k readers costs 0.6).
    final fame = m.members == null ? 0.0 : (log(m.members! / famousFloor) / ln10).clamp(0.0, 2.0);
    return Pick(m, match + 0.3 * quality - famePenalty * fame, [for (final k in because.take(3)) nameOf(k)]);
  }
}

/// Library membership, by MyAnimeList id or by any title.
class LibraryFilter {
  LibraryFilter(Iterable<Series> all) {
    for (final s in all) {
      if (!s.inLibrary) continue;
      final id = s.malId;
      if (id != null) malIds.add(id);
      titleKeys.addAll(TitleMatcher.keys([s.title, ...s.altTitles]));
    }
  }
  final Set<int> malIds = {};
  final Set<String> titleKeys = {};

  bool has(RatedManga m) => malIds.contains(m.malId) || TitleMatcher.keys(m.allTitles).any(titleKeys.contains);
}

Map<String, dynamic> ratedToJson(RatedManga m) => {
  'id': m.malId,
  't': m.title,
  if (m.englishTitle != null) 'e': m.englishTitle,
  'a': m.allTitles,
  if (m.coverUrl != null) 'c': m.coverUrl,
  if (m.score != null) 's': m.score,
  if (m.type != null) 'y': m.type,
  if (m.contentRating != null) 'r': m.contentRating!.name,
  if (m.members != null) 'm': m.members,
  'g': m.genreNames,
};

RatedManga ratedFromJson(Map j) => RatedManga(
  malId: (j['id'] as num).toInt(),
  title: '${j['t']}',
  englishTitle: j['e'] as String?,
  allTitles: [for (final t in (j['a'] as List? ?? [])) '$t'],
  coverUrl: j['c'] as String?,
  score: (j['s'] as num?)?.toDouble(),
  type: j['y'] as String?,
  contentRating: ContentRating.parse(j['r'] as String?),
  genreNames: [for (final g in (j['g'] as List? ?? [])) '$g'],
  members: (j['m'] as num?)?.toInt(),
);

/// Fetches and keeps the "For you" lists. Results are cached for 12 hours so opening the page
/// doesn't spend MyAnimeList requests every time; pull to refresh forces a new fetch.
class Recommendations extends ChangeNotifier {
  Recommendations._();
  static final instance = Recommendations._();

  static const _cacheKey = 'recs.v2';
  static const maxAge = Duration(hours: 12);

  List<RatedManga> _pool = [];
  List<SeedRow> _seeds = [];
  DateTime? fetched;
  bool loading = false;
  String? error;

  Taste get taste => Taste.of(LibraryStore.instance.series.values);

  bool _allowed(RatedManga m) {
    final r = m.contentRating;
    return r == null || LibraryStore.instance.settings.allowedRatings.contains(r);
  }

  /// Ranked tag picks, with library titles and disallowed content levels hidden.
  List<Pick> get picks {
    final lib = LibraryFilter(LibraryStore.instance.series.values);
    final t = taste;
    final out = [
      for (final m in _pool)
        if (!lib.has(m) && _allowed(m)) t.rank(m),
    ]..sort((a, b) => b.score.compareTo(a.score));
    return out.where((p) => p.score > 0).toList();
  }

  List<SeedRow> get seeds {
    final lib = LibraryFilter(LibraryStore.instance.series.values);
    return [
      for (final s in _seeds)
        if (s.items.any((m) => !lib.has(m))) SeedRow(s.seedTitle, [for (final m in s.items) if (!lib.has(m)) m]),
    ];
  }

  void load({bool force = false}) {
    if (loading) return;
    if (!force && _pool.isEmpty && _seeds.isEmpty) _readCache();
    if (!force && fetched != null && DateTime.now().difference(fetched!) < maxAge) {
      notifyListeners();
      return;
    }
    _fetch();
  }

  void _readCache() {
    final c = KV.get<Map>(_cacheKey);
    if (c == null) return;
    try {
      fetched = DateTime.fromMillisecondsSinceEpoch(c['d'] as int);
      _pool = [for (final m in (c['p'] as List)) ratedFromJson(m as Map)];
      _seeds = [
        for (final s in (c['s'] as List))
          SeedRow('${s['t']}', [for (final m in (s['i'] as List)) ratedFromJson(m as Map)]),
      ];
    } catch (_) {
      fetched = null;
    }
  }

  void _writeCache() => KV.set(_cacheKey, {
    'd': fetched!.millisecondsSinceEpoch,
    'p': [for (final m in _pool) ratedToJson(m)],
    's': [
      for (final s in _seeds) {'t': s.seedTitle, 'i': [for (final m in s.items) ratedToJson(m)]},
    ],
  });

  Future<void> _fetch() async {
    loading = true;
    error = null;
    notifyListeners();
    final t = taste;
    final store = LibraryStore.instance;
    final pool = <int, RatedManga>{};
    final seeds = <SeedRow>[];
    var failures = 0;
    var requests = 0;
    try {
      final genres = DiscoverModel.instance.malGenres.isNotEmpty
          ? DiscoverModel.instance.malGenres
          : (await DiscoverModel.fetchMalGenres() ?? const <SourceTag>[]);
      final idOf = {for (final g in genres) g.key: g.value};
      final liked = [for (final k in t.liked) ?idOf[k]].take(5).toList();
      final disliked = [for (final k in t.disliked) ?idOf[k]].where((id) => !liked.contains(id)).take(3).toList();
      final sfw = !store.settings.allowedRatings.contains(ContentRating.erotica) &&
          !store.settings.allowedRatings.contains(ContentRating.pornographic);

      // Page 1 of "best rated" is the all-time famous list, so look deeper, at a different spot
      // each refresh. Single genres first, then pairs (pairs are narrower, so they start nearer
      // the top). The score floor keeps it good; the fame penalty in rank() does the rest.
      final rng = Random();
      final queries = <(List<String>, int)>[
        for (final g in liked.take(4)) ([g], 3 + rng.nextInt(6)),
        if (liked.length >= 2) (liked.take(2).toList(), 2 + rng.nextInt(3)),
        if (liked.length >= 3) ([liked[0], liked[2]], 1 + rng.nextInt(3)),
      ];
      for (final (q, page) in queries) {
        requests++;
        try {
          await JikanPacer.slot();
          final (items, _) = await withTimeout(
            15,
            () => MyAnimeList.topRated(include: q, exclude: disliked, page: page, sfw: sfw, minScore: '7'),
          );
          for (final m in items) {
            pool[m.malId] = m;
          }
          MalRatings.instance.remember(items);
        } catch (_) {
          failures++;
        }
      }

      // "Because you read": the three most recently read titles that MyAnimeList knows.
      final recent = store.series.values
          .where((s) => s.inLibrary && s.malId != null && (s.readStatus == ReadStatus.reading || s.readStatus == ReadStatus.completed))
          .toList()
        ..sort((a, b) => (b.lastRead ?? b.dateAdded).compareTo(a.lastRead ?? a.dateAdded));
      for (final s in recent.take(3)) {
        requests++;
        try {
          await JikanPacer.slot();
          final items = await withTimeout(15, () => MyAnimeList.similar(s.malId!));
          if (items.isNotEmpty) seeds.add(SeedRow(s.title, items.take(12).toList()));
        } catch (_) {
          failures++;
        }
      }
    } catch (e) {
      error = describe(e);
    }
    if (requests > 0 && failures == requests) {
      error ??= "MyAnimeList didn't answer. Pull to try again.";
    } else if (error == null) {
      _pool = pool.values.toList();
      _seeds = seeds;
      fetched = DateTime.now();
      _writeCache();
    }
    loading = false;
    notifyListeners();
  }
}

/// "Similar series" on a title's page, cached per title for a week.
class SimilarSeries {
  static const maxAge = Duration(days: 7);

  static Future<List<RatedManga>> of(int malId) async {
    final key = 'similar.$malId';
    final c = KV.get<Map>(key);
    if (c != null) {
      final d = DateTime.fromMillisecondsSinceEpoch(c['d'] as int);
      if (DateTime.now().difference(d) < maxAge) return [for (final m in (c['i'] as List)) ratedFromJson(m as Map)];
    }
    await JikanPacer.slot();
    final items = (await withTimeout(15, () => MyAnimeList.similar(malId))).take(15).toList();
    KV.set(key, {
      'd': DateTime.now().millisecondsSinceEpoch,
      'i': [for (final m in items) ratedToJson(m)],
    });
    return items;
  }
}

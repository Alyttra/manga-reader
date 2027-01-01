// MyAnimeList data through Tenrai (same JSON as Jikan v4; the public Jikan API shut down
// on 2026-10-01). Scores for cards, the Discover rating sort, author works, title facts.

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/http.dart';
import '../core/kv.dart';
import '../models/models.dart';
import 'tags.dart';

class RatedManga {
  RatedManga({
    required this.malId,
    required this.title,
    this.englishTitle,
    required this.allTitles,
    this.coverUrl,
    this.score,
    this.type,
    this.contentRating,
    this.genreNames = const [],
    this.members,
  });
  final int malId;
  final String title;
  final String? englishTitle;
  final List<String> allTitles;
  final String? coverUrl;
  final double? score;
  final String? type;
  final ContentRating? contentRating;
  final List<String> genreNames;

  /// How many people have it on their list: a measure of how famous it is.
  final int? members;
}

class MyAnimeList {
  static const api = 'https://api.tenrai.org/v1';

  static Future<Map<String, dynamic>> _get(Uri url) async {
    try {
      return (await Http.json(url)) as Map<String, dynamic>;
    } on HttpStatusError catch (e) {
      if (e.status != 429) rethrow;
      await Future.delayed(const Duration(milliseconds: 1500));
      return (await Http.json(url)) as Map<String, dynamic>;
    }
  }

  static Future<List<SourceTag>> genres() async {
    final r = await _get(Uri.parse('$api/genres/manga'));
    return [
      for (final g in (r['data'] as List)) SourceTag(source: 'mal', value: '${g['mal_id']}', name: g['name'] as String),
    ];
  }

  static Future<(List<RatedManga>, bool)> topRated({
    required List<String> include,
    required List<String> exclude,
    required int page,
    required bool sfw,
    String minScore = '1',
  }) async {
    final q = <(String, String)>[
      ('order_by', 'score'),
      ('sort', 'desc'),
      ('min_score', minScore),
      ('page', '$page'),
      ('limit', '25'),
      if (include.isNotEmpty) ('genres', include.join(',')),
      if (exclude.isNotEmpty) ('genres_exclude', exclude.join(',')),
      if (sfw) ('sfw', 'true'),
    ];
    final r = await _get(Http.url('$api/manga', q));
    final items = [
      for (final m in (r['data'] as List))
        if (!const ['Light Novel', 'Novel'].contains(m['type'])) rated(m as Map),
    ];
    return (items, (r['pagination']?['has_next_page'] as bool?) ?? false);
  }

  /// Title search, most-read first so the main series beats spin-offs. 429 is passed on.
  static Future<List<RatedManga>> search(String title) async {
    final r = await Http.json(
      Http.url('$api/manga', [('q', title), ('limit', '15'), ('order_by', 'members'), ('sort', 'desc')]),
    ) as Map;
    return [for (final m in (r['data'] as List)) rated(m as Map)];
  }

  static Future<RatedManga> manga(int id) async {
    final r = await Http.json(Uri.parse('$api/manga/$id')) as Map;
    return rated(r['data'] as Map);
  }

  /// Everything MyAnimeList lists for a person (author or artist).
  static Future<List<RatedManga>> worksByPerson(String name) async {
    final people = await Http.json(
      Http.url('$api/people', [('q', name), ('limit', '10'), ('order_by', 'favorites'), ('sort', 'desc')]),
    ) as Map;
    // MyAnimeList writes "Oda, Eiichiro"; compare the words in any order.
    List<String> words(String s) =>
        s.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)).where((w) => w.isNotEmpty).toList()..sort();
    final want = words(name).join(' ');
    final person = (people['data'] as List).where((p) => words('${p['name']}').join(' ') == want).firstOrNull;
    if (person == null) return [];
    final r = await Http.json(Uri.parse('$api/people/${person['mal_id']}/manga')) as Map;
    final seen = <int>{};
    final out = <RatedManga>[];
    for (final w in (r['data'] as List)) {
      final m = w['manga'] as Map;
      final id = (m['mal_id'] as num).toInt();
      if (!seen.add(id)) continue;
      final img = m['images']?['jpg'];
      out.add(
        RatedManga(
          malId: id,
          title: m['title'] as String,
          allTitles: [m['title'] as String],
          coverUrl: (img?['large_image_url'] ?? img?['image_url']) as String?,
        ),
      );
    }
    return out;
  }

  /// MyAnimeList's reader recommendations for one title ("if you liked X"), most votes first.
  /// The list only carries a title and cover, so scores and levels are filled in elsewhere.
  static Future<List<RatedManga>> similar(int id) async {
    final r = await _get(Uri.parse('$api/manga/$id/recommendations'));
    final out = <RatedManga>[];
    final seen = <int>{};
    for (final rec in (r['data'] as List? ?? [])) {
      final m = rec['entry'] as Map?;
      if (m == null || m['mal_id'] == null) continue;
      final mid = (m['mal_id'] as num).toInt();
      if (mid == id || !seen.add(mid)) continue;
      final img = m['images']?['jpg'];
      out.add(
        RatedManga(
          malId: mid,
          title: '${m['title']}',
          allTitles: ['${m['title']}'],
          coverUrl: (img?['large_image_url'] ?? img?['image_url']) as String?,
        ),
      );
    }
    return out;
  }

  static List<String> _names(dynamic l) => [for (final g in (l as List? ?? [])) '${g['name']}'];

  static RatedManga rated(Map m) {
    final titles = <String>[
      m['title'] as String,
      ...[for (final t in (m['title_synonyms'] as List? ?? [])) '$t'],
      ...[for (final t in (m['titles'] as List? ?? [])) '${t['title']}'],
      if (m['title_english'] != null) m['title_english'] as String,
      if (m['title_japanese'] != null) m['title_japanese'] as String,
    ];
    final img = m['images']?['jpg'];
    final levelNames = [..._names(m['genres']), ..._names(m['explicit_genres']), ..._names(m['themes'])];
    final keys = {for (final n in levelNames) TagMerger.key(n)};
    final level = keys.contains('hentai')
        ? ContentRating.pornographic
        : keys.contains('erotica')
        ? ContentRating.erotica
        : keys.contains('ecchi')
        ? ContentRating.suggestive
        : ContentRating.safe;
    return RatedManga(
      malId: (m['mal_id'] as num).toInt(),
      title: m['title'] as String,
      englishTitle: m['title_english'] as String?,
      allTitles: titles,
      coverUrl: (img?['large_image_url'] ?? img?['image_url']) as String?,
      score: (m['score'] as num?)?.toDouble(),
      type: m['type'] as String?,
      contentRating: level,
      genreNames: [...levelNames, ..._names(m['demographics'])],
      members: (m['members'] as num?)?.toInt(),
    );
  }

  /// An exact title match, most popular first; else a close one ("Solo Leveling (Webtoon)").
  static RatedManga? best(List<RatedManga> items, List<String> titles) {
    final comics = items.where((m) => !const ['Light Novel', 'Novel'].contains(m.type)).toList();
    final exact = comics.where((m) => TitleMatcher.matches(m.allTitles, titles)).firstOrNull;
    if (exact != null) return exact;
    final ours = TitleMatcher.keys(titles).where((k) => k.length >= 6).toList();
    return comics.where((m) {
      return TitleMatcher.keys(m.allTitles).any((theirs) {
        return ours.any((o) {
          final (short, long) = o.length <= theirs.length ? (o, theirs) : (theirs, o);
          return long.contains(short) && short.length / long.length >= 0.75;
        });
      });
    }).firstOrNull;
  }
}

/// Keeps every MyAnimeList request inside its limits: 3 a second and about 60 a minute.
class JikanPacer {
  static final List<DateTime> _sent = [];

  static Future<void> slot() async {
    while (true) {
      final now = DateTime.now();
      _sent.removeWhere((d) => now.difference(d).inSeconds >= 60);
      final lastSecond = _sent.where((d) => now.difference(d).inMilliseconds < 1000).length;
      if (_sent.length < 55 && lastSecond < 3) break;
      await Future.delayed(Duration(milliseconds: _sent.length >= 55 ? 1000 : 350));
    }
    _sent.add(DateTime.now());
  }
}

/// MyAnimeList scores for title cards, looked up lazily and cached on the device. Titles with
/// a MyAnimeList id (MangaDex lists one) are fetched by id; others by a title search.
class MalRatings extends ChangeNotifier {
  MalRatings._() {
    final raw = KV.get<Map>('malRatings.v3');
    if (raw != null) {
      for (final e in raw.entries) {
        final v = e.value as Map;
        _scores[e.key as String] = (v['s'] as num).toDouble();
        _dates[e.key as String] = DateTime.fromMillisecondsSinceEpoch(v['d'] as int);
        final r = ContentRating.parse(v['r'] as String?);
        if (r != null) _levels[e.key as String] = r;
      }
    }
  }
  static final instance = MalRatings._();

  final Map<String, double> _scores = {};
  final Map<String, ContentRating> _levels = {};
  final Map<String, String> _problems = {};
  final Map<String, DateTime> _dates = {};
  final List<(String, List<String>, int?)> _pending = [];
  String? _inFlight;
  bool _pumping = false;
  Timer? _saveTimer;

  static String key(String title) => TitleMatcher.normalize(title);

  final Map<String, _KeyNotifier> _keyed = {};

  /// Changes when this one title's score arrives, so a card redraws only for its own answer.
  Listenable listenTo(String title) => _keyed.putIfAbsent(key(title), _KeyNotifier.new);

  /// True once a lookup for the title has finished (found or not found), or failed.
  bool hasAnswer(String title) {
    final k = key(title);
    return _fresh(k);
  }

  void _poke(String k) => _keyed[k]?.poke();

  double? score(String title) {
    final s = _scores[key(title)];
    return (s == null || s < 0) ? null : s;
  }

  ContentRating? level(String title) => _levels[key(title)];

  String? problem(String title) {
    final k = key(title);
    if (_problems[k] != null) return _problems[k];
    final s = _scores[k];
    if (s != null && s < 0) return 'No MyAnimeList score found for this title.';
    if (_inFlight == k || _pending.any((p) => p.$1 == k)) return 'Looking up the MyAnimeList score…';
    return null;
  }

  bool _fresh(String k) {
    final s = _scores[k], d = _dates[k];
    if (s == null || d == null) return false;
    return DateTime.now().difference(d) < Duration(days: s >= 0 ? 14 : 1);
  }

  void want(String title, {List<String> altTitles = const [], int? malId}) {
    final k = key(title);
    if (k.isEmpty || _fresh(k) || _inFlight == k) return;
    _pending.removeWhere((p) => p.$1 == k);
    _pending.add((k, [title, ...altTitles], malId));
    _pump();
  }

  /// A card left the screen before its turn: don't spend a request on it.
  void cancel(String title) {
    final k = key(title);
    _pending.removeWhere((p) => p.$1 == k);
  }

  /// Scores already known from a MyAnimeList list (the Discover rating sort).
  void remember(List<RatedManga> items) {
    for (final m in items) {
      for (final t in [m.title, ?m.englishTitle]) {
        final k = key(t);
        if (k.isEmpty) continue;
        _scores[k] = m.score ?? -1;
        if (m.contentRating != null) _levels[k] = m.contentRating!;
        _dates[k] = DateTime.now();
      }
    }
    _scheduleSave();
    for (final n in _keyed.values) {
      n.poke();
    }
    notifyListeners();
  }

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    var failuresInARow = 0;
    while (_pending.isNotEmpty) {
      // Newest card first, so what's on screen fills in before what you've scrolled past.
      final next = _pending.removeLast();
      if (_fresh(next.$1)) continue;
      await JikanPacer.slot();
      _inFlight = next.$1;
      try {
        RatedManga? m;
        if (next.$3 != null) {
          m = await withTimeout(12, () => MyAnimeList.manga(next.$3!));
        } else {
          final items = await withTimeout(12, () => MyAnimeList.search(next.$2.first));
          m = MyAnimeList.best(items, next.$2);
        }
        failuresInARow = 0;
        _scores[next.$1] = m?.score ?? -1;
        if (m?.contentRating != null) _levels[next.$1] = m!.contentRating!;
        _dates[next.$1] = DateTime.now();
        _problems.remove(next.$1);
        _scheduleSave();
      } on HttpStatusError catch (e) {
        if (e.status == 429) {
          _pending.insert(0, next);
          await Future.delayed(const Duration(seconds: 4));
        } else {
          failuresInARow++;
          _problems[next.$1] = "Couldn't reach MyAnimeList: ${describe(e)}";
        }
      } catch (e) {
        failuresInARow++;
        _problems[next.$1] = "Couldn't reach MyAnimeList: ${describe(e)}";
        if (failuresInARow >= 3) await Future.delayed(const Duration(seconds: 10));
      }
      _inFlight = null;
      _poke(next.$1);
      notifyListeners();
    }
    _pumping = false;
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 5), () {
      KV.set('malRatings.v3', {
        for (final e in _scores.entries)
          if (_dates[e.key] != null)
            e.key: {'s': e.value, 'd': _dates[e.key]!.millisecondsSinceEpoch, 'r': _levels[e.key]?.name},
      });
    });
  }
}

class _KeyNotifier extends ChangeNotifier {
  void poke() => notifyListeners();
}

/// What a lookup learned about one title: its tags, original language and content level.
class TitleFacts {
  TitleFacts({this.tags = const [], this.language, this.level, required this.found, required this.date, this.fromMangaDex = false});
  final List<String> tags;
  final OriginalLanguage? language;
  final ContentRating? level;
  final bool found;
  final DateTime date;
  final bool fromMangaDex;

  Map<String, dynamic> toJson() => {
    't': tags,
    'l': language?.name,
    'r': level?.name,
    'f': found,
    'd': date.millisecondsSinceEpoch,
    'm': fromMangaDex,
  };
  static TitleFacts fromJson(Map j) => TitleFacts(
    tags: [for (final t in (j['t'] as List? ?? [])) '$t'],
    language: OriginalLanguage.parse(j['l'] as String?),
    level: ContentRating.parse(j['r'] as String?),
    found: j['f'] == true,
    date: DateTime.fromMillisecondsSinceEpoch(j['d'] as int),
    fromMangaDex: j['m'] == true,
  );
}

/// Lookups for titles that came only from sites without tags: MangaDex first (its content
/// rating is authoritative), then MyAnimeList. One at a time, cached for two weeks.
class FactsStore extends ChangeNotifier {
  FactsStore._() {
    final raw = KV.get<Map>('titleFacts.v1');
    if (raw != null) {
      for (final e in raw.entries) {
        final f = TitleFacts.fromJson(e.value as Map);
        if (_isFresh(f)) _facts[e.key as String] = f;
      }
    }
  }
  static final instance = FactsStore._();

  final Map<String, TitleFacts> _facts = {};
  final List<(String, List<String>)> _pending = [];
  String? _inFlight;
  bool _pumping = false;
  Timer? _saveTimer;

  bool _isFresh(TitleFacts f) => DateTime.now().difference(f.date) < Duration(days: f.found ? 14 : 1);

  TitleFacts? facts(List<String> titles) {
    for (final t in titles) {
      final f = _facts[TitleMatcher.normalize(t)];
      if (f != null && _isFresh(f)) return f;
    }
    return null;
  }

  bool isPending(List<String> titles) {
    if (titles.isEmpty) return false;
    final k = TitleMatcher.normalize(titles.first);
    return _inFlight == k || _pending.any((p) => p.$1 == k);
  }

  void want(List<String> titles) {
    if (titles.isEmpty || facts(titles) != null) return;
    final k = TitleMatcher.normalize(titles.first);
    if (k.isEmpty || _inFlight == k || _pending.any((p) => p.$1 == k)) return;
    _pending.add((k, titles));
    _pump();
  }

  void clearQueue() => _pending.clear();

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    while (_pending.isNotEmpty) {
      final next = _pending.removeAt(0);
      if (facts(next.$2) != null) continue;
      _inFlight = next.$1;
      var result = await _fromMangaDex(next.$2);
      if (result == null) {
        await JikanPacer.slot();
        result = await _fromMal(next.$2);
      }
      _inFlight = null;
      if (result != null) {
        _facts[next.$1] = result.$1 ?? TitleFacts(found: false, date: DateTime.now());
        _scheduleSave();
      }
      notifyListeners();
      await Future.delayed(const Duration(milliseconds: 250));
    }
    _pumping = false;
  }

  /// null = network trouble; (null,) = nothing matched.
  static Future<(TitleFacts?,)?> _fromMangaDex(List<String> titles) async {
    try {
      final q = <(String, String)>[
        ('title', titles.first),
        ('limit', '10'),
        ('order[relevance]', 'desc'),
        for (final r in const ['safe', 'suggestive', 'erotica', 'pornographic']) ('contentRating[]', r),
      ];
      final list = await withTimeout(
        12,
        () => Http.json(Http.url('https://api.mangadex.org/manga', q), headers: {'User-Agent': 'MioManga/0.3'}, background: true),
      ) as Map;
      for (final m in (list['data'] as List)) {
        final a = m['attributes'] as Map;
        final names = <String>[
          if (a['title'] is Map) ...(a['title'] as Map).values.whereType<String>(),
          for (final t in (a['altTitles'] as List? ?? [])) if (t is Map) ...t.values.whereType<String>(),
        ];
        if (!TitleMatcher.matches(names, titles)) continue;
        final tags = [
          for (final t in (a['tags'] as List? ?? []))
            if (t['attributes']?['name']?['en'] is String) TagMerger.key(t['attributes']['name']['en'] as String),
        ];
        return (
          TitleFacts(
            tags: tags,
            language: OriginalLanguage.fromCode(a['originalLanguage'] as String?),
            level: ContentRating.parse(a['contentRating'] as String?),
            found: true,
            date: DateTime.now(),
            fromMangaDex: true,
          ),
        );
      }
      return (null,);
    } catch (_) {
      return null;
    }
  }

  static Future<(TitleFacts?,)?> _fromMal(List<String> titles) async {
    try {
      final items = await withTimeout(12, () => MyAnimeList.search(titles.first));
      final m = MyAnimeList.best(items, titles);
      if (m == null) return (null,);
      final tags = {for (final g in m.genreNames) TagMerger.key(g)};
      final lang = OriginalLanguage.fromMalType(m.type);
      // MyAnimeList has no Long Strip tag; Korean and Chinese comics nearly always are.
      if (lang == OriginalLanguage.korean || lang == OriginalLanguage.chinese) tags.add('longstrip');
      return (TitleFacts(tags: tags.toList(), language: lang, level: m.contentRating, found: true, date: DateTime.now()),);
    } catch (_) {
      return null;
    }
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 5), () {
      KV.set('titleFacts.v1', {for (final e in _facts.entries) e.key: e.value.toJson()});
    });
  }
}

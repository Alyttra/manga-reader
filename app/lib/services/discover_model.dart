import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/http.dart';
import '../core/kv.dart';
import '../models/models.dart';
import '../sources/mangadex.dart';
import '../sources/source.dart';
import 'chapter_service.dart';
import 'library_store.dart';
import 'mal.dart';
import 'tags.dart';

enum TagState { none, include, exclude }

/// A named set of Discover filters.
class Preset {
  Preset({
    required this.id,
    required this.name,
    required this.include,
    required this.exclude,
    required this.ratings,
    required this.languages,
    required this.sort,
  });
  final String id;
  String name;
  final List<String> include, exclude, ratings, languages;
  final String sort;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'include': include,
    'exclude': exclude,
    'ratings': ratings,
    'languages': languages,
    'sort': sort,
  };
  static Preset fromJson(Map j) {
    List<String> l(String k) => [for (final v in (j[k] as List? ?? [])) '$v'];
    return Preset(
      id: '${j['id']}',
      name: '${j['name']}',
      include: l('include'),
      exclude: l('exclude'),
      ratings: l('ratings'),
      languages: l('languages'),
      sort: '${j['sort']}',
    );
  }
}

/// A result that passes the filters, with its content level and what couldn't be confirmed.
class Shown {
  Shown(this.result, this.level, this.doubts);
  final SearchResult result;
  final ContentRating? level;
  final List<String> doubts;
}

enum _Verdict { show, hide, checking }

/// State behind Discover: the merged tag list, the chosen filters and the results.
class DiscoverModel extends ChangeNotifier {
  DiscoverModel._() {
    _loadFilters();
    _loadPresets();
    FactsStore.instance.addListener(_factsChanged);
    MalRatings.instance.addListener(_scoresChanged);
    LibraryStore.instance.addListener(_libraryChanged);
  }
  static final instance = DiscoverModel._();

  // Tags
  Map<SourceID, List<SourceTag>> catalogs = {};
  Map<SourceID, String> tagFailures = {};
  List<SourceTag> malGenres = [];
  List<MergedTag> tags = [];
  bool loadingTags = false;

  // Filters (saved between launches)
  Set<String> include = {};
  Set<String> exclude = {};
  BrowseSort sort = BrowseSort.popular;
  Set<ContentRating> ratings = {ContentRating.safe, ContentRating.suggestive};
  Set<OriginalLanguage> languages = OriginalLanguage.values.toSet();

  /// Hide titles with fewer chapters than this (0 = no limit). Counted on MangaDex, in the reading language.
  int minChapters = 0;

  /// The title being searched for. Empty means plain browsing. Never saved.
  String query = '';

  // Results
  Map<SourceID, String> failures = {};
  Map<SourceID, String> skipped = {};
  bool loading = false;
  bool hasMore = false;
  bool loadedOnce = false;
  Set<SourceID> waitingOn = {};

  List<SourceID> _sources = [];
  Map<SourceID, (List<SourceTag>, List<SourceTag>)> _plans = {};
  Map<SourceID, int> _pages = {};
  Map<SourceID, Set<String>> _seen = {};
  Set<SourceID> _exhausted = {};
  Set<ContentRating> _allowed = {ContentRating.safe, ContentRating.suggestive};
  int _generation = 0;
  int _tagGeneration = 0;
  Future<void>? _tagTask;

  final List<SearchResult> _found = [];

  /// Results from the previous search that still pass the current filters. They stay on screen
  /// while the new search loads, so changing tags never wipes the grid.
  List<SearchResult> _carry = [];

  /// What the current results were loaded for (see [_signature]); an unchanged one needs no new search.
  String? _sig;
  String? _carrySig;

  /// A source that failed is left alone until then, so scrolling can't hammer a struggling site.
  final Map<SourceID, DateTime> _cooldown = {};
  final Map<String, Set<String>> _listedTags = {};
  final Map<String, Set<String>> _serverTags = {};

  /// MangaDex ids checked for readable chapters in the reading language (live, never saved).
  final Set<String> _mdReadable = {};
  final Set<String> _mdChecked = {};

  /// MangaDex chapter counts (live); ids missing from the map after checking have unknown counts.
  final Map<String, int> _mdCounts = {};
  final Set<String> _mdCountChecked = {};

  Set<ContentRating> get effectiveRatings {
    final r = ratings.intersection(_allowed);
    return r.isEmpty ? _allowed : r;
  }

  bool get hasChaptersOnly => LibraryStore.instance.settings.hasChaptersOnly;

  // Many things report progress at once while results load. Redraw at most every 150 ms,
  // and work out the visible list once per redraw, so scrolling is never starved.
  Timer? _notifyGate;
  bool _notifyQueued = false;
  List<Shown>? _visibleCache;
  int? _checkingCache;

  @override
  void notifyListeners() {
    _visibleCache = null;
    _checkingCache = null;
    if (_notifyGate != null) {
      _notifyQueued = true;
      return;
    }
    super.notifyListeners();
    _notifyGate = Timer(const Duration(milliseconds: 150), () {
      _notifyGate = null;
      if (_notifyQueued) {
        _notifyQueued = false;
        notifyListeners();
      }
    });
  }

  Object? _hiddenSig;

  /// The saved Dropped / Completed titles hidden from results changed (a status was set, or a setting flipped).
  void _libraryChanged() {
    _visibleCache = null;
    _checkingCache = null;
    final st = LibraryStore.instance;
    var dropped = 0, completed = 0, reading = 0;
    for (final s in st.series.values) {
      if (s.readStatus == ReadStatus.dropped) dropped++;
      if (s.readStatus == ReadStatus.completed) completed++;
      if (s.readStatus == ReadStatus.reading) reading++;
    }
    final sig = Object.hash(st.settings.hideDropped, st.settings.hideCompleted, st.settings.hideReading, dropped, completed, reading);
    if (sig != _hiddenSig) {
      _hiddenSig = sig;
      if (_found.isNotEmpty) notifyListeners();
    }
  }

  void _factsChanged() {
    if (_found.isNotEmpty) notifyListeners();
  }

  bool get searching => query.trim().isNotEmpty;

  void _scoresChanged() {
    if (sort == BrowseSort.rating && _found.isNotEmpty) notifyListeners();
  }

  /// Asks MyAnimeList for the score of every result, so the rating sort can order them.
  void _wantScores() {
    if (sort != BrowseSort.rating) return;
    for (final r in _found) {
      MalRatings.instance.want(r.title, altTitles: r.allTitles.skip(1).toList(), malId: r.malId);
    }
  }

  void toggleRating(ContentRating r) {
    ratings.contains(r) ? ratings.remove(r) : ratings.add(r);
    _saveFilters();
  }

  void toggleLanguage(OriginalLanguage l) {
    languages.contains(l) ? languages.remove(l) : languages.add(l);
    if (languages.isEmpty) languages = OriginalLanguage.values.toSet();
    _saveFilters();
  }

  void setSort(BrowseSort s) {
    sort = s;
    _saveFilters();
  }

  TagState state(String key) =>
      include.contains(key) ? TagState.include : (exclude.contains(key) ? TagState.exclude : TagState.none);

  /// MangaDex-style tap: off → include → exclude → off.
  void cycle(String key) {
    switch (state(key)) {
      case TagState.none:
        include.add(key);
      case TagState.include:
        include.remove(key);
        exclude.add(key);
      case TagState.exclude:
        exclude.remove(key);
    }
    _saveFilters();
  }

  void clearTags() {
    include = {};
    exclude = {};
    _saveFilters();
  }

  String nameOf(String key) =>
      tags.where((t) => t.key == key).firstOrNull?.name ?? malGenres.where((t) => t.key == key).firstOrNull?.name ?? key;

  // ---- Tag catalogs ----

  /// Starts loading each enabled site's tags (cached three days); each list merges in as it arrives.
  Future<void> startTags(List<SourceID> sources, {bool force = false}) {
    _sources = sources;
    final g = ++_tagGeneration;
    final ids = sources.where((id) => SourceRegistry.source(id) is TagBrowsable).toList();
    catalogs.removeWhere((k, _) => !ids.contains(k));
    tagFailures = {};
    tags = TagMerger.merge(catalogs, sources);
    loadingTags = true;
    notifyListeners();
    final jobs = [
      for (final id in ids)
        _fetchTags(id, force).then((r) {
          if (g != _tagGeneration) return;
          if (r.$1 != null) {
            catalogs[id] = r.$1!;
            tagFailures.remove(id);
          } else {
            tagFailures[id] = r.$2 ?? 'Failed';
          }
          tags = TagMerger.merge(catalogs, _sources);
          notifyListeners();
        }),
      fetchMalGenres(force).then((t) {
        if (t != null && g == _tagGeneration) malGenres = t;
      }),
    ];
    return _tagTask = Future.wait(jobs).then((_) {
      if (g == _tagGeneration) {
        loadingTags = false;
        notifyListeners();
      }
    });
  }

  static List<SourceTag>? _cachedTags(String id, {Duration maxAge = const Duration(days: 3)}) {
    final e = KV.get<Map>('tags.$id');
    if (e == null) return null;
    final date = DateTime.fromMillisecondsSinceEpoch(e['d'] as int);
    if (DateTime.now().difference(date) > maxAge) return null;
    final list = [for (final t in (e['t'] as List)) SourceTag.fromJson(t as Map)];
    return list.isEmpty ? null : list;
  }

  static void _cacheTags(String id, List<SourceTag> t) => KV.set('tags.$id', {
    'd': DateTime.now().millisecondsSinceEpoch,
    't': [for (final x in t) x.toJson()],
  });

  static Future<(List<SourceTag>?, String?)> _fetchTags(SourceID id, bool force) async {
    final src = SourceRegistry.source(id);
    if (src is! TagBrowsable) return (<SourceTag>[], null);
    if (!force) {
      final c = _cachedTags(id);
      if (c != null) return (c, null);
    }
    try {
      final t = await withTimeout(12, () => (src as TagBrowsable).fetchTags());
      if (t.isEmpty) throw SourceError.parse('genre list');
      _cacheTags(id, t);
      return (t, null);
    } catch (e) {
      final stale = _cachedTags(id, maxAge: const Duration(days: 36500));
      if (stale != null) return (stale, null);
      return (null, describe(e));
    }
  }

  static Future<List<SourceTag>?> fetchMalGenres([bool force = false]) async {
    if (!force) {
      final c = _cachedTags('mal');
      if (c != null) return c;
    }
    try {
      final g = await withTimeout(12, MyAnimeList.genres);
      _cacheTags('mal', g);
      return g;
    } catch (_) {
      return _cachedTags('mal', maxAge: const Duration(days: 36500));
    }
  }

  // ---- Filtering ----

  bool get _needTags => include.isNotEmpty || exclude.isNotEmpty;
  bool get _needLevel => effectiveRatings.length < ContentRating.values.length;
  bool get _needLanguage => languages.length < OriginalLanguage.values.length;

  List<Shown> get visible => _visibleCache ??= _computeVisible();

  List<Shown> _computeVisible() {
    final out = <Shown>[];
    final settings = LibraryStore.instance.settings;
    final hideSaved = settings.hideDropped || settings.hideCompleted || settings.hideReading;
    var checking = 0;
    final byTitle = hideSaved ? _savedByTitle() : const <String, ReadStatus>{};
    final all = <SearchResult>[..._found];
    if (_carry.isNotEmpty) {
      // Earlier results go first so the grid doesn't shuffle; a title found again is shown once.
      final foundIds = {for (final r in _found) for (final l in r.links) l.id};
      all.insertAll(0, [
        for (final r in _carry)
          if (!r.links.any((l) => foundIds.contains(l.id))) r,
      ]);
    }
    for (final r in all) {
      final a = _assess(r);
      if (a.$1 == _Verdict.checking) checking++;
      if (a.$1 != _Verdict.show) continue;
      if (hideSaved) {
        // Matched by link, then by title: a title saved from one site must be hidden the moment
        // another site lists it, not only once the saved site's copy arrives and joins it.
        var st = LibraryStore.instance.statusOf(r.links);
        if (st == null) {
          for (final k in TitleMatcher.keys(r.allTitles)) {
            st = byTitle[k];
            if (st != null) break;
          }
        }
        if ((st == ReadStatus.dropped && settings.hideDropped) || (st == ReadStatus.completed && settings.hideCompleted) ||
            (st == ReadStatus.reading && settings.hideReading)) {
          continue;
        }
      }
      out.add(Shown(r, a.$2, a.$3));
    }
    _checkingCache = checking;
    if (sort == BrowseSort.rating) {
      // Highest MyAnimeList score first; titles without a score yet go last, in the order found.
      double score(Shown s) {
        for (final t in s.result.allTitles) {
          final v = MalRatings.instance.score(t);
          if (v != null) return v;
        }
        return -1;
      }

      final scores = {for (final s in out) s: score(s)};
      final order = {for (var i = 0; i < out.length; i++) out[i]: i};
      out.sort((a, b) {
        final c = scores[b]!.compareTo(scores[a]!);
        return c != 0 ? c : order[a]!.compareTo(order[b]!);
      });
    }
    return out;
  }

  /// Normalised titles of saved series that have a reading status, for hiding them by name.
  Map<String, ReadStatus> _savedByTitle() {
    final out = <String, ReadStatus>{};
    for (final s in LibraryStore.instance.series.values) {
      final st = s.readStatus;
      if (st == null) continue;
      for (final k in TitleMatcher.keys([s.title, ...s.altTitles, for (final l in s.links) ...l.allTitles])) {
        out.putIfAbsent(k, () => st);
      }
    }
    return out;
  }

  int get checkingCount {
    _visibleCache ??= _computeVisible();
    return _checkingCache ?? 0;
  }

  (_Verdict, ContentRating?, List<String>) _assess(SearchResult r) {
    final tagSet = <String>{}, guaranteed = <String>{};
    var haveTags = false;
    OriginalLanguage? lang;
    ContentRating? mdLevel, siteLevel;
    for (final l in r.links) {
      final t = _listedTags[l.id];
      if (t != null) {
        tagSet.addAll(t);
        haveTags = true;
      }
      guaranteed.addAll(_serverTags[l.id] ?? const {});
      lang ??= OriginalLanguage.fromCode(l.originalLanguage);
      final c = ContentRating.parse(l.contentRating);
      if (c != null) {
        if (l.source == 'mangadex') {
          mdLevel = c;
        } else {
          siteLevel = siteLevel == null ? c : ContentRating.max(siteLevel, c);
        }
      }
    }
    final mdLinks = r.links.where((l) => l.source == 'mangadex').toList();
    final hasMangaDex = mdLinks.isNotEmpty;

    // "Has chapters": a title only MangaDex carries must have readable chapters there.
    if (hasChaptersOnly && mdLinks.length == r.links.length) {
      // Only a title MangaDex is known to have no readable chapters for is hidden; one not
      // checked yet (or that couldn't be checked) is shown.
      final id = mdLinks.first.ref;
      if (_mdChecked.contains(id) && !_mdReadable.contains(id)) return (_Verdict.hide, null, const []);
    }

    // "Minimum chapters": counted on the MangaDex copy. Titles with no MangaDex copy can't be counted.
    var countUnknown = false;
    if (minChapters > 0) {
      if (hasMangaDex) {
        final id = mdLinks.first.ref;
        if (!_mdCountChecked.contains(id)) return (_Verdict.checking, null, const []);
        final n = _mdCounts[id];
        if (n == null) {
          countUnknown = true;
        } else if (n < minChapters) {
          return (_Verdict.hide, null, const []);
        }
      } else {
        countUnknown = true;
      }
    }

    final titles = r.allTitles;
    final facts = FactsStore.instance.facts(titles);
    final pending = facts == null && FactsStore.instance.isPending(titles);
    if (facts != null && facts.found) {
      tagSet.addAll(facts.tags);
      haveTags = true;
      lang ??= facts.language;
      final c = facts.level;
      if (c != null) {
        if (facts.fromMangaDex) {
          mdLevel ??= c;
        } else {
          siteLevel = siteLevel == null ? c : ContentRating.max(siteLevel, c);
        }
      }
    }
    if (lang == null && haveTags) lang = OriginalLanguage.fromTagKeys(tagSet);
    // Many sources never tag Long Strip but do tag manhwa, manhua or webtoon: count those as Long Strip.
    if (TagMerger.impliesLongStrip(tagSet)) {
      tagSet.add('longstrip');
      haveTags = true;
    }

    // MangaDex's rating always wins. Genres only decide when MangaDex has no entry.
    final ContentRating level;
    var guessed = false;
    if (mdLevel != null) {
      level = mdLevel;
    } else {
      level = ContentRating.max(siteLevel ?? ContentRating.safe, ContentRating.fromTagKeys(tagSet));
      guessed = true;
    }

    final doubts = <String>[];
    if (_needTags) {
      if (haveTags) {
        if (tagSet.any(exclude.contains)) return (_Verdict.hide, level, const []);
        final all = tagSet.union(guaranteed);
        if (!include.every(all.contains)) return (_Verdict.hide, level, const []);
      } else {
        doubts.add(
          "Tags unknown: its sites don't list genres, and it wasn't found on MangaDex or MyAnimeList, so your tag filters couldn't be checked.",
        );
      }
    }
    if (countUnknown) doubts.add("Chapter count unknown: only MangaDex's chapters can be counted, so the minimum-chapters filter couldn't be checked.");
    if (_needLevel && !effectiveRatings.contains(level)) return (_Verdict.hide, level, const []);
    if (_needLanguage) {
      if (lang != null) {
        if (!languages.contains(lang)) return (_Verdict.hide, level, const []);
      } else {
        doubts.add("Original language unknown, so the language filter couldn't be checked.");
      }
    }
    if (guessed && !hasMangaDex && (facts == null || !facts.fromMangaDex)) {
      if (pending && _needLevel) return (_Verdict.checking, level, const []);
      doubts.add(
        haveTags || siteLevel != null
            ? 'Content level ${level.label} is a guess from site genres: not found on MangaDex.'
            : 'Content level unknown: not found on MangaDex and its sites list no genres.',
      );
    }
    if (doubts.isNotEmpty && pending && (_needTags || _needLanguage)) return (_Verdict.checking, level, const []);
    return (_Verdict.show, level, doubts);
  }

  // ---- Browsing ----

  @visibleForTesting
  void debugSeed(List<SearchResult> results) {
    _found
      ..clear()
      ..addAll(results);
    _visibleCache = null;
    _checkingCache = null;
  }

  @visibleForTesting
  void debugMarkChecked({required Set<String> checked, required Set<String> readable}) {
    _mdChecked.addAll(checked);
    _mdReadable.addAll(readable);
    _visibleCache = null;
  }

  @visibleForTesting
  void debugReloadCounts() => _countCache = null;

  @visibleForTesting
  int? debugSavedCount(String id) => _savedCount(id);

  @visibleForTesting
  int get debugGeneration => _generation;

  /// Everything that decides what the sites are asked for. Closing the tag sheet with this
  /// unchanged keeps the results already loaded. Filters applied on this side (chapter
  /// counts, saved-title hiding, "has chapters") are left out: they re-filter what is loaded.
  @visibleForTesting
  String signatureFor(List<SourceID> sources, Set<ContentRating> allowed) {
    final r = ratings.intersection(allowed);
    final rs = [for (final x in (r.isEmpty ? allowed : r)) x.name]..sort();
    final ls = [for (final x in languages) x.name]..sort();
    return [
      sources.join(','),
      (include.toList()..sort()).join(','),
      (exclude.toList()..sort()).join(','),
      rs.join(','),
      languages.length < OriginalLanguage.values.length ? ls.join(',') : '-',
      sort == BrowseSort.rating ? BrowseSort.popular.name : sort.name,
      query.trim(),
    ].join('|');
  }

  /// Same sites, sort and name search: results from before can be kept while the new search loads.
  String _carryKey(List<SourceID> sources) =>
      '${sources.join(',')}|${sort == BrowseSort.rating ? BrowseSort.popular.name : sort.name}|${query.trim()}';

  Future<void> reload(List<SourceID> sources, Set<ContentRating> allowed, {bool force = false}) async {
    final sig = signatureFor(sources, allowed);
    if (!force && loadedOnce && sig == _sig) {
      // Nothing the sites care about changed: keep what is loaded, just re-check it.
      _sources = sources;
      _allowed = allowed;
      if (hasChaptersOnly) {
        _checkReadable([for (final r in _found) for (final l in r.links) if (l.source == 'mangadex') l.ref], _generation);
      }
      _checkCounts([for (final r in _found) for (final l in r.links) if (l.source == 'mangadex') l.ref], _generation);
      _lookUpUnknowns();
      notifyListeners();
      return;
    }
    final carryKey = _carryKey(sources);
    _carry = !force && loadedOnce && carryKey == _carrySig ? [..._found, ..._carry] : [];
    _carrySig = carryKey;
    _sig = sig;
    final gen = ++_generation;
    _sources = sources;
    _allowed = allowed;
    _found.clear();
    if (_carry.isEmpty) {
      // Nothing carried over: forget what was learned about the old results.
      _listedTags.clear();
      _serverTags.clear();
      _mdChecked.clear();
      _mdReadable.clear();
      _mdCounts.clear();
      _mdCountChecked.clear();
    }
    _cooldown.clear();
    waitingOn = {};
    FactsStore.instance.clearQueue();
    failures = {};
    skipped = {};
    _plans = {};
    _pages = {};
    _seen = {};
    _exhausted = {};
    hasMore = false;
    loading = false;
    loadedOnce = true;
    notifyListeners();

    if (searching) {
      await _runSearch(gen, sources);
      return;
    }

    if (_needTags && _tagTask != null) {
      loading = true;
      notifyListeners();
      await _tagTask;
      if (gen != _generation) return;
      loading = false;
    }

    for (final id in sources) {
      final src = SourceRegistry.source(id);
      if (src is! TagBrowsable) continue;
      final catalog = catalogs[id] ?? (_needTags ? null : <SourceTag>[]);
      if (catalog == null) {
        skipped[id] = "Its tag list didn't load.";
        continue;
      }
      final caps = (src as TagBrowsable).tagCapabilities;
      final byKey = <String, SourceTag>{};
      for (final t in catalog) {
        byKey.putIfAbsent(t.key, () => t);
      }
      String? skip;
      var inc = <SourceTag>[];
      for (final k in (include.toList()..sort())) {
        final t = byKey[k];
        if (t == null) {
          skip = 'No ${nameOf(k)} tag on this site.';
          break;
        }
        inc.add(t);
      }
      if (skip != null) {
        skipped[id] = skip;
        continue;
      }
      if (caps.include == IncludeMode.single && inc.length > 1) inc = [inc.first];
      final exc = caps.exclude ? [for (final k in (exclude.toList()..sort())) ?byKey[k]] : <SourceTag>[];
      _plans[id] = (inc, exc);
    }
    hasMore = _plans.isNotEmpty;
    await loadMore();
    // The rating sort orders what has been loaded, so load a few pages up front.
    for (var i = 0; i < 2 && sort == BrowseSort.rating && hasMore && gen == _generation; i++) {
      await loadMore();
    }
  }

  /// Name search on every enabled site; the tag, level and language filters then apply to what comes back.
  Future<void> _runSearch(int gen, List<SourceID> sources) async {
    final q = query.trim();
    loading = true;
    waitingOn = {...sources};
    notifyListeners();
    await Future.wait(
      sources.map((id) async {
        final r = await ChapterService.searchOne(id, q);
        if (gen != _generation) return;
        waitingOn.remove(id);
        if (r.$1) {
          for (final m in r.$2) {
            ChapterService.add(m, _found);
          }
          if (id == 'mangadex' && hasChaptersOnly) _checkReadable([for (final m in r.$2) m.ref], gen);
          if (id == 'mangadex') _checkCounts([for (final m in r.$2) m.ref], gen);
          _lookUpUnknowns();
        } else {
          failures[id] = r.$3 ?? 'Failed';
        }
        notifyListeners();
      }),
    );
    if (gen != _generation) return;
    loading = false;
    notifyListeners();
  }

  Future<void> loadMore() async {
    if (loading || !hasMore) return;
    loading = true;
    notifyListeners();
    final gen = _generation;
    await _loadSources(gen);
    if (gen == _generation) {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> _loadSources(int gen) async {
    final now = DateTime.now();
    final active = _sources
        .where((id) => _plans.containsKey(id) && !_exhausted.contains(id) && !(_cooldown[id]?.isAfter(now) ?? false))
        .toList();
    final ratingNames = [for (final r in (effectiveRatings.toList()..sort((a, b) => a.index - b.index))) r.name];
    final languageCodes = _needLanguage && !languages.contains(OriginalLanguage.other)
        ? [for (final l in languages) ...l.mangaDexCodes]
        : <String>[];
    waitingOn.addAll(active);
    notifyListeners();
    await Future.wait(
      active.map((id) async {
        final plan = _plans[id]!;
        final page = (_pages[id] ?? 0) + 1;
        final src = SourceRegistry.source(id)!;
        List<BrowseHit>? hits;
        String? error;
        // One quiet retry before giving up on a page: a slow or busy answer is usually gone a moment later.
        for (var attempt = 0; attempt < (src.isApi ? 2 : 1) && hits == null; attempt++) {
          try {
            hits = await SourceStats.instance.timed(
              id,
              () => withTimeout(
                // Rate-limited APIs may wait out a 429 before answering; the site shows as loading meanwhile.
                src.isApi ? 25 : 12,
                () => (src as TagBrowsable).browse(
                  include: plan.$1,
                  exclude: plan.$2,
                  sort: sort == BrowseSort.rating ? BrowseSort.popular : sort,
                  page: page,
                  ratings: ratingNames,
                  languages: languageCodes,
                ),
              ),
            );
          } catch (e) {
            error = describe(e);
            if (gen != _generation) return;
            if (attempt == 0) await Future.delayed(const Duration(seconds: 1));
          }
        }
        if (gen != _generation) return;
        waitingOn.remove(id);
        if (hits == null) {
          // Not exhausted: the same page is tried again on the next scroll or tap, after a pause.
          failures[id] = error ?? 'Failed';
          _cooldown[id] = DateTime.now().add(const Duration(seconds: 8));
          notifyListeners();
          return;
        }
        failures.remove(id);
        _pages[id] = page;
        final seenHere = _seen.putIfAbsent(id, () => {});
        final fresh = hits.where((h) => seenHere.add(h.manga.ref)).toList();
        if (fresh.isEmpty) {
          _exhausted.add(id);
          notifyListeners();
          return;
        }
        final required = {for (final t in plan.$1) t.key};
        for (final h in fresh) {
          if (h.tagNames != null) _listedTags[h.manga.id] = {for (final n in h.tagNames!) TagMerger.key(n)};
          _serverTags[h.manga.id] = required;
          ChapterService.add(h.manga, _found);
        }
        if (id == 'mangadex' && hasChaptersOnly) _checkReadable([for (final h in fresh) h.manga.ref], gen);
        if (id == 'mangadex') _checkCounts([for (final h in fresh) h.manga.ref], gen);
        _lookUpUnknowns();
        notifyListeners();
      }),
    );
    if (gen != _generation) return;
    hasMore = _sources.any((id) => _plans.containsKey(id) && !_exhausted.contains(id));
  }

  /// "Has chapters" never hides a MangaDex title on a guess. MangaDex's own search already
  /// lists only titles with chapters in the reading language, and its chapter list can't be
  /// asked about many titles at once (a request for several returns an error), so nothing is
  /// known to be unreadable and every title counts as checked.
  Future<void> _checkReadable(List<String> all, int gen) async {
    final ids = [for (final id in all) if (!_mdChecked.contains(id)) id];
    if (ids.isEmpty) return;
    _mdReadable.addAll(ids);
    _mdChecked.addAll(ids);
    notifyListeners();
  }

  // Chapter counts are kept on the device: a title only gains chapters, so a count that already
  // meets the minimum stays good. One below it is trusted for two days, then asked again.
  static const _countsKey = 'mdChapterCounts.v1';
  static const _countMaxAge = Duration(days: 2);
  Map<String, List<int>>? _countCache;

  Map<String, List<int>> get _counts => _countCache ??= _loadCounts();

  static Map<String, List<int>> _loadCounts() {
    final raw = KV.get<Map>(_countsKey);
    final out = <String, List<int>>{};
    if (raw == null) return out;
    raw.forEach((k, v) {
      if (v is List && v.length == 2 && v[0] is int && v[1] is int) out['$k'] = [v[0] as int, v[1] as int];
    });
    return out;
  }

  /// The saved count for [id] if it can be trusted for the current minimum.
  int? _savedCount(String id) {
    final e = _counts[id];
    if (e == null) return null;
    if (e[0] >= minChapters) return e[0];
    final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(e[1]));
    return age < _countMaxAge ? e[0] : null;
  }

  void _saveCounts() {
    final c = _counts;
    if (c.length > 6000) {
      final oldest = c.entries.toList()..sort((a, b) => a.value[1].compareTo(b.value[1]));
      for (final e in oldest.take(c.length - 5000)) {
        c.remove(e.key);
      }
    }
    KV.set(_countsKey, c);
  }

  /// Counts chapters for MangaDex titles, only while a minimum-chapters filter is on.
  Future<void> _checkCounts(List<String> ids, int gen) async {
    if (minChapters <= 0) return;
    final todo = <String>[];
    var fromSaved = false;
    for (final id in ids) {
      if (_mdCountChecked.contains(id)) continue;
      final saved = _savedCount(id);
      if (saved != null) {
        _mdCounts[id] = saved;
        _mdCountChecked.add(id);
        fromSaved = true;
      } else {
        todo.add(id);
      }
    }
    if (fromSaved) notifyListeners();
    if (todo.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    // Each title is settled as soon as it is counted, so the list fills in while the rest are asked.
    final counts = await MangaDexSource.chapterCounts(
      todo,
      minimum: minChapters,
      onCount: (id, n) {
        _counts[id] = [n, now];
        if (gen != _generation) return;
        _mdCounts[id] = n;
        _mdCountChecked.add(id);
        notifyListeners();
      },
    );
    for (final e in counts.entries) {
      _counts[e.key] = [e.value, now];
    }
    _saveCounts();
    if (gen != _generation) return;
    _mdCounts.addAll(counts);
    _mdCountChecked.addAll(todo);
    notifyListeners();
  }

  void setMinChapters(int n) {
    if (n == minChapters) return;
    minChapters = n;
    _saveFilters();
    // Count what is already on screen; new pages are counted as they load.
    _checkCounts([for (final r in _found) for (final l in r.links) if (l.source == 'mangadex') l.ref], _generation);
  }

  /// Looks up every title that has no MangaDex copy, for its rating, tags and language.
  void _lookUpUnknowns() {
    for (final r in _found) {
      // Name-search hits carry no tag lists, so every title is looked up; browse hits only those without MangaDex.
      if (searching || !r.links.any((l) => l.source == 'mangadex')) FactsStore.instance.want(r.allTitles);
    }
    _wantScores();
  }

  /// Finds a MyAnimeList title on the enabled sites; returns its merged links, if any site has it.
  /// Entries from recommendation lists carry only one title, so the full record (English, Japanese
  /// and synonym titles) is fetched first, then each name is searched like a manual search would.
  Future<List<SourceManga>?> findOnSources(RatedManga m) async {
    var titles = <String>[m.title, ?m.englishTitle, ...m.allTitles];
    if (m.allTitles.length <= 1) {
      try {
        final full = await withTimeout(15, () => MyAnimeList.manga(m.malId));
        titles = [...titles, full.title, ?full.englishTitle, ...full.allTitles];
      } catch (_) {}
    }
    final seen = <String>{};
    final names = <String>[];
    void addName(String t) {
      final n = t.trim();
      if (n.isNotEmpty && seen.add(TitleMatcher.normalize(n))) names.add(n);
    }

    for (final t in titles) {
      addName(t);
    }
    // "Series: Subtitle" is often listed by sites as just the subtitle.
    for (final t in titles.toList()) {
      final i = t.indexOf(':');
      if (i > 0 && t.length - i > 6) addName(t.substring(i + 1));
    }
    final wanted = TitleMatcher.keys(titles);
    SearchResult? loose;
    for (final q in names.take(6)) {
      final found = <SearchResult>[];
      final results = await Future.wait(_sources.map((id) => ChapterService.searchOne(id, q)));
      for (final r in results) {
        for (final x in r.$2) {
          ChapterService.add(x, found);
        }
      }
      final hit = found.where((r) => TitleMatcher.matches(r.allTitles, titles)).firstOrNull;
      if (hit != null) return hit.links;
      // Fallback: one name contains the other ("Umamusume: Cinderella Gray" vs "Cinderella Gray").
      loose ??= found.where((r) {
        final k = TitleMatcher.keys(r.allTitles);
        return k.any((a) => wanted.any((b) => (a.length >= 10 && b.contains(a)) || (b.length >= 10 && a.contains(b))));
      }).firstOrNull;
    }
    return loose?.links;
  }

  // ---- Presets ----

  List<Preset> presets = [];

  void savePreset(String name) {
    final n = name.trim();
    if (n.isEmpty) return;
    final p = Preset(
      id: '${DateTime.now().microsecondsSinceEpoch}',
      name: n,
      include: include.toList()..sort(),
      exclude: exclude.toList()..sort(),
      ratings: [for (final r in ratings) r.name]..sort(),
      languages: [for (final l in languages) l.name]..sort(),
      sort: sort.name,
    );
    final i = presets.indexWhere((x) => x.name.toLowerCase() == n.toLowerCase());
    if (i >= 0) {
      presets[i] = Preset(
        id: presets[i].id,
        name: n,
        include: p.include,
        exclude: p.exclude,
        ratings: p.ratings,
        languages: p.languages,
        sort: p.sort,
      );
    } else {
      presets.add(p);
    }
    _savePresets();
  }

  void apply(Preset p) {
    include = p.include.toSet();
    exclude = p.exclude.toSet();
    final r = {for (final x in p.ratings) ?ContentRating.parse(x)};
    if (r.isNotEmpty) ratings = r;
    final l = {for (final x in p.languages) ?OriginalLanguage.parse(x)};
    languages = l.isEmpty ? OriginalLanguage.values.toSet() : l;
    sort = BrowseSort.values.where((s) => s.name == p.sort).firstOrNull ?? sort;
    _saveFilters();
  }

  void renamePreset(Preset p, String name) {
    if (name.trim().isEmpty) return;
    p.name = name.trim();
    _savePresets();
  }

  void deletePreset(Preset p) {
    presets.remove(p);
    _savePresets();
  }

  void movePreset(int from, int to) {
    final p = presets.removeAt(from);
    presets.insert(to.clamp(0, presets.length), p);
    _savePresets();
  }

  bool isCurrent(Preset p) =>
      setEquals(p.include.toSet(), include) &&
      setEquals(p.exclude.toSet(), exclude) &&
      p.sort == sort.name &&
      setEquals(p.ratings.toSet(), {for (final r in ratings) r.name}) &&
      setEquals(
        (p.languages.isEmpty ? [for (final l in OriginalLanguage.values) l.name] : p.languages).toSet(),
        {for (final l in languages) l.name},
      );

  void _savePresets() {
    KV.set('discover.presets', jsonDecode(jsonEncode([for (final p in presets) p.toJson()])));
    notifyListeners();
  }

  /// Rereads presets and filters from storage (after a backup import).
  void reloadSaved() {
    _loadFilters();
    _loadPresets();
    notifyListeners();
  }

  void _loadPresets() {
    presets = [for (final p in (KV.get<List>('discover.presets') ?? [])) Preset.fromJson(p as Map)];
  }

  void _saveFilters() {
    KV.set('discover.filters', {
      'include': include.toList(),
      'exclude': exclude.toList(),
      'sort': sort.name,
      'ratings': [for (final r in ratings) r.name],
      'languages': [for (final l in languages) l.name],
      'minChapters': minChapters,
    });
    notifyListeners();
  }

  void _loadFilters() {
    final f = KV.get<Map>('discover.filters');
    if (f == null) return;
    include = {for (final v in (f['include'] as List? ?? [])) '$v'};
    exclude = {for (final v in (f['exclude'] as List? ?? [])) '$v'};
    sort = BrowseSort.values.where((s) => s.name == f['sort']).firstOrNull ?? sort;
    final r = {for (final v in (f['ratings'] as List? ?? [])) ?ContentRating.parse('$v')};
    if (r.isNotEmpty) ratings = r;
    final l = {for (final v in (f['languages'] as List? ?? [])) ?OriginalLanguage.parse('$v')};
    if (l.isNotEmpty) languages = l;
    minChapters = (f['minChapters'] as num?)?.toInt() ?? 0;
  }
}

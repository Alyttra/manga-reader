import '../core/http.dart';
import '../models/models.dart';
import '../services/tags.dart';
import 'source.dart';

/// MangaDex through its public JSON API (api.mangadex.org).
class MangaDexSource extends MangaSource implements TagBrowsable, AuthorSearchable {
  @override
  final SourceID id = 'mangadex';
  @override
  final String name = 'MangaDex';
  @override
  final String defaultBaseUrl = 'https://mangadex.org';
  @override
  bool get isApi => true;

  static const api = 'https://api.mangadex.org';

  /// MangaDex asks API clients to identify themselves rather than pose as a browser.
  static const headers = {'User-Agent': 'MioManga/0.3'};
  static const allRatings = ['safe', 'suggestive', 'erotica', 'pornographic'];

  @override
  Map<String, String> get imageHeaders => headers;

  static Future<Map<String, dynamic>> getJson(Uri url, {bool background = false}) async =>
      (await Http.json(url, headers: headers, background: background)) as Map<String, dynamic>;

  /// Every cover MangaDex has for a title (one per volume or edition): (volume, image URL).
  static Future<List<(String?, String)>> covers(String ref) async {
    final json = await getJson(Http.url('$api/cover', [('manga[]', ref), ('limit', '100'), ('order[volume]', 'asc')]));
    return [
      for (final c in (json['data'] as List? ?? []))
        if (c is Map && c['attributes'] is Map && c['attributes']['fileName'] is String)
          (
            c['attributes']['volume'] as String?,
            'https://uploads.mangadex.org/covers/$ref/${c['attributes']['fileName']}.512.jpg',
          ),
    ];
  }

  @override
  Future<List<SourceManga>> search(String query) async {
    final q = <(String, String)>[
      ('title', query),
      ('limit', '24'),
      ('includes[]', 'cover_art'),
      ('includes[]', 'author'),
      ('order[relevance]', 'desc'),
      for (final r in SourceConfig.contentRatings) ('contentRating[]', r),
    ];
    final json = await getJson(Http.url('$api/manga', q));
    return [for (final m in (json['data'] as List)) toManga(m as Map)];
  }

  @override
  Future<List<SourceChapter>> chapters(SourceManga manga) async {
    final all = <SourceChapter>[];
    var offset = 0;
    while (true) {
      final q = <(String, String)>[
        ('translatedLanguage[]', SourceConfig.language),
        ('order[chapter]', 'asc'),
        ('limit', '500'),
        ('offset', '$offset'),
        ('includes[]', 'scanlation_group'),
        for (final r in allRatings) ('contentRating[]', r),
      ];
      final page = await getJson(Http.url('$api/manga/${manga.ref}/feed', q));
      final data = page['data'] as List;
      for (final c in data) {
        final a = c['attributes'] as Map;
        if (a['externalUrl'] != null || ((a['pages'] as num?) ?? 0) == 0) continue;
        String? group;
        for (final r in (c['relationships'] as List? ?? [])) {
          if (r['type'] == 'scanlation_group') group = r['attributes']?['name'] as String?;
        }
        final title = a['title'] as String?;
        all.add(
          SourceChapter(
            source: id,
            ref: c['id'] as String,
            number: double.tryParse((a['chapter'] as String?) ?? ''),
            volume: a['volume'] as String?,
            title: (title == null || title.isEmpty) ? null : title,
            group: group,
            date: DateTime.tryParse((a['publishAt'] as String?) ?? ''),
          ),
        );
      }
      offset += data.length;
      if (data.isEmpty || offset >= ((page['total'] as num?) ?? 0) || offset >= 10000) break;
    }
    return all;
  }

  @override
  Future<List<PageRef>> pages(SourceChapter chapter) async {
    final home = await getJson(Uri.parse('$api/at-home/server/${chapter.ref}'));
    final saver = SourceConfig.dataSaver;
    final ch = home['chapter'] as Map;
    final files = (saver ? ch['dataSaver'] : ch['data']) as List;
    final folder = saver ? 'data-saver' : 'data';
    return [for (final f in files) PageRef('${home['baseUrl']}/$folder/${ch['hash']}/$f', headers)];
  }

  static String? _en(dynamic localized) {
    if (localized is Map) return localized['en'] as String?;
    return null;
  }

  static List<String> _values(dynamic localized) =>
      localized is Map ? [for (final v in localized.values) if (v is String) v] : const [];

  SourceManga toManga(Map m) {
    final a = m['attributes'] as Map;
    final alts = <String>[for (final t in (a['altTitles'] as List? ?? [])) ..._values(t)];
    String? title = _en(a['title']);
    if (title == null) {
      for (final t in (a['altTitles'] as List? ?? [])) {
        title = _en(t);
        if (title != null) break;
      }
    }
    title ??= (a['title'] is Map ? (a['title']['ja-ro'] as String?) : null) ??
        (_values(a['title']).firstOrNull) ??
        'Untitled';
    String? cover;
    final authors = <String>[];
    for (final r in (m['relationships'] as List? ?? [])) {
      final ra = r['attributes'];
      if (r['type'] == 'cover_art' && ra != null) {
        cover = 'https://uploads.mangadex.org/covers/${m['id']}/${ra['fileName']}.512.jpg';
      } else if (r['type'] == 'author' && ra != null && ra['name'] is String && !authors.contains(ra['name'])) {
        authors.add(ra['name'] as String);
      }
    }
    final all = {...alts, ..._values(a['title'])}..remove(title);
    final desc = a['description'];
    final links = a['links'];
    final status = a['status'] as String?;
    return SourceManga(
      source: id,
      ref: m['id'] as String,
      title: title,
      altTitles: all.toList(),
      coverUrl: cover,
      summary: _en(desc) ?? _values(desc).firstOrNull,
      authors: authors,
      status: status == null || status.isEmpty ? null : status[0].toUpperCase() + status.substring(1),
      originalLanguage: a['originalLanguage'] as String?,
      contentRating: a['contentRating'] as String?,
      malId: links is Map ? int.tryParse('${links['mal'] ?? ''}') : null,
    );
  }

  static List<String> tagNames(Map m) => [
    for (final t in ((m['attributes'] as Map)['tags'] as List? ?? []))
      if (_en(t['attributes']?['name']) != null) _en(t['attributes']['name'])!,
  ];

  // ---- Tag browsing ----

  @override
  TagCapabilities get tagCapabilities =>
      const TagCapabilities(include: IncludeMode.multiple, exclude: true, resultsListTags: true, serverRatings: true);

  @override
  Future<List<SourceTag>> fetchTags() async {
    final json = await getJson(Uri.parse('$api/manga/tag'));
    return [
      for (final t in (json['data'] as List))
        if ((_en(t['attributes']['name']) ?? _values(t['attributes']['name']).firstOrNull) != null)
          SourceTag(
            source: id,
            value: t['id'] as String,
            name: _en(t['attributes']['name']) ?? _values(t['attributes']['name']).first,
            group: t['attributes']['group'] as String?,
          ),
    ];
  }

  @override
  Future<List<BrowseHit>> browse({
    required List<SourceTag> include,
    required List<SourceTag> exclude,
    required BrowseSort sort,
    required int page,
    required List<String> ratings,
    required List<String> languages,
  }) async {
    const limit = 32;
    if ((page - 1) * limit >= 10000) return [];
    final q = <(String, String)>[
      ('limit', '$limit'),
      ('offset', '${(page - 1) * limit}'),
      ('includes[]', 'cover_art'),
      ('includes[]', 'author'),
      ('includedTagsMode', 'AND'),
      ('excludedTagsMode', 'OR'),
      ('availableTranslatedLanguage[]', SourceConfig.language),
      ('hasAvailableChapters', 'true'),
      switch (sort) {
        BrowseSort.latest => ('order[latestUploadedChapter]', 'desc'),
        BrowseSort.newest => ('order[createdAt]', 'desc'),
        _ => ('order[followedCount]', 'desc'),
      },
      for (final t in include) ('includedTags[]', t.value),
      for (final t in exclude) ('excludedTags[]', t.value),
      for (final r in (ratings.isEmpty ? SourceConfig.contentRatings : ratings)) ('contentRating[]', r),
      for (final l in languages) ('originalLanguage[]', l),
    ];
    final json = await getJson(Http.url('$api/manga', q));
    return [for (final m in (json['data'] as List)) BrowseHit(toManga(m as Map), tagNames(m))];
  }

  /// Which of [ids] have at least one chapter in the reading language readable on MangaDex
  /// itself. MangaDex's own "has chapters" also counts link-only chapters (e.g. MANGA Plus),
  /// which can't be read here. Never cached: always asked live.
  static Future<Set<String>> readableIds(List<String> ids) async {
    final readable = <String>{};
    var remaining = ids.toSet();
    var capped = false;
    for (var round = 0; round < 8 && remaining.isNotEmpty; round++) {
      capped = round == 7;
      final q = <(String, String)>[
        for (final id in remaining) ('manga[]', id),
        ('translatedLanguage[]', SourceConfig.language),
        ('includeExternalUrl', '0'),
        ('includeEmptyPages', '0'),
        ('limit', '100'),
        ('order[readableAt]', 'desc'),
        for (final r in allRatings) ('contentRating[]', r),
      ];
      final json = await getJson(Http.url('$api/chapter', q));
      final found = <String>{};
      for (final c in (json['data'] as List)) {
        for (final r in (c['relationships'] as List? ?? [])) {
          if (r['type'] == 'manga') found.add(r['id'] as String);
        }
      }
      final fresh = found.intersection(remaining);
      if (fresh.isEmpty) {
        capped = false;
        break;
      }
      readable.addAll(fresh);
      remaining = remaining.difference(fresh);
      if ((json['data'] as List).length < 100) {
        capped = false;
        break;
      }
    }
    // Out of rounds with titles still unasked about: the busiest series fill each answer, so an
    // older title may simply never have come up. Don't call it unreadable on that evidence.
    if (capped) readable.addAll(remaining);
    return readable;
  }

  /// How many distinct chapters each of [ids] has in the reading language (from MangaDex's
  /// aggregate, which counts each chapter number once however many groups posted it).
  /// A title whose lookup fails is left out of the answer.
  static Future<Map<String, int>> chapterCounts(List<String> ids) async {
    final out = <String, int>{};
    var next = 0;
    Future<void> worker() async {
      while (next < ids.length) {
        final id = ids[next++];
        try {
          final json = await getJson(
            Http.url('$api/manga/$id/aggregate', [('translatedLanguage[]', SourceConfig.language)]),
            background: true,
          );
          final numbers = <String>{};
          var listed = 0;
          final vols = json['volumes'];
          for (final v in (vols is Map ? vols.values : (vols as List? ?? const []))) {
            final ch = (v as Map)['chapters'];
            if (ch is Map) numbers.addAll(ch.keys.cast<String>());
            if (ch is List) listed += ch.length;
          }
          out[id] = numbers.length + listed;
        } catch (_) {}
      }
    }

    await Future.wait([for (var i = 0; i < 3; i++) worker()]);
    return out;
  }

  // ---- Works by author ----

  @override
  Future<List<SourceManga>> worksByAuthor(String name) async {
    final found = await getJson(Http.url('$api/author', [('name', name), ('limit', '10')]));
    final want = TitleMatcher.normalize(name);
    final data = found['data'] as List;
    var ids = [
      for (final a in data)
        if (TitleMatcher.normalize('${a['attributes']['name']}') == want) a['id'] as String,
    ];
    if (ids.isEmpty && data.isNotEmpty) ids = [data.first['id'] as String];
    final out = <SourceManga>[];
    for (final authorId in ids.take(3)) {
      final q = <(String, String)>[
        ('authorOrArtist', authorId),
        ('limit', '100'),
        ('includes[]', 'cover_art'),
        ('includes[]', 'author'),
        ('order[followedCount]', 'desc'),
        for (final r in SourceConfig.contentRatings) ('contentRating[]', r),
      ];
      final list = await getJson(Http.url('$api/manga', q));
      for (final m in (list['data'] as List)) {
        if (!out.any((o) => o.ref == m['id'])) out.add(toManga(m as Map));
      }
    }
    return out;
  }

  /// Tags for one title (genre lookup for the library filter).
  static Future<List<String>> genresOf(String mangaId) async {
    final r = await getJson(Uri.parse('$api/manga/$mangaId'));
    return tagNames(r['data'] as Map);
  }
}

import 'package:html/dom.dart';

import '../core/http.dart';
import '../models/models.dart';
import '../services/tags.dart';
import 'source.dart';

/// weebcentral.com (successor to MangaSee). HTML endpoints used by its own htmx frontend.
class WeebCentralSource extends MangaSource implements TagBrowsable, AuthorSearchable {
  @override
  final SourceID id = 'weebcentral';
  @override
  final String name = 'WeebCentral';
  @override
  final String defaultBaseUrl = 'https://weebcentral.com';

  @override
  Uri? pageUrl(SourceManga m) => Uri.parse('$baseUrl/series/${m.ref}');

  static const _anyFilters = <(String, String)>[
    ('official', 'Any'),
    ('anime', 'Any'),
    ('adult', 'Any'),
    ('display_mode', 'Full Display'),
  ];

  @override
  Future<List<SourceManga>> search(String query) => _searchData([
    ('author', ''),
    ('text', query),
    ('sort', 'Best Match'),
    ('order', 'Ascending'),
    ..._anyFilters,
  ]);

  String? _seriesRef(String href) {
    final i = href.indexOf('/series/');
    if (i < 0) return null;
    final id = href.substring(i + 8).split('/').first;
    return id.isEmpty ? null : id;
  }

  Future<List<SourceManga>> _searchData(List<(String, String)> q) async {
    final doc = await Http.document(
      Http.url('$baseUrl/search/data', q),
      headers: {'Referer': '$baseUrl/search', 'HX-Request': 'true'},
    );
    final order = <String>[];
    final found = <String, SourceManga>{};
    for (final a in doc.querySelectorAll('a[href*="/series/"]')) {
      final ref = _seriesRef(a.attributes['href'] ?? '');
      if (ref == null) continue;
      final m = found.putIfAbsent(ref, () {
        order.add(ref);
        return SourceManga(source: id, ref: ref, title: '');
      });
      final text = Soup.text(a);
      if (m.title.isEmpty && text.isNotEmpty && text.length < 200) m.title = text;
      final img = a.querySelector('img');
      if (m.coverUrl == null && img != null) {
        m.coverUrl = Soup.imageUrl(img, base);
        final alt = img.attributes['alt'] ?? '';
        if (m.title.isEmpty && alt.isNotEmpty) m.title = alt.replaceAll(' cover', '');
      }
    }
    return [
      for (final r in order)
        if (found[r]!.title.isNotEmpty) found[r]!,
    ];
  }

  @override
  Future<List<SourceChapter>> chapters(SourceManga manga) async {
    final doc = await Http.document(
      Uri.parse('$baseUrl/series/${manga.ref}/full-chapter-list'),
      headers: {'Referer': '$baseUrl/series/${manga.ref}', 'HX-Request': 'true'},
    );
    final out = <SourceChapter>[];
    for (final a in doc.querySelectorAll('a[href*="/chapters/"]')) {
      final href = a.attributes['href'] ?? '';
      final ref = href.split('/chapters/').last.split('/').first;
      if (ref.isEmpty) continue;
      final spans = [for (final s in a.querySelectorAll('span')) _ownText(s)];
      final label = spans.where((s) => ChapterKey.parse(s) != null && RegExp(r'[A-Za-z]').hasMatch(s)).firstOrNull ??
          Soup.text(a);
      final date = Soup.parseDate(a.querySelector('time')?.attributes['datetime']);
      out.add(SourceChapter(source: id, ref: ref, number: ChapterKey.parse(label), title: label, date: date));
    }
    return out;
  }

  static String _ownText(Element e) =>
      e.nodes.whereType<Text>().map((t) => t.text).join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();

  @override
  Future<List<PageRef>> pages(SourceChapter chapter) async {
    final url = Http.url('$baseUrl/chapters/${chapter.ref}/images', [
      ('is_prev', 'False'),
      ('current_page', '1'),
      ('reading_style', 'long_strip'),
    ]);
    final doc = await Http.document(url, headers: {'Referer': '$baseUrl/chapters/${chapter.ref}', 'HX-Request': 'true'});
    final urls = [
      for (final img in doc.querySelectorAll('img'))
        if (Soup.imageUrl(img, url) case final u? when !u.contains('/static/') && !u.endsWith('.svg')) u,
    ];
    if (urls.isEmpty) throw SourceError.noPages();
    return [for (final u in urls) PageRef(u, imageHeaders)];
  }

  @override
  TagCapabilities get tagCapabilities =>
      const TagCapabilities(include: IncludeMode.multiple, exclude: true, resultsListTags: false);

  static const _knownTags = [
    'Action', 'Adult', 'Adventure', 'Comedy', 'Doujinshi', 'Drama', 'Ecchi', 'Fantasy', 'Gender Bender', 'Harem',
    'Hentai', 'Historical', 'Horror', 'Isekai', 'Josei', 'Lolicon', 'Martial Arts', 'Mature', 'Mecha', 'Mystery',
    'Psychological', 'Romance', 'School Life', 'Sci-fi', 'Seinen', 'Shotacon', 'Shoujo', 'Shoujo Ai', 'Shounen',
    'Shounen Ai', 'Slice of Life', 'Smut', 'Sports', 'Supernatural', 'Tragedy', 'Yaoi', 'Yuri',
  ];

  @override
  Future<List<SourceTag>> fetchTags() async {
    var names = <String>[];
    try {
      final doc = await Http.document(Uri.parse('$baseUrl/search'));
      names = [
        for (final i in doc.querySelectorAll('input[name=included_tag]'))
          if ((i.attributes['value'] ?? '').isNotEmpty) i.attributes['value']!,
      ];
    } catch (_) {}
    if (names.isEmpty) names = _knownTags;
    return TagParse.dedupe([for (final n in names) SourceTag(source: id, value: n, name: n)]);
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
    final sortName = switch (sort) {
      BrowseSort.latest => 'Latest Updates',
      BrowseSort.newest => 'Recently Added',
      _ => 'Popularity',
    };
    final list = await _searchData([
      ('limit', '$limit'),
      ('offset', '${(page - 1) * limit}'),
      ('author', ''),
      ('text', ''),
      ('sort', sortName),
      ('order', 'Descending'),
      ..._anyFilters,
      for (final t in include) ('included_tag', t.value),
      for (final t in exclude) ('excluded_tag', t.value),
    ]);
    return [for (final m in list) BrowseHit(m)];
  }

  @override
  Future<List<SourceManga>> worksByAuthor(String name) => _searchData([
    ('limit', '64'),
    ('offset', '0'),
    ('author', name),
    ('text', ''),
    ('sort', 'Popularity'),
    ('order', 'Descending'),
    ..._anyFilters,
  ]);
}

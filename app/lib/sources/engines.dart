// Many manga sites run on the same few site engines. Each engine is written once;
// adding another site on that engine is one line in SourceRegistry.

import 'dart:convert';

import 'package:html/dom.dart';

import '../core/http.dart';
import '../models/models.dart';
import '../services/tags.dart';
import 'source.dart';

/// Path (+ query) of a link, relative to the site.
String pathOf(String href, Uri base) {
  try {
    final u = base.resolve(href);
    return u.path + (u.hasQuery ? '?${u.query}' : '');
  } catch (_) {
    return href;
  }
}

Uri absolute(String ref, String base) {
  if (ref.startsWith('http')) return Uri.parse(ref);
  return Uri.parse(base + (ref.startsWith('/') ? ref : '/$ref'));
}

/// Some engines load images from a JSON blob in a <script> instead of <img> tags.
List<String> pagesFromScripts(Document doc) {
  for (final s in doc.querySelectorAll('script')) {
    final js = s.text;
    if (!js.contains('"images"') && !js.contains('chapter_preloaded_images')) continue;
    for (final p in [RegExp(r'"images"\s*:\s*(\[[^\]]*\])'), RegExp(r'chapter_preloaded_images\s*=\s*(\[[^\]]*\])')]) {
      final m = p.firstMatch(js);
      if (m == null) continue;
      try {
        final arr = jsonDecode(m.group(1)!) as List;
        final urls = [for (final u in arr) if (u is String && u.isNotEmpty) u];
        if (urls.isNotEmpty) return urls;
      } catch (_) {}
    }
  }
  return [];
}

/// Last resort: chapter images usually share one folder, so pick the folder with the most images (3+).
List<String> pagesByDirectory(Document doc, Uri base) {
  final groups = <String, List<String>>{};
  final order = <String>[];
  for (final img in doc.querySelectorAll('img')) {
    final u = Soup.imageUrl(img, base);
    if (u == null) continue;
    final path = Uri.tryParse(u)?.path.toLowerCase() ?? '';
    final ext = path.contains('.') ? path.substring(path.lastIndexOf('.') + 1) : '';
    if (!const ['jpg', 'jpeg', 'png', 'webp', 'gif', 'avif'].contains(ext)) continue;
    final dir = u.substring(0, u.lastIndexOf('/'));
    if (!groups.containsKey(dir)) order.add(dir);
    final list = groups.putIfAbsent(dir, () => []);
    if (!list.contains(u)) list.add(u);
  }
  if (order.isEmpty) return [];
  order.sort((a, b) => groups[b]!.length.compareTo(groups[a]!.length));
  final best = groups[order.first]!;
  return best.length >= 3 ? best : [];
}

/// Elements matching [selector] that contain a match for [inner] (stands in for CSS :has()).
List<Element> having(Document doc, String selector, String inner) => [
  for (final e in doc.querySelectorAll(selector))
    if (e.querySelector(inner) != null) e,
];

String _title(Element a, String fallback) =>
    Soup.nonEmpty(Soup.text(a)) ?? Soup.nonEmpty(a.attributes['title']) ?? fallback;

// ---------------------------------------------------------------------------
// Madara (WordPress "wp-manga" theme): hundreds of sites.

class MadaraSource extends MangaSource implements TagBrowsable {
  MadaraSource({
    required this.id,
    required this.name,
    required this.defaultBaseUrl,
    this.mangaPath = 'manga',
    this.isAdult = false,
  });

  @override
  final SourceID id;
  @override
  final String name;
  @override
  final String defaultBaseUrl;
  final String mangaPath;
  @override
  final bool isAdult;

  String get _itemSel => 'div.c-tabs-item__content, div.page-item-detail, .manga__item';
  String get _linkSel => '.post-title a, h3 a, h4 a, a[href*="/$mangaPath/"]';

  @override
  Future<List<SourceManga>> search(String query) async {
    final doc = await Http.document(Http.url('$baseUrl/', [('s', query), ('post_type', 'wp-manga')]));
    var items = doc.querySelectorAll(_itemSel);
    if (items.isEmpty) items = [for (final p in doc.querySelectorAll('div.post-title')) if (p.parent != null) p.parent!];
    final out = <SourceManga>[];
    for (final item in items) {
      final a = item.querySelector(_linkSel);
      if (a == null) continue;
      final ref = pathOf(a.attributes['href'] ?? '', base);
      if (ref.isEmpty || out.any((o) => o.ref == ref)) continue;
      out.add(
        SourceManga(
          source: id,
          ref: ref,
          title: _title(a, ref),
          coverUrl: Soup.imageUrl(item.querySelector('img'), base),
        ),
      );
    }
    return out;
  }

  @override
  Future<List<SourceChapter>> chapters(SourceManga manga) async {
    final mangaUrl = absolute(manga.ref.endsWith('/') ? manga.ref : '${manga.ref}/', baseUrl);
    final headers = {'Referer': mangaUrl.toString(), 'X-Requested-With': 'XMLHttpRequest'};
    var items = <Element>[];
    // 1. Newer Madara: POST {manga}/ajax/chapters/
    try {
      final doc = await Http.document(mangaUrl.resolve('ajax/chapters/'), method: 'POST', headers: headers);
      items = doc.querySelectorAll('li.wp-manga-chapter');
    } catch (_) {}
    if (items.isEmpty) {
      // 2. Chapters already in the page, or 3. the old admin-ajax endpoint keyed by post id.
      final page = await Http.document(mangaUrl);
      items = page.querySelectorAll('li.wp-manga-chapter');
      if (items.isEmpty) {
        final holder = page.querySelector('#manga-chapters-holder[data-id], [data-post-id]');
        final postId = Soup.nonEmpty(holder?.attributes['data-id']) ?? holder?.attributes['data-post-id'] ?? '';
        if (postId.isNotEmpty) {
          final doc = await Http.document(
            Uri.parse('$baseUrl/wp-admin/admin-ajax.php'),
            method: 'POST',
            body: 'action=manga_get_chapters&manga=$postId',
            headers: {...headers, 'Content-Type': 'application/x-www-form-urlencoded'},
          );
          items = doc.querySelectorAll('li.wp-manga-chapter');
        }
      }
    }
    final out = <SourceChapter>[];
    for (final li in items) {
      final a = li.querySelector('a');
      final href = a?.attributes['href'] ?? '';
      if (a == null || href.isEmpty) continue;
      final label = Soup.text(a);
      final date = Soup.textOf(li, 'span.chapter-release-date i') ??
          Soup.textOf(li, 'span.chapter-release-date') ??
          li.querySelector('span.chapter-release-date a')?.attributes['title'];
      out.add(
        SourceChapter(
          source: id,
          ref: pathOf(href, base),
          number: ChapterKey.parse(label) ?? ChapterKey.parse(href),
          title: label,
          date: Soup.parseDate(date),
        ),
      );
    }
    return out;
  }

  @override
  Future<List<PageRef>> pages(SourceChapter chapter) async {
    var url = absolute(chapter.ref, baseUrl);
    if (!chapter.ref.contains('style=')) url = Http.url(url.toString(), [('style', 'list')]);
    final doc = await Http.document(url, headers: {'Referer': '$baseUrl/'});
    var urls = [
      for (final img in doc.querySelectorAll('div.page-break img, .reading-content img, #chapter-video-frame img'))
        ?Soup.imageUrl(img, url),
    ];
    if (urls.isEmpty) urls = pagesFromScripts(doc);
    if (urls.isEmpty) urls = pagesByDirectory(doc, url);
    if (urls.isEmpty) throw SourceError.noPages();
    return [for (final u in urls) PageRef(u, imageHeaders)];
  }

  @override
  TagCapabilities get tagCapabilities =>
      const TagCapabilities(include: IncludeMode.multiple, exclude: false, resultsListTags: true);

  @override
  Future<List<SourceTag>> fetchTags() async {
    final doc = await Http.document(Http.url('$baseUrl/', [('s', ''), ('post_type', 'wp-manga')]));
    final tags = <SourceTag>[];
    for (final box in doc.querySelectorAll('div.checkbox-group div.checkbox, .genres-filter .checkbox')) {
      final value = box.querySelector('input')?.attributes['value'] ?? '';
      if (value.isEmpty) continue;
      tags.add(SourceTag(source: id, value: value, name: TagParse.cleanName(Soup.textOf(box, 'label') ?? value)));
    }
    if (tags.isEmpty) {
      final home = await Http.document(Uri.parse('$baseUrl/'));
      for (final a in home.querySelectorAll('a[href*="/manga-genre/"]')) {
        final slug = TagParse.slug('/manga-genre/', a.attributes['href'] ?? '');
        if (slug == null) continue;
        tags.add(SourceTag(source: id, value: slug, name: TagParse.cleanName(Soup.nonEmpty(Soup.text(a)) ?? slug)));
      }
    }
    return TagParse.dedupe(tags);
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
    final order = switch (sort) {
      BrowseSort.latest => 'latest',
      BrowseSort.newest => 'new-manga',
      _ => 'views',
    };
    final q = <(String, String)>[
      ('s', ''),
      ('post_type', 'wp-manga'),
      ('op', '1'),
      ('m_orderby', order),
      for (final t in include) ('genre[]', t.value),
    ];
    final doc = await Http.document(Http.url(baseUrl + (page > 1 ? '/page/$page/' : '/'), q));
    final out = <BrowseHit>[];
    for (final item in doc.querySelectorAll(_itemSel)) {
      final a = item.querySelector(_linkSel);
      if (a == null) continue;
      final ref = pathOf(a.attributes['href'] ?? '', base);
      if (ref.isEmpty || out.any((h) => h.manga.ref == ref)) continue;
      var genres = [
        for (final g in item.querySelectorAll('.mg_genres a, .genres a, a[href*="/manga-genre/"]'))
          if (Soup.text(g).isNotEmpty) Soup.text(g),
      ];
      if (genres.isEmpty) {
        final line = Soup.textOf(item, '.mg_genres .summary-content');
        if (line != null) genres = [for (final g in line.split(',')) g.trim()];
      }
      final m = SourceManga(
        source: id,
        ref: ref,
        title: _title(a, ref),
        coverUrl: Soup.imageUrl(item.querySelector('img'), base),
      );
      if (genres.isNotEmpty) m.contentRating = ContentRating.fromTagKeys({for (final g in genres) TagMerger.key(g)}).name;
      out.add(BrowseHit(m, genres.isEmpty ? null : genres));
    }
    return out;
  }
}

// ---------------------------------------------------------------------------
// MangaThemesia (WordPress theme used by many scanlation groups)

class ThemesiaSource extends MangaSource implements TagBrowsable {
  ThemesiaSource({required this.id, required this.name, required this.defaultBaseUrl, this.mangaPath = 'manga'});

  @override
  final SourceID id;
  @override
  final String name;
  @override
  final String defaultBaseUrl;
  final String mangaPath;

  List<SourceManga> _cards(Document doc) {
    final out = <SourceManga>[];
    for (final a in doc.querySelectorAll('div.bsx a, div.bs a, .listupd a[href*="/$mangaPath/"]')) {
      final ref = pathOf(a.attributes['href'] ?? '', base);
      if (ref.isEmpty || out.any((o) => o.ref == ref)) continue;
      final title = Soup.textOf(a, '.tt') ?? Soup.nonEmpty(a.attributes['title']) ?? _title(a, ref);
      out.add(SourceManga(source: id, ref: ref, title: title, coverUrl: Soup.imageUrl(a.querySelector('img'), base)));
    }
    return out;
  }

  @override
  Future<List<SourceManga>> search(String query) async =>
      _cards(await Http.document(Http.url('$baseUrl/', [('s', query)])));

  @override
  Future<List<SourceChapter>> chapters(SourceManga manga) async {
    final doc = await Http.document(absolute(manga.ref, baseUrl));
    var items = doc.querySelectorAll('#chapterlist li, .eplister li');
    if (items.isEmpty) items = having(doc, 'li', 'a[href*="chapter"]');
    final out = <SourceChapter>[];
    for (final li in items) {
      final a = li.querySelector('a');
      final href = a?.attributes['href'] ?? '';
      if (a == null || href.isEmpty) continue;
      final label = Soup.textOf(li, '.chapternum') ?? Soup.textOf(li, '.epl-num') ?? Soup.text(a);
      final date = Soup.textOf(li, '.chapterdate') ?? Soup.textOf(li, '.epl-date');
      final num = double.tryParse(li.attributes['data-num'] ?? '') ?? ChapterKey.parse(label) ?? ChapterKey.parse(href);
      out.add(SourceChapter(source: id, ref: pathOf(href, base), number: num, title: label, date: Soup.parseDate(date)));
    }
    return out;
  }

  @override
  Future<List<PageRef>> pages(SourceChapter chapter) async {
    final url = absolute(chapter.ref, baseUrl);
    final doc = await Http.document(url, headers: {'Referer': '$baseUrl/'});
    var urls = pagesFromScripts(doc);
    if (urls.isEmpty) urls = [for (final img in doc.querySelectorAll('#readerarea img')) ?Soup.imageUrl(img, url)];
    if (urls.isEmpty) urls = pagesByDirectory(doc, url);
    if (urls.isEmpty) throw SourceError.noPages();
    return [for (final u in urls) PageRef(u, imageHeaders)];
  }

  @override
  TagCapabilities get tagCapabilities =>
      const TagCapabilities(include: IncludeMode.multiple, exclude: true, resultsListTags: false);

  @override
  Future<List<SourceTag>> fetchTags() async {
    final doc = await Http.document(Uri.parse('$baseUrl/$mangaPath/'));
    final tags = <SourceTag>[];
    for (final li in doc.querySelectorAll('ul.genrez li, .dropdown-menu.c4 li')) {
      final value = li.querySelector('input')?.attributes['value'] ?? '';
      if (value.isEmpty) continue;
      tags.add(SourceTag(source: id, value: value, name: TagParse.cleanName(Soup.textOf(li, 'label') ?? value)));
    }
    if (tags.isEmpty) {
      for (final a in doc.querySelectorAll('a[href*="/genres/"]')) {
        final slug = TagParse.slug('/genres/', a.attributes['href'] ?? '');
        if (slug == null) continue;
        tags.add(SourceTag(source: id, value: slug, name: TagParse.cleanName(Soup.nonEmpty(Soup.text(a)) ?? slug)));
      }
    }
    return TagParse.dedupe(tags);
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
    final order = switch (sort) {
      BrowseSort.latest => 'update',
      BrowseSort.newest => 'latest',
      _ => 'popular',
    };
    final q = <(String, String)>[
      ('page', '$page'),
      ('order', order),
      ('status', ''),
      ('type', ''),
      for (final t in include) ('genre[]', t.value),
      for (final t in exclude) ('genre[]', '-${t.value}'),
    ];
    final doc = await Http.document(Http.url('$baseUrl/$mangaPath/', q));
    return [for (final m in _cards(doc)) BrowseHit(m)];
  }
}

// ---------------------------------------------------------------------------
// Manganato family (Natomanga, MangaKakalot)

class NatoSource extends MangaSource implements TagBrowsable {
  NatoSource({required this.id, required this.name, required this.defaultBaseUrl});

  @override
  final SourceID id;
  @override
  final String name;
  @override
  final String defaultBaseUrl;

  @override
  Future<List<SourceManga>> search(String query) async {
    final q = query.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');
    final doc = await Http.document(Uri.parse('$baseUrl/search/story/$q'));
    final out = <SourceManga>[];
    for (final item in doc.querySelectorAll('.story_item, .search-story-item, .list-story-item')) {
      final a = item.querySelector('h3 a, .story_name a, a.item-title, a[href*="/manga/"]');
      if (a == null) continue;
      final ref = pathOf(a.attributes['href'] ?? '', base);
      if (ref.isEmpty || out.any((o) => o.ref == ref)) continue;
      out.add(
        SourceManga(source: id, ref: ref, title: _title(a, ref), coverUrl: Soup.imageUrl(item.querySelector('img'), base)),
      );
    }
    return out;
  }

  @override
  Future<List<SourceChapter>> chapters(SourceManga manga) async {
    // Newer Manganato-family sites load chapters from a JSON API instead of the page.
    final slug = manga.ref.split('/').where((s) => s.isNotEmpty).lastOrNull ?? manga.ref;
    try {
      final fromApi = await _chaptersFromApi(slug);
      if (fromApi.isNotEmpty) return fromApi;
    } catch (_) {}
    final doc = await Http.document(absolute(manga.ref, baseUrl));
    var rows = doc.querySelectorAll('.chapter-list .row, ul.row-content-chapter li');
    if (rows.isEmpty) rows = having(doc, 'li', 'a[href*="chapter"]');
    final out = <SourceChapter>[];
    for (final row in rows) {
      final a = row.querySelector('a');
      final href = a?.attributes['href'] ?? '';
      if (a == null || href.isEmpty) continue;
      final label = Soup.text(a);
      final spans = row.querySelectorAll('span[title]');
      final date = (spans.isNotEmpty ? spans.last.attributes['title'] : null) ?? Soup.textOf(row, '.chapter-time');
      out.add(
        SourceChapter(
          source: id,
          ref: pathOf(href, base),
          number: ChapterKey.parse(href) ?? ChapterKey.parse(label),
          title: label,
          date: Soup.parseDate(date),
        ),
      );
    }
    return out;
  }

  @override
  Future<List<PageRef>> pages(SourceChapter chapter) async {
    final url = absolute(chapter.ref, baseUrl);
    final doc = await Http.document(url, headers: {'Referer': '$baseUrl/'});
    var urls = [for (final img in doc.querySelectorAll('.container-chapter-reader img')) ?Soup.imageUrl(img, url)];
    if (urls.isEmpty) urls = pagesFromScripts(doc);
    if (urls.isEmpty) urls = pagesByDirectory(doc, url);
    if (urls.isEmpty) throw SourceError.noPages();
    return [for (final u in urls) PageRef(u, imageHeaders)];
  }

  /// GET {base}/api/manga/{slug}/chapters. Reads any list of objects carrying a chapter slug.
  Future<List<SourceChapter>> _chaptersFromApi(String slug) async {
    final json = await Http.json(
      Http.url('$baseUrl/api/manga/$slug/chapters', [('limit', '-1'), ('offset', '0')]),
      headers: {
        'Referer': '$baseUrl/manga/$slug',
        'Accept': 'application/json',
        'X-Requested-With': 'XMLHttpRequest',
      },
    );
    final rows = <Map>[];
    void walk(dynamic v) {
      if (v is List && v.any((e) => e is Map && (e['chapter_slug'] != null || e['slug'] != null))) {
        rows.addAll(v.whereType<Map>());
      } else if (v is Map) {
        v.values.forEach(walk);
      } else if (v is List) {
        v.forEach(walk);
      }
    }

    walk(json);
    final out = <SourceChapter>[];
    for (final r in rows) {
      final ch = (r['chapter_slug'] ?? r['slug']);
      if (ch is! String) continue;
      final name = (r['chapter_name'] ?? r['name'] ?? r['title']) as String? ?? ch;
      final cn = r['chapter_num'];
      final n = cn is num ? cn.toDouble() : (double.tryParse('${cn ?? ''}') ?? ChapterKey.parse(ch) ?? ChapterKey.parse(name));
      out.add(
        SourceChapter(
          source: id,
          ref: '/manga/$slug/$ch',
          number: n,
          title: name,
          date: Soup.parseDate((r['updated_at'] ?? r['created_at']) as String?),
        ),
      );
    }
    return out;
  }

  @override
  TagCapabilities get tagCapabilities =>
      const TagCapabilities(include: IncludeMode.single, exclude: false, resultsListTags: false);

  @override
  Future<List<SourceTag>> fetchTags() async {
    final doc = await Http.document(Uri.parse('$baseUrl/'));
    final tags = <SourceTag>[];
    for (final a in doc.querySelectorAll('a[href*="/genre/"], a[href*="/genre-"]')) {
      final href = a.attributes['href'] ?? '';
      final slug = TagParse.slug('/genre/', href) ?? RegExp(r'/(genre-[^/?#]+)').firstMatch(href)?.group(1);
      if (slug == null || slug == 'all') continue;
      final name = TagParse.cleanName(Soup.nonEmpty(Soup.text(a)) ?? slug);
      if (name.isEmpty || name.toLowerCase() == 'all') continue;
      tags.add(SourceTag(source: id, value: slug, name: name));
    }
    return TagParse.dedupe(tags);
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
    final type = switch (sort) {
      BrowseSort.latest => 'latest',
      BrowseSort.newest => 'newest',
      _ => 'topview',
    };
    final tag = include.firstOrNull;
    final p = tag == null ? '/genre/all' : (tag.value.startsWith('genre-') ? '/${tag.value}' : '/genre/${tag.value}');
    final doc = await Http.document(Http.url(baseUrl + p, [('type', type), ('page', '$page')]));
    final out = <BrowseHit>[];
    for (final item in doc.querySelectorAll(
      '.list-truyen-item-wrap, .content-genres-item, .list-comic-item-wrap, .story_item, .list-story-item',
    )) {
      final a = item.querySelector('h3 a, a.genres-item-name, a.list-story-item, a[href*="/manga/"]');
      if (a == null) continue;
      final ref = pathOf(a.attributes['href'] ?? '', base);
      if (ref.isEmpty || out.any((h) => h.manga.ref == ref)) continue;
      final title = Soup.nonEmpty(a.attributes['title']) ?? _title(a, ref);
      out.add(BrowseHit(SourceManga(source: id, ref: ref, title: title, coverUrl: Soup.imageUrl(item.querySelector('img'), base))));
    }
    return out;
  }
}

// ---------------------------------------------------------------------------
// Manga18fx (its own layout: /search?q=, Themesia-like cards)

class Manga18fxSource extends MangaSource {
  @override
  final SourceID id = 'manga18fx';
  @override
  final String name = 'Manga18fx';
  @override
  final String defaultBaseUrl = 'https://manga18fx.com';
  @override
  bool get isAdult => true;

  @override
  Future<List<SourceManga>> search(String query) async {
    final doc = await Http.document(Http.url('$baseUrl/search', [('q', query)]));
    final out = <SourceManga>[];
    for (final item in doc.querySelectorAll('.bsx-item, .page-item')) {
      final a = item.querySelector('h3 a, .tt a, a[href*="/manga/"]');
      if (a == null) continue;
      final ref = pathOf(a.attributes['href'] ?? '', base);
      if (!ref.contains('/manga/') || ref.contains('/chapter') || out.any((o) => o.ref == ref)) continue;
      final title = Soup.nonEmpty(a.attributes['title']) ?? _title(a, ref);
      out.add(SourceManga(source: id, ref: ref, title: title.trim(), coverUrl: Soup.imageUrl(item.querySelector('img'), base)));
    }
    return out;
  }

  @override
  Future<List<SourceChapter>> chapters(SourceManga manga) async {
    final doc = await Http.document(absolute(manga.ref, baseUrl));
    final seen = <String>{};
    final out = <SourceChapter>[];
    for (final a in doc.querySelectorAll('a[href*="${manga.ref}/chapter"]')) {
      final href = pathOf(a.attributes['href'] ?? '', base);
      if (!seen.add(href)) continue;
      final label = Soup.text(a);
      final row = a.parent;
      final date = Soup.textOf(row, '.chapter-time') ?? Soup.textOf(row, 'span.chapter-release-date') ?? Soup.textOf(row, 'span');
      out.add(
        SourceChapter(
          source: id,
          ref: href,
          number: ChapterKey.parse(href) ?? ChapterKey.parse(label),
          title: label.isEmpty ? null : label,
          date: Soup.parseDate(date),
        ),
      );
    }
    return out;
  }

  @override
  Future<List<PageRef>> pages(SourceChapter chapter) async {
    final url = absolute(chapter.ref, baseUrl);
    final doc = await Http.document(url, headers: {'Referer': '$baseUrl/'});
    var urls = [
      for (final img in doc.querySelectorAll('.read-content img, .page-break img, .reading-content img, #chapter-images img'))
        ?Soup.imageUrl(img, url),
    ];
    if (urls.isEmpty) urls = pagesFromScripts(doc);
    if (urls.isEmpty) urls = pagesByDirectory(doc, url);
    if (urls.isEmpty) throw SourceError.noPages();
    return [for (final u in urls) PageRef(u, imageHeaders)];
  }
}

import '../core/http.dart';
import '../models/models.dart';
import '../services/tags.dart';
import 'engines.dart';
import 'source.dart';

/// fanfox.net (MangaFox). Pages come from the mobile site's scrolling reader, which lists every image.
class MangaFoxSource extends MangaSource implements TagBrowsable {
  @override
  final SourceID id = 'mangafox';
  @override
  final String name = 'MangaFox';
  @override
  final String defaultBaseUrl = 'https://fanfox.net';
  static const _mobile = 'https://m.fanfox.net';
  static const _cookie = {'Cookie': 'isAdult=1'};

  @override
  Map<String, String> get imageHeaders => {'Referer': '$_mobile/', 'User-Agent': Http.safariUA};

  @override
  Uri? pageUrl(SourceManga m) => Uri.parse('$baseUrl/manga/${m.ref}/');

  String? _slug(String href) {
    final i = href.indexOf('/manga/');
    if (i < 0) return null;
    final s = href.substring(i + 7).split('/').first;
    return s.isEmpty ? null : s;
  }

  @override
  Future<List<SourceManga>> search(String query) async {
    final doc = await Http.document(Http.url('$baseUrl/search', [('title', query), ('page', '1')]), headers: _cookie);
    var items = doc.querySelectorAll('ul.manga-list-4-list > li');
    if (items.isEmpty) items = having(doc, 'li', 'a[href*="/manga/"]');
    final out = <SourceManga>[];
    for (final li in items) {
      final a = li.querySelector('a[href*="/manga/"]');
      final ref = a == null ? null : _slug(a.attributes['href'] ?? '');
      if (ref == null || out.any((o) => o.ref == ref)) continue;
      final title = Soup.textOf(li, '.manga-list-4-item-title a') ??
          Soup.nonEmpty(a!.attributes['title']) ??
          Soup.textOf(li, 'p a') ??
          ref;
      final tips = li.querySelectorAll('.manga-list-4-item-tip');
      out.add(
        SourceManga(
          source: id,
          ref: ref,
          title: title,
          coverUrl: Soup.imageUrl(li.querySelector('img'), base),
          summary: tips.isEmpty ? null : Soup.nonEmpty(Soup.text(tips.last)),
        ),
      );
    }
    return out;
  }

  @override
  Future<List<SourceChapter>> chapters(SourceManga manga) async {
    final doc = await Http.document(Uri.parse('$baseUrl/manga/${manga.ref}/'), headers: _cookie);
    var links = doc.querySelectorAll('ul.detail-main-list li a');
    if (links.isEmpty) links = doc.querySelectorAll('a[href*="/manga/${manga.ref}/"][href\$=".html"]');
    final out = <SourceChapter>[];
    final seen = <String>{};
    for (final a in links) {
      final href = a.attributes['href'] ?? '';
      final i = href.indexOf('/manga/');
      if (i < 0) continue;
      final path = href.substring(i);
      if (!seen.add(path)) continue;
      final label = Soup.textOf(a, '.title3') ?? Soup.nonEmpty(a.attributes['title']) ?? Soup.text(a);
      final cm = RegExp(r'/c([0-9]+(?:\.[0-9]+)?)/').firstMatch(path);
      final vm = RegExp(r'/v([0-9A-Za-z.]+)/').firstMatch(path);
      out.add(
        SourceChapter(
          source: id,
          ref: path,
          number: (cm != null ? double.tryParse(cm.group(1)!) : null) ?? ChapterKey.parse(label),
          volume: vm?.group(1),
          title: label,
          date: Soup.parseDate(Soup.textOf(a, '.title2')),
        ),
      );
    }
    return out;
  }

  @override
  Future<List<PageRef>> pages(SourceChapter chapter) async {
    // /manga/<slug>/v01/c001/1.html -> m.fanfox.net/roll_manga/<slug>/v01/c001/1.html
    final url = Uri.parse(_mobile + chapter.ref.replaceFirst('/manga/', '/roll_manga/'));
    final doc = await Http.document(url, headers: {..._cookie, 'Referer': '$_mobile/'});
    var imgs = doc.querySelectorAll('#viewer img');
    if (imgs.isEmpty) imgs = doc.querySelectorAll('img[data-original]');
    final urls = [
      for (final img in imgs)
        if (Soup.imageUrl(img, url) case final u? when !u.contains('/media/') && !u.contains('loading')) u,
    ];
    if (urls.isEmpty) throw SourceError.parse('MangaFox reader');
    return [for (final u in urls) PageRef(u, imageHeaders)];
  }

  @override
  TagCapabilities get tagCapabilities =>
      const TagCapabilities(include: IncludeMode.single, exclude: false, resultsListTags: false);

  @override
  Future<List<SourceTag>> fetchTags() async {
    final doc = await Http.document(Uri.parse('$baseUrl/directory/'), headers: _cookie);
    final tags = <SourceTag>[];
    for (final a in doc.querySelectorAll('a[href*="/directory/"]')) {
      final slug = TagParse.slug('/directory/', a.attributes['href'] ?? '');
      if (slug == null || slug.endsWith('.htm') || const ['completed', 'updated', 'new', 'ongoing'].contains(slug)) continue;
      final name = TagParse.cleanName(Soup.nonEmpty(a.attributes['title']) ?? Soup.nonEmpty(Soup.text(a)) ?? slug);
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
    final dir = include.isEmpty ? '/directory/' : '/directory/${include.first.value}/';
    final suffix = switch (sort) {
      BrowseSort.latest => '?latest',
      BrowseSort.newest => '?news',
      _ => '',
    };
    final doc = await Http.document(Uri.parse('$baseUrl$dir${page > 1 ? '$page.html' : ''}$suffix'), headers: _cookie);
    var items = doc.querySelectorAll('ul.manga-list-1-list > li');
    if (items.isEmpty) items = having(doc, 'li', 'a[href*="/manga/"] img');
    final out = <BrowseHit>[];
    for (final li in items) {
      final a = li.querySelector('a[href*="/manga/"]');
      final ref = a == null ? null : _slug(a.attributes['href'] ?? '');
      if (ref == null || out.any((h) => h.manga.ref == ref)) continue;
      final title = Soup.textOf(li, '.manga-list-1-item-title a') ?? Soup.nonEmpty(a!.attributes['title']) ?? ref;
      out.add(BrowseHit(SourceManga(source: id, ref: ref, title: title, coverUrl: Soup.imageUrl(li.querySelector('img'), base))));
    }
    return out;
  }
}

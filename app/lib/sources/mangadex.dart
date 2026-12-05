import '../core/net.dart';

class MdManga {
  MdManga({required this.id, required this.title, this.coverUrl, this.longStrip = false});
  final String id;
  final String title;
  final String? coverUrl;

  /// Webtoon-style (manhwa/manhua or tagged Long Strip): read as a vertical strip by default.
  final bool longStrip;
}

class MdChapter {
  MdChapter({required this.id, required this.number, this.title, this.group});
  final String id;
  final String number;
  final String? title;
  final String? group;

  String get label {
    final n = number.isEmpty ? 'Oneshot' : 'Chapter $number';
    return (title == null || title!.isEmpty) ? n : '$n: $title';
  }
}

/// Minimal MangaDex client for the phase 1 speed test. The full source layer
/// (search across 21 sites, merging, tags) is ported in phases 2 and 3.
class MangaDex {
  MangaDex._();

  static const _api = 'https://api.mangadex.org';
  static const headers = {'User-Agent': Net.appUA};
  static const _ratings = ['safe', 'suggestive'];

  static Future<List<MdManga>> popular({int offset = 0, int limit = 60, bool longStripOnly = false}) async {
    final q = <(String, String)>[
      ('limit', '$limit'),
      ('offset', '$offset'),
      ('includes[]', 'cover_art'),
      ('order[followedCount]', 'desc'),
      ('availableTranslatedLanguage[]', 'en'),
      ('hasAvailableChapters', 'true'),
      for (final r in _ratings) ('contentRating[]', r),
      // "Long Strip" format tag.
      if (longStripOnly) ('includedTags[]', '3e2b8dae-350e-4ab8-a8ce-016e844b9f0d'),
    ];
    final json = await Net.json(Net.url('$_api/manga', q), headers: headers);
    return [for (final m in (json['data'] as List)) _manga(m)];
  }

  static Future<List<MdManga>> search(String text) async {
    final q = <(String, String)>[
      ('title', text),
      ('limit', '30'),
      ('includes[]', 'cover_art'),
      ('order[relevance]', 'desc'),
      for (final r in _ratings) ('contentRating[]', r),
    ];
    final json = await Net.json(Net.url('$_api/manga', q), headers: headers);
    return [for (final m in (json['data'] as List)) _manga(m)];
  }

  static MdManga _manga(dynamic m) {
    final attr = m['attributes'];
    final titles = Map<String, dynamic>.from(attr['title'] ?? {});
    var title = titles['en'] as String?;
    if (title == null) {
      for (final alt in (attr['altTitles'] as List? ?? [])) {
        if (alt is Map && alt['en'] != null) {
          title = alt['en'] as String;
          break;
        }
      }
    }
    title ??= titles.values.isEmpty ? 'Untitled' : titles.values.first as String;
    String? cover;
    for (final r in (m['relationships'] as List? ?? [])) {
      if (r['type'] == 'cover_art' && r['attributes'] != null) {
        cover = 'https://uploads.mangadex.org/covers/${m['id']}/${r['attributes']['fileName']}.256.jpg';
      }
    }
    final lang = attr['originalLanguage'] as String? ?? '';
    final tags = (attr['tags'] as List? ?? []).map(
      (t) => (t['attributes']?['name']?['en'] as String? ?? '').toLowerCase(),
    );
    final strip = lang == 'ko' || lang.startsWith('zh') || tags.contains('long strip');
    return MdManga(id: m['id'] as String, title: title, coverUrl: cover, longStrip: strip);
  }

  /// English chapters in reading order, one per chapter number.
  static Future<List<MdChapter>> chapters(String mangaId) async {
    final out = <MdChapter>[];
    final seen = <String>{};
    for (var offset = 0; ; offset += 500) {
      final q = <(String, String)>[
        ('translatedLanguage[]', 'en'),
        ('order[chapter]', 'asc'),
        ('limit', '500'),
        ('offset', '$offset'),
        ('includes[]', 'scanlation_group'),
        for (final r in ['safe', 'suggestive', 'erotica', 'pornographic']) ('contentRating[]', r),
      ];
      final json = await Net.json(Net.url('$_api/manga/$mangaId/feed', q), headers: headers);
      final data = json['data'] as List;
      for (final c in data) {
        final a = c['attributes'];
        // Chapters hosted off-site have no pages on MangaDex.
        if (a['externalUrl'] != null || (a['pages'] ?? 0) == 0) continue;
        final num = (a['chapter'] as String?) ?? '';
        if (num.isNotEmpty && !seen.add(num)) continue;
        String? group;
        for (final r in (c['relationships'] as List? ?? [])) {
          if (r['type'] == 'scanlation_group') group = r['attributes']?['name'] as String?;
        }
        out.add(MdChapter(id: c['id'] as String, number: num, title: a['title'] as String?, group: group));
      }
      final total = json['total'] as int? ?? 0;
      if (offset + 500 >= total || data.isEmpty) break;
    }
    return out;
  }

  /// Full-quality page image URLs for a chapter.
  static Future<List<String>> pages(String chapterId) async {
    final json = await Net.json(Uri.parse('$_api/at-home/server/$chapterId'), headers: headers);
    final base = json['baseUrl'] as String;
    final hash = json['chapter']['hash'] as String;
    return [for (final f in (json['chapter']['data'] as List)) '$base/data/$hash/$f'];
  }
}

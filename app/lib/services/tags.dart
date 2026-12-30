// Tags, content levels and original languages, merged across every site.

import '../models/models.dart';

/// A tag as one site knows it.
class SourceTag {
  SourceTag({required this.source, required this.value, required this.name, this.group});
  final SourceID source;

  /// The value the site expects in its query (an id, a slug or the name itself).
  final String value;
  final String name;

  /// MangaDex groups its tags into genre / theme / format / content.
  final String? group;

  String get key => TagMerger.key(name);

  Map<String, dynamic> toJson() => {'s': source, 'v': value, 'n': name, if (group != null) 'g': group};
  static SourceTag fromJson(Map j) =>
      SourceTag(source: j['s'] as String, value: j['v'] as String, name: j['n'] as String, group: j['g'] as String?);
}

enum BrowseSort {
  popular('Popular'),
  latest('Latest update'),
  newest('Newly added'),
  rating('Rating (MyAnimeList)');

  const BrowseSort(this.label);
  final String label;
}

/// Content levels Safe / Ecchi / Mature / R18 = MangaDex safe / suggestive / erotica / pornographic.
enum ContentRating {
  safe('Safe', 'No sexual content', {}),
  suggestive('Ecchi', 'Fan service and ecchi (MangaDex: Suggestive)', {'ecchi', 'suggestive', 'fanservice'}),
  erotica('Mature', 'Sexual content, no explicit sex (MangaDex: Erotica)', {'mature', 'erotica'}),
  pornographic('R18', 'Explicit sex, 18+ (MangaDex: Pornographic)', {
    'hentai', 'smut', 'adult', 'pornographic', 'porn', '18', 'r18', 'explicit',
  });

  const ContentRating(this.label, this.detail, this.tagKeys);
  final String label;
  final String detail;

  /// Tag keys that put a title in this rating on sites without real ratings.
  final Set<String> tagKeys;

  static ContentRating? parse(String? s) => values.where((v) => v.name == s).firstOrNull;

  static ContentRating max(ContentRating a, ContentRating b) => a.index >= b.index ? a : b;

  /// The best-known level: MangaDex's own rating first, else the strongest any site gave.
  static ContentRating? of(List<SourceManga> links) {
    final md = links.where((l) => l.source == 'mangadex').map((l) => parse(l.contentRating)).whereType<ContentRating>();
    if (md.isNotEmpty) return md.first;
    ContentRating? best;
    for (final l in links) {
      final c = parse(l.contentRating);
      if (c != null) best = best == null ? c : max(best, c);
    }
    return best;
  }

  /// The strongest rating any tag implies.
  static ContentRating fromTagKeys(Set<String> keys) {
    for (final r in values.reversed) {
      if (r.tagKeys.any(keys.contains)) return r;
    }
    return safe;
  }
}

/// Where a series comes from. Japanese ≈ manga, Korean ≈ manhwa, Chinese ≈ manhua.
enum OriginalLanguage {
  japanese('Japanese', 'Manga', ['ja']),
  korean('Korean', 'Manhwa, mostly long-strip webtoons', ['ko']),
  chinese('Chinese', 'Manhua', ['zh', 'zh-hk']),
  other('Other', 'Everything else (English, French, …)', []);

  const OriginalLanguage(this.label, this.detail, this.mangaDexCodes);
  final String label;
  final String detail;
  final List<String> mangaDexCodes;

  static OriginalLanguage? parse(String? s) => values.where((v) => v.name == s).firstOrNull;

  static OriginalLanguage? fromCode(String? code) {
    final c = code?.toLowerCase() ?? '';
    if (c.isEmpty) return null;
    if (c.startsWith('ja')) return japanese;
    if (c.startsWith('ko')) return korean;
    if (c.startsWith('zh')) return chinese;
    return other;
  }

  static OriginalLanguage? fromMalType(String? t) => switch (t?.toLowerCase()) {
    'manga' || 'one-shot' || 'doujinshi' => japanese,
    'manhwa' => korean,
    'manhua' => chinese,
    'oel' => other,
    _ => null,
  };

  static OriginalLanguage? fromTagKeys(Set<String> keys) {
    if (keys.contains('manhwa') || keys.contains('korean')) return korean;
    if (keys.contains('manhua') || keys.contains('chinese')) return chinese;
    return null;
  }
}

enum IncludeMode { single, multiple }

class TagCapabilities {
  const TagCapabilities({
    required this.include,
    required this.exclude,
    required this.resultsListTags,
    this.serverRatings = false,
  });
  final IncludeMode include;
  final bool exclude;
  final bool resultsListTags;
  final bool serverRatings;
}

/// One manga from a browse page, with its genres when the page shows them.
class BrowseHit {
  BrowseHit(this.manga, [this.tagNames]);
  final SourceManga manga;
  final List<String>? tagNames;
}

/// One tag in the merged list, with each site's version of it.
class MergedTag {
  MergedTag({required this.key, required this.name, required this.group, required this.perSource});
  final String key;
  final String name;
  String group;
  final Map<SourceID, SourceTag> perSource;
}

class TagMerger {
  static const _synonyms = {
    'scifi': 'scifi', 'sciencefiction': 'scifi', 'sf': 'scifi',
    'shonen': 'shounen', 'shoujo': 'shoujo', 'shojo': 'shoujo',
    'shonenai': 'boyslove', 'shounenai': 'boyslove', 'bl': 'boyslove', 'yaoi': 'boyslove', 'boyslove': 'boyslove',
    'boylove': 'boyslove',
    'shojoai': 'girlslove', 'shoujoai': 'girlslove', 'gl': 'girlslove', 'yuri': 'girlslove', 'girlslove': 'girlslove',
    'girllove': 'girlslove',
    'oneshot': 'oneshot', 'oneshots': 'oneshot',
    'school': 'schoollife', 'schoollife': 'schoollife',
    'genderbender': 'genderswap', 'genderswap': 'genderswap',
    'webtoon': 'longstrip', 'webtoons': 'longstrip', 'longstrip': 'longstrip',
    'fullcolor': 'fullcolor', 'fullcolour': 'fullcolor', 'colored': 'fullcolor', 'coloured': 'fullcolor',
    '4koma': '4koma', 'yonkoma': '4koma',
    'magicalgirl': 'magicalgirls', 'magicalgirls': 'magicalgirls', 'mahoushoujo': 'magicalgirls',
    'monstergirl': 'monstergirls', 'monstergirls': 'monstergirls',
    'postapocalyptic': 'postapocalyptic', 'apocalypse': 'postapocalyptic',
    'history': 'historical', 'historical': 'historical',
    'sport': 'sports', 'sports': 'sports',
    'superpower': 'superpower', 'superpowers': 'superpower', 'powers': 'superpower',
    'martialart': 'martialarts', 'martialarts': 'martialarts',
    'slice': 'sliceoflife', 'sliceoflife': 'sliceoflife',
    'timetravel': 'timetravel', 'reincarnation': 'reincarnation', 'reincarnated': 'reincarnation',
    'romcom': 'romcom', 'harem': 'harem', 'reverseharem': 'reverseharem',
    'doujinshi': 'doujinshi', 'doujin': 'doujinshi',
    'vampire': 'vampires', 'vampires': 'vampires', 'zombie': 'zombies', 'zombies': 'zombies',
    'monster': 'monsters', 'monsters': 'monsters', 'ghost': 'ghosts', 'ghosts': 'ghosts', 'alien': 'aliens',
    'aliens': 'aliens',
    'demon': 'demons', 'demons': 'demons', 'videogame': 'videogames', 'videogames': 'videogames', 'game': 'games',
  };

  /// True when a title is almost certainly a vertical scroll even if no source tags it Long Strip.
  static bool impliesLongStrip(Set<String> keys, OriginalLanguage? lang) =>
      lang == OriginalLanguage.korean ||
      lang == OriginalLanguage.chinese ||
      keys.any(const {'manhwa', 'manhua', 'webtoon', 'webtoons', 'korean', 'chinese'}.contains);

  static final Map<String, String> _keyCache = {};

  static String key(String name) {
    final cached = _keyCache[name];
    if (cached != null) return cached;
    final k = TitleMatcher.normalize(name.replaceAll('&', 'and'));
    return _keyCache[name] = _synonyms[k] ?? k;
  }

  static const _groupOrder = ['format', 'genre', 'theme', 'other', 'content'];

  /// Sexual content, fetish and content-warning tags, gathered in their own group.
  static final Set<String> contentKeys = {
    'gore', 'sexualviolence', 'nudity', 'selfharm', 'suicide', 'drugs',
    'netorare', 'ntr', 'netori', 'cheating', 'infidelity', 'incest', 'milf', 'dilf', 'bdsm', 'bondage',
    'femdom', 'maledom', 'futanari', 'tentacles', 'rape', 'noncon', 'nonconsensual', 'dubcon',
    'lolicon', 'shotacon', 'loli', 'shota', 'nakadashi', 'creampie', 'bigbreasts', 'bigboobs', 'bigtits',
    'paizuri', 'virgin', 'uncensored', 'censored', 'sexualabuse', 'exhibitionism', 'ahegao', 'anal',
    'oral', 'blowjob', 'threesome', 'groupsex', 'orgy', 'masturbation', 'pregnant', 'pregnancy',
    'prostitution', 'harassment', 'voyeurism', 'footjob', 'feet', 'lingerie', 'swimsuit', 'bikini',
    'omegaverse', 'mindbreak', 'mindcontrol', 'hypnosis', 'corruption', 'blackmail', 'humiliation',
    'slave', 'slavery', 'sexualcontent', 'fanservice', 'lewd', 'softcore', 'hardcore',
    for (final r in ContentRating.values) ...r.tagKeys,
  };

  static String groupLabel(String g) => switch (g) {
    'genre' => 'Genres',
    'theme' => 'Themes',
    'format' => 'Format',
    'content' => 'Mature content & fetishes',
    _ => 'Other tags',
  };

  /// Merges every site's tags. Names come from the first site in [order] that has the tag.
  static List<MergedTag> merge(Map<SourceID, List<SourceTag>> catalogs, List<SourceID> order) {
    final merged = <String, MergedTag>{};
    for (final id in order) {
      for (final t in catalogs[id] ?? const <SourceTag>[]) {
        final k = t.key;
        if (k.isEmpty) continue;
        final m = merged.putIfAbsent(
          k,
          () => MergedTag(key: k, name: _tidy(t.name), group: t.group ?? '', perSource: {}),
        );
        m.perSource.putIfAbsent(id, () => t);
        if (m.group.isEmpty && t.group != null) m.group = t.group!;
      }
    }
    final list = merged.values.toList();
    for (final m in list) {
      if (contentKeys.contains(m.key)) m.group = 'content';
      if (m.group.isEmpty) m.group = 'other';
    }
    int g(MergedTag t) {
      final i = _groupOrder.indexOf(t.group);
      return i < 0 ? 99 : i;
    }

    list.sort((a, b) {
      final c = g(a).compareTo(g(b));
      return c != 0 ? c : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  static String _tidy(String s) {
    final t = s.trim();
    if (t == t.toLowerCase()) {
      return t.replaceAll('-', ' ').split(' ').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ');
    }
    return t;
  }
}

class TagParse {
  /// ".../manga-genre/slice-of-life/" -> "slice-of-life".
  static String? slug(String marker, String href) {
    final i = href.indexOf(marker);
    if (i < 0) return null;
    final rest = href.substring(i + marker.length);
    final s = rest.split(RegExp(r'[/?#]')).first;
    if (s.isEmpty || s == 'page') return null;
    return s;
  }

  static List<SourceTag> dedupe(List<SourceTag> tags) {
    final seen = <String>{};
    return [
      for (final t in tags)
        if (t.name.isNotEmpty && seen.add(t.value)) t,
    ];
  }

  /// "Action (1,234)" -> "Action"
  static String cleanName(String s) => s.replaceAll(RegExp(r'\s*\(?[0-9][0-9,.kK]*\)?\s*$'), '').trim();
}

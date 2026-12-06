import '../core/http.dart';
import '../models/models.dart';
import '../services/tags.dart';
import 'engines.dart';
import 'mangadex.dart';
import 'mangafox.dart';
import 'weebcentral.dart';

/// Everything a site needs to provide.
abstract class MangaSource {
  SourceID get id;
  String get name;

  /// The site's built-in address. Users can override it in Settings when a site moves.
  String get defaultBaseUrl;

  /// True for sources with a fixed API, where changing the address makes no sense.
  bool get isApi => false;

  /// Sites that mostly host adult content start disabled.
  bool get isAdult => false;

  String get baseUrl {
    final o = SourceConfig.domainOverrides[id];
    return (o != null && o.isNotEmpty) ? o : defaultBaseUrl;
  }

  Uri get base => Uri.parse('$baseUrl/');

  Map<String, String> get imageHeaders => {'Referer': '$baseUrl/', 'User-Agent': Http.safariUA};

  Future<List<SourceManga>> search(String query);
  Future<List<SourceChapter>> chapters(SourceManga manga);
  Future<List<PageRef>> pages(SourceChapter chapter);

  /// The title's page on the site (for genre lookup).
  Uri? pageUrl(SourceManga m) {
    if (m.ref.startsWith('http')) return Uri.parse(m.ref);
    return Uri.parse(baseUrl + (m.ref.startsWith('/') ? m.ref : '/${m.ref}'));
  }
}

/// Sites that can list manga by genre.
abstract class TagBrowsable {
  TagCapabilities get tagCapabilities;
  Future<List<SourceTag>> fetchTags();

  /// [page] starts at 1. [sort] is never rating (that one comes from MyAnimeList).
  Future<List<BrowseHit>> browse({
    required List<SourceTag> include,
    required List<SourceTag> exclude,
    required BrowseSort sort,
    required int page,
    required List<String> ratings,
    required List<String> languages,
  });
}

/// Sites that can list everything by one author or artist.
abstract class AuthorSearchable {
  Future<List<SourceManga>> worksByAuthor(String name);
}

/// Global options sources read (set from settings by the store).
class SourceConfig {
  static String language = 'en';
  static List<String> contentRatings = ['safe', 'suggestive'];
  static bool dataSaver = false;
  static Map<SourceID, String> domainOverrides = {};
}

class SourceRegistry {
  /// Every site the app knows. Order here is the default preference order.
  static final List<MangaSource> all = [
    MangaDexSource(),
    WeebCentralSource(),
    MangaFoxSource(),
    MadaraSource(id: 'mangaread', name: 'MangaRead', defaultBaseUrl: 'https://www.mangaread.org'),
    MadaraSource(
      id: 'toonily',
      name: 'Toonily',
      defaultBaseUrl: 'https://toonily.com',
      mangaPath: 'webtoon',
      isAdult: true,
    ),
    ThemesiaSource(id: 'rizzcomic', name: 'Rizz Fables', defaultBaseUrl: 'https://rizzfables.com', mangaPath: 'series'),
    ThemesiaSource(id: 'kingofshojo', name: 'King of Shojo', defaultBaseUrl: 'https://kingofshojo.com'),
    Manga18fxSource(),
  ];

  /// Sites removed from the app because they no longer work. Saved libraries may still mention them.
  static const Set<SourceID> retired = {'natomanga', 'mangakakalot', 'mangagalaxy'};

  /// The default order before the sites above were removed. A saved order equal to this was never dragged by hand.
  static const List<SourceID> _legacyOrder = [
    'mangadex', 'weebcentral', 'mangafox', 'natomanga', 'mangakakalot', 'mangaread', 'toonily',
    'manga18fx', 'mangagalaxy', 'rizzcomic', 'kingofshojo',
  ];

  static final Map<SourceID, MangaSource> _byId = {for (final s in all) s.id: s};

  static MangaSource? source(SourceID id) => _byId[id];
  static String name(SourceID id) => _byId[id]?.name ?? id;
  /// True when [order] (ignoring retired sites) is the old untouched default, so it can move to the new default.
  static bool isLegacyDefault(List<SourceID> order) {
    final o = order.where((id) => !retired.contains(id)).toList();
    final l = _legacyOrder.where((id) => !retired.contains(id)).toList();
    return o.length == l.length && [for (var i = 0; i < o.length; i++) o[i] == l[i]].every((x) => x);
  }

  static List<SourceID> get defaultOrder => [for (final s in all) s.id];
  /// New installs start with every listed site on, matching the maintainer's setup.
  static Set<SourceID> get defaultDisabled => {};
}

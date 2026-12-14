// Data types shared by the whole app. Field names match the Swift app's library.json
// so the old library can be read on first launch.

import '../services/tags.dart';

typedef SourceID = String;

/// Swift's JSONEncoder writes dates as seconds since 2001-01-01.
const _appleEpoch = 978307200.0;
DateTime? dateFromJson(dynamic v) {
  if (v == null) return null;
  if (v is num) return DateTime.fromMillisecondsSinceEpoch(((v + _appleEpoch) * 1000).round());
  if (v is String) return DateTime.tryParse(v);
  return null;
}

num? dateToJson(DateTime? d) => d == null ? null : d.millisecondsSinceEpoch / 1000 - _appleEpoch;

List<String> _strings(dynamic v) => v is List ? [for (final e in v) if (e is String) e] : <String>[];

/// A manga as one source knows it.
class SourceManga {
  SourceManga({
    required this.source,
    required this.ref,
    required this.title,
    List<String>? altTitles,
    this.coverUrl,
    this.summary,
    List<String>? authors,
    this.status,
    this.originalLanguage,
    this.contentRating,
    this.malId,
  }) : altTitles = altTitles ?? [],
       authors = authors ?? [];

  final SourceID source;
  final String ref;
  String title;
  List<String> altTitles;
  String? coverUrl;
  String? summary;
  List<String> authors;
  String? status;
  String? originalLanguage;

  /// "safe", "suggestive", "erotica" or "pornographic".
  String? contentRating;
  int? malId;

  String get id => '$source:$ref';
  List<String> get allTitles => [title, ...altTitles];

  Map<String, dynamic> toJson() => {
    'source': source,
    'ref': ref,
    'title': title,
    'altTitles': altTitles,
    if (coverUrl != null) 'coverURL': coverUrl,
    if (summary != null) 'summary': summary,
    'authors': authors,
    if (status != null) 'status': status,
    if (originalLanguage != null) 'originalLanguage': originalLanguage,
    if (contentRating != null) 'contentRating': contentRating,
    if (malId != null) 'malID': malId,
  };

  static SourceManga fromJson(Map j) => SourceManga(
    source: j['source'] as String,
    ref: j['ref'] as String,
    title: (j['title'] as String?) ?? '',
    altTitles: _strings(j['altTitles']),
    coverUrl: j['coverURL'] as String?,
    summary: j['summary'] as String?,
    authors: _strings(j['authors']),
    status: j['status'] as String?,
    originalLanguage: j['originalLanguage'] as String?,
    contentRating: j['contentRating'] as String?,
    malId: (j['malID'] as num?)?.toInt(),
  );
}

/// A chapter as one source knows it.
class SourceChapter {
  SourceChapter({
    required this.source,
    required this.ref,
    this.number,
    this.volume,
    this.title,
    this.group,
    this.date,
    this.parts,
    this.note,
  });

  final SourceID source;
  final String ref;
  final double? number;
  final String? volume;
  final String? title;
  final String? group;
  final DateTime? date;

  /// Set when this copy is a site's split chapter joined back together (10.1 + 10.2 → 10).
  /// The reader loads every part in order. Never saved: merging rebuilds it each time.
  final List<SourceChapter>? parts;

  /// Why the merger renumbered or joined this copy, shown in the chapter's "Read from" sheet.
  final String? note;

  String get id => parts == null ? '$source:$ref' : '$source:${parts!.map((p) => p.ref).join('+')}';

  SourceChapter copyWith({double? number, List<SourceChapter>? parts, String? note}) => SourceChapter(
    source: source,
    ref: ref,
    number: number ?? this.number,
    volume: volume,
    title: title,
    group: group,
    date: date,
    parts: parts ?? this.parts,
    note: note ?? this.note,
  );

  /// Key used to line up the same chapter across sources.
  String get mergeKey {
    if (number != null) return ChapterKey.format(number!);
    final t = TitleMatcher.normalize(title ?? '');
    return t.isEmpty ? 'oneshot' : 't:$t';
  }

  Map<String, dynamic> toJson() => {
    's': source,
    'r': ref,
    if (number != null) 'n': number,
    if (volume != null) 'v': volume,
    if (title != null) 't': title,
    if (group != null) 'g': group,
    if (date != null) 'd': date!.millisecondsSinceEpoch,
  };

  static SourceChapter fromJson(Map j) => SourceChapter(
    source: j['s'] as String,
    ref: j['r'] as String,
    number: (j['n'] as num?)?.toDouble(),
    volume: j['v'] as String?,
    title: j['t'] as String?,
    group: j['g'] as String?,
    date: j['d'] == null ? null : DateTime.fromMillisecondsSinceEpoch(j['d'] as int),
  );
}

class ChapterKey {
  static String format(double n) {
    if (n == n.roundToDouble() && n.abs() < 1e9) return n.toInt().toString();
    var s = n.toStringAsFixed(3);
    while (s.endsWith('0')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
    return s;
  }

  static final _patterns = [
    RegExp(r'(?:chapter|chap|ch|episode|ep)\.?\s*([0-9]+(?:\.[0-9]+)?)', caseSensitive: false),
    RegExp(r'/c([0-9]+(?:\.[0-9]+)?)/', caseSensitive: false),
    RegExp(r'chapter-([0-9]+(?:[-.][0-9]+)?)', caseSensitive: false),
    RegExp(r'([0-9]+(?:\.[0-9]+)?)'),
  ];

  /// Pulls a chapter number out of text like "Chapter 12.5", "Ch.012", "Episode 3".
  static double? parse(String text) {
    for (final p in _patterns) {
      final m = p.firstMatch(text);
      if (m != null) {
        final d = double.tryParse(m.group(1)!.replaceAll('-', '.'));
        if (d != null) return d;
      }
    }
    return null;
  }
}

/// One image of a chapter, plus the headers its host requires. Local files use a path.
class PageRef {
  const PageRef(this.url, [this.headers = const {}]);
  final String url;
  final Map<String, String> headers;
}

/// Saved per title: vertical scroll or page swipe.
enum ReadingLayout {
  paged('Swipe pages'),
  vertical('Vertical scroll');

  const ReadingLayout(this.label);
  final String label;
  static ReadingLayout? parse(String? s) => switch (s) {
    'paged' || 'pagedRTL' || 'pagedLTR' => paged,
    'vertical' => vertical,
    _ => null,
  };
}

/// One setting shared by every swiped title.
enum PageDirection {
  rtl('Right to left'),
  ltr('Left to right');

  const PageDirection(this.label);
  final String label;
}

enum LibrarySort {
  lastRead('Recently read'),
  dateAdded('Recently added'),
  title('Title'),
  unread('Most unread');

  const LibrarySort(this.label);
  final String label;
}

/// How the Updates tab groups new chapters.
enum UpdatesGroup {
  day('By day'),
  title('By title');

  const UpdatesGroup(this.label);
  final String label;
}

/// Updates tab order. Title and most-new only apply when grouped by title.
enum UpdatesSort {
  newest('Newest first'),
  oldest('Oldest first'),
  title('Title A–Z'),
  mostNew('Most new chapters');

  const UpdatesSort(this.label);
  final String label;

  bool get byTitleOnly => this == title || this == mostNew;
}

enum ReadStatus {
  reading('Reading'),
  completed('Completed'),
  planning('Planning to Read'),
  dropped('Dropped');

  const ReadStatus(this.label);
  final String label;
  /// Saved libraries from before the rename store "read"; it means Completed.
  static ReadStatus? parse(String? s) => values.where((v) => v.name == (s == 'read' ? 'completed' : s)).firstOrNull;
}

/// Where a title stands with its publisher, normalised from whatever words the sources use.
enum PublicationStatus {
  inProgress('In Progress'),
  hiatus('Hiatus'),
  completed('Completed'),
  cancelled('Cancelled');

  const PublicationStatus(this.label);
  final String label;

  static PublicationStatus? parse(String? raw) {
    final s = raw?.trim().toLowerCase() ?? '';
    if (s.isEmpty) return null;
    if (s.contains('hiatus') || s.contains('on hold') || s.contains('paused')) return hiatus;
    if (s.contains('cancel') || s.contains('discontinu') || s.contains('dropped')) return cancelled;
    if (s.contains('complete') || s.contains('finish') || s.contains('ended')) return completed;
    if (s.contains('ongoing') || s.contains('progress') || s.contains('releasing') || s.contains('publishing') || s.contains('serial')) {
      return inProgress;
    }
    return null;
  }
}

/// A manga in the app: one entry, linked to any number of sources.
class Series {
  Series({required this.id, required this.title});

  Series.fromManga(SourceManga m) : id = m.id, title = m.title {
    altTitles = [...m.altTitles];
    coverUrl = m.coverUrl;
    coverSource = m.source;
    summary = m.summary;
    authors = [...m.authors];
    status = m.status;
    originalLanguage = m.originalLanguage;
    links = [m];
  }

  final String id;
  String title;
  List<String> altTitles = [];
  String? coverUrl;
  SourceID? coverSource;

  /// True once the user picked a cover; it then stays whatever the sources change.
  bool coverLocked = false;
  String? summary;
  List<String> authors = [];
  String? status;
  String? originalLanguage;
  List<SourceManga> links = [];

  /// Per-manga source order, saved automatically when the user swaps a chapter's source.
  List<SourceID>? preferredSources;

  /// Per-chapter source pins, keyed by chapter merge key.
  Map<String, SourceID> chapterOverrides = {};
  bool inLibrary = false;
  DateTime dateAdded = DateTime.now();
  DateTime? lastRead;
  Set<String> readChapters = {};

  /// Personal note about this title (e.g. how to tell volumes apart). Empty string once cleared, so sync merges see the clear.
  String? notes;
  String? lastChapterKey;
  int lastPageIndex = 0;
  int? lastPageCount;
  ReadingLayout? readingLayout;
  double? stripWidth;
  int chapterCount = 0;
  double? latestChapter;
  ReadStatus? readStatus;
  List<String> genres = [];
  DateTime? genresChecked;
  Set<String>? knownChapters;

  /// Chapter typed in Manual Library Import, waiting to be matched once chapters load.
  double? importChapter;

  SourceManga? link(SourceID source) => links.where((l) => l.source == source).firstOrNull;

  void setLink(SourceManga m) {
    links.removeWhere((l) => l.source == m.source);
    links.add(m);
    for (final t in m.allTitles) {
      if (!altTitles.contains(t) && t != title) altTitles.add(t);
    }
    if (summary == null || summary!.isEmpty) summary = m.summary;
    if (authors.isEmpty) authors = [...m.authors];
    if (coverUrl == null && !coverLocked) {
      coverUrl = m.coverUrl;
      coverSource = m.source;
    }
    originalLanguage ??= m.originalLanguage;
  }

  /// Read under this chapter's key or, for a joined split chapter, every part read.
  bool isRead(MergedChapter c) =>
      readChapters.contains(c.key) || (c.aliases.isNotEmpty && c.aliases.every(readChapters.contains));

  int get unreadCount => (chapterCount - readChapters.length).clamp(0, 1 << 30);

  /// Manhwa, manhua and webtoons start in vertical scroll; everything else starts in swipe.
  ReadingLayout get autoLayout {
    final lang = originalLanguage?.toLowerCase();
    if (lang != null && (lang.startsWith('ko') || lang.startsWith('zh'))) return ReadingLayout.vertical;
    const strip = {'longstrip', 'manhwa', 'manhua', 'webtoon', 'webtoons'};
    if (genreKeys.any(strip.contains)) return ReadingLayout.vertical;
    return ReadingLayout.paged;
  }

  ReadingLayout get layout => readingLayout ?? autoLayout;

  Set<String> get genreKeys => {for (final g in genres) TagMerger.key(g)}..remove('');

  /// Publication status pooled across sources: MangaDex first, then any other site, then the saved value.
  PublicationStatus? get publication {
    final ordered = [...links.where((l) => l.source == 'mangadex'), ...links.where((l) => l.source != 'mangadex')];
    for (final raw in [for (final l in ordered) l.status, status]) {
      final p = PublicationStatus.parse(raw);
      if (p != null) return p;
    }
    return null;
  }

  int? get malId => links.map((l) => l.malId).whereType<int>().firstOrNull;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'altTitles': altTitles,
    if (coverUrl != null) 'coverURL': coverUrl,
    if (coverSource != null) 'coverSource': coverSource,
    if (coverLocked) 'coverLocked': true,
    if (summary != null) 'summary': summary,
    'authors': authors,
    if (status != null) 'status': status,
    if (originalLanguage != null) 'originalLanguage': originalLanguage,
    'links': [for (final l in links) l.toJson()],
    if (preferredSources != null) 'preferredSources': preferredSources,
    'chapterOverrides': chapterOverrides,
    'inLibrary': inLibrary,
    'dateAdded': dateToJson(dateAdded),
    if (lastRead != null) 'lastRead': dateToJson(lastRead),
    'readChapters': readChapters.toList(),
    if (lastChapterKey != null) 'lastChapterKey': lastChapterKey,
    'lastPageIndex': lastPageIndex,
    if (lastPageCount != null) 'lastPageCount': lastPageCount,
    if (readingLayout != null) 'readingLayout': readingLayout!.name,
    if (stripWidth != null) 'stripWidth': stripWidth,
    'chapterCount': chapterCount,
    if (latestChapter != null) 'latestChapter': latestChapter,
    if (notes != null) 'notes': notes,
    if (readStatus != null) 'readStatus': readStatus!.name,
    'genres': genres,
    if (genresChecked != null) 'genresChecked': dateToJson(genresChecked),
    if (knownChapters != null) 'knownChapters': knownChapters!.toList(),
    if (importChapter != null) 'importChapter': importChapter,
  };

  /// Tolerant: unknown or missing fields never wipe a saved library.
  static Series? fromJson(Map j) {
    final id = j['id'], title = j['title'];
    if (id is! String || title is! String) return null;
    final s = Series(id: id, title: title)
      ..altTitles = _strings(j['altTitles'])
      ..coverUrl = j['coverURL'] as String?
      ..coverSource = j['coverSource'] as String?
      ..coverLocked = j['coverLocked'] == true
      ..summary = j['summary'] as String?
      ..authors = _strings(j['authors'])
      ..status = j['status'] as String?
      ..originalLanguage = j['originalLanguage'] as String?
      ..links = [
        for (final l in (j['links'] as List? ?? []))
          if (l is Map && l['source'] is String && l['ref'] is String) SourceManga.fromJson(l),
      ]
      ..preferredSources = j['preferredSources'] is List ? _strings(j['preferredSources']) : null
      ..chapterOverrides = {
        for (final e in ((j['chapterOverrides'] as Map?) ?? {}).entries)
          if (e.key is String && e.value is String) e.key as String: e.value as String,
      }
      ..inLibrary = j['inLibrary'] == true
      ..dateAdded = dateFromJson(j['dateAdded']) ?? DateTime.now()
      ..lastRead = dateFromJson(j['lastRead'])
      ..readChapters = _strings(j['readChapters']).toSet()
      ..lastChapterKey = j['lastChapterKey'] as String?
      ..lastPageIndex = (j['lastPageIndex'] as num?)?.toInt() ?? 0
      ..lastPageCount = (j['lastPageCount'] as num?)?.toInt()
      ..readingLayout = ReadingLayout.parse((j['readingLayout'] ?? j['readingMode']) as String?)
      ..stripWidth = (j['stripWidth'] as num?)?.toDouble()
      ..chapterCount = (j['chapterCount'] as num?)?.toInt() ?? 0
      ..latestChapter = (j['latestChapter'] as num?)?.toDouble()
      ..notes = j['notes'] as String?
      ..readStatus = ReadStatus.parse(j['readStatus'] as String?)
      ..genres = _strings(j['genres'])
      ..genresChecked = dateFromJson(j['genresChecked'])
      ..knownChapters = j['knownChapters'] is List ? _strings(j['knownChapters']).toSet() : null
      ..importChapter = (j['importChapter'] as num?)?.toDouble();
    return s;
  }
}

/// A folder the user made. A title can sit in any number of folders.
class LibraryFolder {
  LibraryFolder({required this.id, required this.name, List<String>? seriesIds}) : seriesIds = seriesIds ?? [];
  final String id;
  String name;
  List<String> seriesIds;

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'seriesIDs': seriesIds};
  static LibraryFolder fromJson(Map j) =>
      LibraryFolder(id: j['id'] as String, name: j['name'] as String, seriesIds: _strings(j['seriesIDs']));
}

/// A new chapter found for a title marked Reading.
class ChapterUpdate {
  ChapterUpdate({
    required this.seriesId,
    required this.chapterKey,
    required this.chapterTitle,
    required this.source,
    this.released,
    required this.found,
    this.seen = false,
  });
  final String seriesId;
  final String chapterKey;
  final String chapterTitle;
  final SourceID source;
  final DateTime? released;
  final DateTime found;
  bool seen;
  String get id => '$seriesId#$chapterKey';

  Map<String, dynamic> toJson() => {
    'seriesID': seriesId,
    'chapterKey': chapterKey,
    'chapterTitle': chapterTitle,
    'source': source,
    if (released != null) 'released': dateToJson(released),
    'found': dateToJson(found),
    'seen': seen,
  };

  static ChapterUpdate? fromJson(Map j) {
    if (j['seriesID'] is! String || j['chapterKey'] is! String) return null;
    return ChapterUpdate(
      seriesId: j['seriesID'] as String,
      chapterKey: j['chapterKey'] as String,
      chapterTitle: (j['chapterTitle'] as String?) ?? '',
      source: (j['source'] as String?) ?? '',
      released: dateFromJson(j['released']),
      found: dateFromJson(j['found']) ?? DateTime.now(),
      seen: j['seen'] == true,
    );
  }
}

/// Chapter shown in the app: the same chapter from every source that has it.
class MergedChapter {
  MergedChapter({
    required this.key,
    this.number,
    required this.options,
    this.aliases = const {},
    this.doubts = const [],
    this.sourceKeys = const {},
  });
  final String key;
  final double? number;

  /// Keys this chapter was saved under before merging changed (e.g. 10.1 and 10.2 once they are
  /// joined into 10), so read marks and "new chapter" checks carry over.
  final Set<String> aliases;

  /// Why this entry might be a duplicate or out of place. Doubtful entries are shown, never hidden.
  final List<String> doubts;
  bool get uncertain => doubts.isNotEmpty;

  /// The keys each site's copy would have had before merging; lets Updates recognise a copy
  /// that was only moved apart as doubtful, instead of calling it new.
  final Set<String> sourceKeys;

  bool matchesKey(String? k) => k != null && (k == key || aliases.contains(k));

  /// All versions, best first. The first one is what the reader opens.
  final List<SourceChapter> options;
  SourceChapter get chosen => options[0];

  String get displayTitle {
    var s = number != null ? 'Chapter ${ChapterKey.format(number!)}' : (chosen.title ?? 'Oneshot');
    if (number != null) {
      final t = options.map((o) => o.title).whereType<String>().where((t) => t.isNotEmpty).firstOrNull;
      if (t != null) {
        final parsed = ChapterKey.parse(t);
        if ((parsed == null || ChapterKey.format(parsed) != ChapterKey.format(number!)) ||
            !t.toLowerCase().contains('chapter')) {
          s += ': $t';
        }
      }
    }
    return s;
  }

  List<SourceID> get sources {
    final seen = <SourceID>[];
    for (final o in options) {
      if (!seen.contains(o.source)) seen.add(o.source);
    }
    return seen;
  }
}

class TitleMatcher {
  static const _accents = {
    'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', 'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e',
    'ë': 'e', 'ē': 'e', 'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'ñ': 'n', 'ò': 'o', 'ó': 'o', 'ô': 'o',
    'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o', 'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ý': 'y', 'ÿ': 'y',
    'ß': 'ss', 'œ': 'oe', 'æ': 'ae',
  };

  static final _alnum = RegExp(r'[\p{L}\p{N}]', unicode: true);

  /// Lower-cased, accents and full-width forms folded, letters and digits only.
  static String normalize(String s) {
    final out = StringBuffer();
    for (final r in s.toLowerCase().runes) {
      var c = r;
      // Full-width ASCII.
      if (c >= 0xFF01 && c <= 0xFF5E) c -= 0xFEE0;
      final ch = String.fromCharCode(c).toLowerCase();
      final folded = _accents[ch] ?? ch;
      if (_alnum.hasMatch(folded)) out.write(folded);
    }
    return out.toString();
  }

  static Set<String> keys(Iterable<String> titles) => {
    for (final t in titles)
      if (normalize(t).length >= 2) normalize(t),
  };

  static bool matches(Iterable<String> a, Iterable<String> b) {
    final ka = keys(a);
    return keys(b).any(ka.contains);
  }
}

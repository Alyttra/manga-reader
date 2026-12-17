import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../models/models.dart';
import '../sources/source.dart';
import 'source_quality.dart';
import 'sync_marks.dart';
import 'tags.dart';

class AppSettings {
  List<SourceID> sourceOrder = SourceRegistry.defaultOrder;
  Set<SourceID> disabledSources = SourceRegistry.defaultDisabled;
  String language = 'en';
  bool showSuggestive = true;
  bool showErotica = false;
  bool showPornographic = false;

  /// Discreet privacy switch (left-edge swipe on Library): hides Mature and R18 titles in the Library only. Never saved: every launch starts hidden (the safer view).
  bool hideMature = true;
  bool dataSaver = false;

  /// Swipe direction for every paged title. Shared, not per title, because it gets changed often.
  PageDirection pageDirection = PageDirection.rtl;

  /// Default vertical-scroll page width, as a share of the screen (titles can override it).
  double stripWidth = 1.0;

  /// Vertical-scroll sensitivity: a multiplier on drag distance and fling speed.
  double stripSensitivity = 1.0;

  /// In vertical mode, dragging sideways also scrolls (left = forward).
  bool stripSideDrag = false;

  /// Direction of the sideways drag: false = left scrolls forward, true = right scrolls forward.
  bool stripSideDragRight = false;
  int preloadPages = 6;
  bool preloadNextChapter = true;

  /// Restores faded scans in the reader (contrast stretch decided once per chapter).
  bool enhanceFaded = true;
  int downloadAhead = 2;
  LibrarySort librarySort = LibrarySort.lastRead;
  UpdatesGroup updatesGroup = UpdatesGroup.day;
  UpdatesSort updatesSort = UpdatesSort.newest;
  Map<SourceID, String> domainOverrides = {};

  /// Discover hides titles with no readable chapters in the reading language (on by default).
  bool hasChaptersOnly = true;

  /// Discover and search hide titles whose saved status is Dropped / Completed (on by default).
  bool hideDropped = true;
  bool hideCompleted = true;
  bool hideReading = true;

  /// Picks the sharpest, least compressed copy of each chapter (one sample page per copy, per title).
  bool autoQuality = true;

  /// True once the user drags the source list themselves; until then swaps shape the order.
  bool manualOrder = false;

  /// Per source: how often the user swapped TO it and AWAY from it.
  Map<SourceID, (int, int)> sourceSwaps = {};

  void recordSwap(SourceID from, SourceID to) {
    if (from == to) return;
    final t = sourceSwaps[to] ?? (0, 0);
    sourceSwaps[to] = (t.$1 + 1, t.$2);
    final f = sourceSwaps[from] ?? (0, 0);
    sourceSwaps[from] = (f.$1, f.$2 + 1);
  }

  /// Sources you keep switching to go first; ones you keep leaving go last. Needs 3+ swaps per source.
  static List<SourceID> learnedOrder(List<SourceID> base, Map<SourceID, (int, int)> swaps) {
    double? consistency(SourceID id) {
      final s = swaps[id];
      if (s == null || s.$1 + s.$2 < 3) return null;
      return s.$1 / (s.$1 + s.$2);
    }

    final liked = base.where((id) => (consistency(id) ?? 0.5) >= 0.67).toList()
      ..sort((a, b) => swaps[b]!.$1.compareTo(swaps[a]!.$1));
    final avoided = base.where((id) => (consistency(id) ?? 0.5) <= 0.33).toList()
      ..sort((a, b) => swaps[a]!.$2.compareTo(swaps[b]!.$2));
    return [...liked, ...base.where((id) => !liked.contains(id) && !avoided.contains(id)), ...avoided];
  }

  List<SourceID> get fullOrder {
    final base = [
      ...sourceOrder,
      ...SourceRegistry.defaultOrder.where((id) => !sourceOrder.contains(id)),
    ].where((id) => SourceRegistry.source(id) != null).toList();
    return manualOrder ? base : learnedOrder(base, sourceSwaps);
  }

  /// Enabled sources in the user's order. Sources added in app updates are appended.
  List<SourceID> get enabledOrder => fullOrder.where((id) => !disabledSources.contains(id)).toList();

  Set<ContentRating> get allowedRatings => {
    ContentRating.safe,
    if (showSuggestive) ContentRating.suggestive,
    if (showErotica) ContentRating.erotica,
    if (showPornographic) ContentRating.pornographic,
  };

  Map<String, dynamic> toJson() => {
    'sourceOrder': sourceOrder,
    'disabledSources': disabledSources.toList(),
    'language': language,
    'showSuggestive': showSuggestive,
    'showErotica': showErotica,
    'showPornographic': showPornographic,
    'dataSaver': dataSaver,
    'pageDirection': pageDirection.name,
    'stripWidth': stripWidth,
    'stripSensitivity': stripSensitivity,
    'stripSideDrag': stripSideDrag,
    'stripSideDragRight': stripSideDragRight,
    'preloadPages': preloadPages,
    'preloadNextChapter': preloadNextChapter,
    'enhanceFaded': enhanceFaded,
    'downloadAhead': downloadAhead,
    'librarySort': librarySort.name,
    'updatesGroup': updatesGroup.name,
    'updatesSort': updatesSort.name,
    'domainOverrides': domainOverrides,
    'hasChaptersOnly': hasChaptersOnly,
    'hideDropped': hideDropped,
    'hideCompleted': hideCompleted,
    'hideReading': hideReading,
    'autoQuality': autoQuality,
    'manualOrder': manualOrder,
    'sourceSwaps': {for (final e in sourceSwaps.entries) e.key: [e.value.$1, e.value.$2]},
  };

  static AppSettings fromJson(Map j) {
    final s = AppSettings();
    T? v<T>(String k) => j[k] is T ? j[k] as T : null;
    s.sourceOrder = (v<List>('sourceOrder'))?.whereType<String>().toList() ?? s.sourceOrder;
    s.disabledSources = (v<List>('disabledSources'))?.whereType<String>().toSet() ?? s.disabledSources;
    // Sites that were removed from the app: forget them. An order nobody dragged moves to the new default.
    final savedOrder = s.sourceOrder;
    s.sourceOrder = SourceRegistry.isLegacyDefault(savedOrder)
        ? SourceRegistry.defaultOrder
        : savedOrder.where((id) => !SourceRegistry.retired.contains(id)).toList();
    s.disabledSources.removeAll(SourceRegistry.retired);
    s.language = v<String>('language') ?? s.language;
    s.showSuggestive = v<bool>('showSuggestive') ?? s.showSuggestive;
    s.showErotica = v<bool>('showErotica') ?? s.showErotica;
    s.showPornographic = v<bool>('showPornographic') ?? s.showPornographic;
    s.dataSaver = v<bool>('dataSaver') ?? s.dataSaver;
    final dir = v<String>('pageDirection');
    if (dir != null) {
      s.pageDirection = dir == 'ltr' ? PageDirection.ltr : PageDirection.rtl;
    } else if (v<String>('defaultReadingMode') == 'pagedLTR') {
      s.pageDirection = PageDirection.ltr;
    }
    s.stripWidth = (v<num>('stripWidth'))?.toDouble() ?? s.stripWidth;
    s.stripSensitivity = ((v<num>('stripSensitivity'))?.toDouble() ?? s.stripSensitivity).clamp(1.0, 4.0);
    s.stripSideDrag = v<bool>('stripSideDrag') ?? s.stripSideDrag;
    s.stripSideDragRight = v<bool>('stripSideDragRight') ?? s.stripSideDragRight;
    s.preloadPages = (v<num>('preloadPages'))?.toInt() ?? s.preloadPages;
    s.preloadNextChapter = v<bool>('preloadNextChapter') ?? s.preloadNextChapter;
    s.enhanceFaded = v<bool>('enhanceFaded') ?? s.enhanceFaded;
    s.downloadAhead = (v<num>('downloadAhead'))?.toInt() ?? s.downloadAhead;
    s.librarySort = LibrarySort.values.where((e) => e.name == v<String>('librarySort')).firstOrNull ?? s.librarySort;
    s.updatesGroup = UpdatesGroup.values.where((e) => e.name == v<String>('updatesGroup')).firstOrNull ?? s.updatesGroup;
    s.updatesSort = UpdatesSort.values.where((e) => e.name == v<String>('updatesSort')).firstOrNull ?? s.updatesSort;
    s.domainOverrides = {
      for (final e in ((v<Map>('domainOverrides')) ?? {}).entries)
        if (e.key is String && e.value is String) e.key as String: e.value as String,
    };
    s.hasChaptersOnly = v<bool>('hasChaptersOnly') ?? s.hasChaptersOnly;
    s.hideDropped = v<bool>('hideDropped') ?? s.hideDropped;
    s.hideCompleted = v<bool>('hideCompleted') ?? s.hideCompleted;
    s.hideReading = v<bool>('hideReading') ?? s.hideReading;
    s.autoQuality = v<bool>('autoQuality') ?? s.autoQuality;
    // Older saves: an order that differs from the default was dragged by hand.
    s.manualOrder = v<bool>('manualOrder') ?? !listEquals(s.sourceOrder, SourceRegistry.defaultOrder.where(s.sourceOrder.contains).toList());
    s.sourceSwaps = {
      for (final e in ((v<Map>('sourceSwaps')) ?? {}).entries)
        if (e.key is String && e.value is List && (e.value as List).length == 2)
          e.key as String: (((e.value as List)[0] as num).toInt(), ((e.value as List)[1] as num).toInt()),
    };
    return s;
  }
}

/// All saved state: every manga the user has opened (inLibrary marks saved ones), folders,
/// updates and settings. Written to mio_library.json; the Swift app's library.json is only read.
class LibraryStore extends ChangeNotifier {
  LibraryStore._();
  static final instance = LibraryStore._();

  Map<String, Series> series = {};
  AppSettings settings = AppSettings();
  List<LibraryFolder> folders = [];
  List<ChapterUpdate> updates = [];
  DateTime? lastUpdateCheck;

  /// How many titles came over from the Swift app on first launch (null = no import happened).
  int? importedFromSwift;

  late File _file;
  Timer? _saveTimer;

  Future<void> load() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    _file = File('${dir.path}/mio_library.json');
    Map? snap;
    try {
      if (await _file.exists()) snap = jsonDecode(await _file.readAsString()) as Map;
    } catch (_) {}
    if (snap == null) {
      // First launch of the Flutter app: bring over the Swift app's library (read only).
      final swift = File('${dir.path}/library.json');
      try {
        if (await swift.exists()) {
          snap = jsonDecode(await swift.readAsString()) as Map;
          importedFromSwift = (snap['series'] as List?)?.where((s) => s is Map && s['inLibrary'] == true).length ?? 0;
        }
      } catch (_) {}
    }
    if (snap != null) _apply(snap);
    applySettings();
    if (importedFromSwift != null) await save();
  }

  void _apply(Map snap) {
    series = {
      for (final j in (snap['series'] as List? ?? []))
        if (j is Map) ?Series.fromJson(j),
    }.fold<Map<String, Series>>({}, (m, s) => m..putIfAbsent(s.id, () => s));
    series.values.forEach(_dropRetiredSources);
    if (snap['settings'] is Map) settings = AppSettings.fromJson(snap['settings'] as Map);
    folders = [
      for (final f in (snap['folders'] as List? ?? []))
        if (f is Map && f['id'] is String && f['name'] is String) LibraryFolder.fromJson(f),
    ];
    updates = [
      for (final u in (snap['updates'] as List? ?? []))
        if (u is Map) ?ChapterUpdate.fromJson(u),
    ];
    lastUpdateCheck = dateFromJson(snap['lastUpdateCheck']);
  }

  /// Forgets picks that point at removed sites. A title whose only link is a removed site keeps it,
  /// so it stays in the library (and can be relinked) instead of vanishing.
  static void _dropRetiredSources(Series s) {
    bool gone(SourceID id) => SourceRegistry.retired.contains(id);
    final kept = s.links.where((l) => !gone(l.source)).toList();
    if (kept.isNotEmpty) s.links = kept;
    s.preferredSources = s.preferredSources?.where((id) => !gone(id)).toList();
    if (s.preferredSources?.isEmpty ?? false) s.preferredSources = null;
    s.chapterOverrides.removeWhere((_, id) => gone(id));
  }

  List<Series> get library => series.values.where((s) => s.inLibrary).toList();

  List<Series> sorted(List<Series> items) {
    final out = [...items];
    switch (settings.librarySort) {
      case LibrarySort.title:
        out.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
      case LibrarySort.dateAdded:
        out.sort((a, b) => b.dateAdded.compareTo(a.dateAdded));
      case LibrarySort.lastRead:
        out.sort((a, b) => (b.lastRead ?? b.dateAdded).compareTo(a.lastRead ?? a.dateAdded));
      case LibrarySort.unread:
        out.sort((a, b) => a.unreadCount == b.unreadCount ? a.title.compareTo(b.title) : b.unreadCount.compareTo(a.unreadCount));
    }
    return out;
  }

  void changed() {
    notifyListeners();
    scheduleSave();
  }

  void upsert(Series s) {
    series[s.id] = s;
    changed();
  }

  void mutate(String id, void Function(Series s) change) {
    final s = series[id];
    if (s == null) return;
    change(s);
    changed();
  }

  /// The reading status of the saved series that owns any of [links], without creating one.
  ReadStatus? statusOf(List<SourceManga> links) {
    for (final s in series.values) {
      if (s.readStatus != null && links.any((l) => s.link(l.source)?.ref == l.ref)) return s.readStatus;
    }
    return null;
  }

  /// Finds the saved series for a set of source entries, or creates one. One entry per manga.
  Series resolve(List<SourceManga> links) {
    for (final s in series.values) {
      if (links.any((l) => s.link(l.source)?.ref == l.ref)) {
        for (final l in links) {
          if (s.link(l.source) == null) s.setLink(l);
        }
        changed();
        return s;
      }
    }
    final order = settings.enabledOrder;
    int rank(SourceManga m) {
      final i = order.indexOf(m.source);
      return i < 0 ? 99 : i;
    }

    final sortedLinks = [...links]..sort((a, b) => rank(a).compareTo(rank(b)));
    final s = Series.fromManga(sortedLinks.first);
    for (final l in sortedLinks.skip(1)) {
      s.setLink(l);
    }
    upsert(s);
    return s;
  }

  /// Order of sources for one manga: its saved preference first, then the global order.
  List<SourceID> sourceOrder(Series s) {
    final global = settings.enabledOrder;
    final pref = s.preferredSources;
    if (pref == null) return global;
    return [...pref.where(global.contains), ...global.where((id) => !pref.contains(id))];
  }

  /// The user picked a source: pin that chapter (if any) and remember the choice for the manga.
  /// [from] is the source that was in use, so the swap can shape the default order.
  void prefer(SourceID source, String? chapterKey, String id, {SourceID? from}) {
    if (from != null && from != source) settings.recordSwap(from, source);
    mutate(id, (s) {
      if (chapterKey != null) s.chapterOverrides[chapterKey] = source;
      final current = s.preferredSources ?? settings.enabledOrder;
      s.preferredSources = [source, ...current.where((x) => x != source)];
    });
  }

  // ---- Status and library ----

  void addToLibrary(String id) => mutate(id, (s) {
    if (!s.inLibrary) {
      s.inLibrary = true;
      s.dateAdded = DateTime.now();
      SyncMarks.set(SyncMarks.key(['lib', id]), true);
    }
  });

  /// Setting any status also keeps the title in the library; clearing it removes the title.
  /// Passing [chapters] with the Read status marks every one of them read.
  void setStatus(ReadStatus? status, String id, {List<MergedChapter>? chapters}) {
    if (status == null) {
      remove(id);
      return;
    }
    if (status == ReadStatus.completed && chapters != null && chapters.isNotEmpty) {
      markReadThrough(id, chapters, chapters.length - 1);
    }
    mutate(id, (s) {
      s.readStatus = status;
      if (!s.inLibrary) {
        s.inLibrary = true;
        s.dateAdded = DateTime.now();
        SyncMarks.set(SyncMarks.key(['lib', id]), true);
      }
    });
    if (status != ReadStatus.reading) markUpdatesSeen(id);
  }

  void remove(String id) {
    mutate(id, (s) {
      s.inLibrary = false;
      s.readStatus = null;
    });
    SyncMarks.set(SyncMarks.key(['lib', id]), false);
    for (final f in folders) {
      if (f.seriesIds.remove(id)) SyncMarks.set(SyncMarks.key(['member', f.id, id]), false);
    }
    updates.removeWhere((u) => u.seriesId == id);
    changed();
  }

  /// Marks every chapter unread and resets the resume point, for rereading.
  void markAllUnread(String id) {
    mutate(id, (s) {
      for (final k in s.readChapters) {
        markRead(id, k, false);
      }
      s.readChapters.clear();
      s.lastChapterKey = null;
      s.lastPageIndex = 0;
      s.lastPageCount = null;
    });
  }

  /// Picks a cover and keeps it ("freezes" it) until [unfreeze]; null url resets to the sources' own.
  void setCover(String id, String url, SourceID source) => mutate(id, (s) {
    s.coverUrl = url;
    s.coverSource = source;
    s.coverLocked = true;
  });

  void unfreezeCover(String id) => mutate(id, (s) {
    s.coverLocked = false;
    final m = s.links.where((l) => l.coverUrl != null).firstOrNull;
    if (m != null) {
      s.coverUrl = m.coverUrl;
      s.coverSource = m.source;
    }
  });

  /// Saves a personal note (empty clears it).
  void setNotes(String id, String text) => mutate(id, (s) => s.notes = text.trim());

  /// Marks every chapter up to and including [index] as read and moves the resume point past it.
  void markReadThrough(String id, List<MergedChapter> all, int index) {
    if (index < 0 || index >= all.length) return;
    mutate(id, (s) {
      for (final c in all.take(index + 1)) {
        if (s.readChapters.add(c.key)) markRead(id, c.key, true);
      }
      s.lastChapterKey = all[index].key;
      s.lastPageIndex = 0;
      s.lastPageCount = 1;
    });
    if (index == all.length - 1) markUpdatesSeen(id);
  }

  // ---- Manual Library Import ----

  /// Saves a title as Reading and remembers the chapter the user is on. Chapters are matched
  /// later (see [applyImport]), so typing a number never waits on a chapter list.
  Series manualImport(List<SourceManga> links, double chapter) {
    final s = resolve(links);
    s.importChapter = chapter;
    // Counts as read now, so it sorts with recent titles and wins over older backups.
    s.lastRead = DateTime.now();
    setStatus(ReadStatus.reading, s.id);
    return s;
  }

  /// The chapter to continue from: the one closest to the typed number rounded to a whole
  /// number (45.6 → 46). Ties go to the earlier chapter, so nothing unread is skipped.
  static int? matchImport(List<MergedChapter> chapters, double typed) {
    final want = typed.roundToDouble();
    int? best;
    var bestGap = double.infinity;
    var bestWhole = false;
    for (var i = 0; i < chapters.length; i++) {
      final n = chapters[i].number;
      if (n == null) continue;
      final gap = (n - want).abs();
      // A whole-numbered chapter beats a .5 at the same distance.
      final whole = n == n.roundToDouble();
      if (gap < bestGap || (gap == bestGap && whole && !bestWhole)) {
        best = i;
        bestGap = gap;
        bestWhole = whole;
      }
    }
    return best;
  }

  /// Applies a pending import: every chapter before the matched one is read, and Continue
  /// reading starts at the matched chapter. Returns the matched chapter, or null if nothing was pending.
  MergedChapter? applyImport(String id, List<MergedChapter> chapters) {
    final s = series[id];
    final typed = s?.importChapter;
    if (s == null || typed == null || chapters.isEmpty) return null;
    final i = matchImport(chapters, typed) ?? 0;
    mutate(id, (s) {
      s.readChapters.addAll(chapters.take(i).map((c) => c.key));
      // The typed chapter and everything after it are unread, even if marked before.
      for (final c in chapters.skip(i)) {
        s.readChapters.remove(c.key);
        s.readChapters.removeAll(c.aliases);
      }
      s.lastChapterKey = chapters[i].key;
      s.lastPageIndex = 0;
      s.lastPageCount = null;
      s.importChapter = null;
    });
    return chapters[i];
  }

  /// Marks one chapter read or unread, including the parts it was joined from.
  void setRead(String id, MergedChapter c, bool read) => mutate(id, (s) {
    if (read) {
      s.readChapters.add(c.key);
    } else {
      s.readChapters.remove(c.key);
      s.readChapters.removeAll(c.aliases);
    }
    markRead(id, c.key, read);
    for (final k in c.aliases) {
      markRead(id, k, read);
    }
  });

  void toggleRead(String id, String key) => mutate(id, (s) {
    final nowRead = !s.readChapters.remove(key);
    if (nowRead) s.readChapters.add(key);
    markRead(id, key, nowRead);
  });

  /// Records a read/unread change for sync. Only matters once a chapter was ever un-read
  /// somewhere, so plain reads are recorded only when an unread mark exists to overrule.
  void markRead(String id, String key, bool read) {
    final k = SyncMarks.key(['read', id, key]);
    if (read && !SyncMarks.has(k)) return;
    SyncMarks.set(k, read);
  }

  // ---- Folders ----

  LibraryFolder? createFolder(String name) {
    final n = name.trim();
    if (n.isEmpty) return null;
    final f = LibraryFolder(id: '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 30)}', name: n);
    folders.add(f);
    SyncMarks.set(SyncMarks.key(['folder', f.id]), true);
    changed();
    return f;
  }

  void renameFolder(String id, String name) {
    final n = name.trim();
    final f = folders.where((f) => f.id == id).firstOrNull;
    if (n.isEmpty || f == null) return;
    f.name = n;
    changed();
  }

  void deleteFolder(String id) {
    folders.removeWhere((f) => f.id == id);
    SyncMarks.set(SyncMarks.key(['folder', id]), false);
    changed();
  }

  bool isIn(String seriesId, String folderId) =>
      folders.where((f) => f.id == folderId).firstOrNull?.seriesIds.contains(seriesId) ?? false;

  /// Adding to a folder also saves the title to the library.
  void toggleFolder(String seriesId, String folderId) {
    final f = folders.where((f) => f.id == folderId).firstOrNull;
    if (f == null) return;
    final added = !f.seriesIds.remove(seriesId);
    if (added) {
      f.seriesIds.add(seriesId);
      addToLibrary(seriesId);
    }
    SyncMarks.set(SyncMarks.key(['member', folderId, seriesId]), added);
    changed();
  }

  // ---- Updates ----

  /// Records a fresh chapter list. Chapters not seen before become updates when the title is
  /// marked Reading. The first list is only a baseline, except chapters out in the last week.
  void ingest(List<MergedChapter> chapters, String id, {bool notify = true}) {
    final s = series[id];
    if (chapters.isEmpty || s == null) return;
    final now = DateTime.now();
    s.chapterCount = chapters.length;
    s.latestChapter = chapters.last.number;
    // Aliases count as known, so a site's 10.1 + 10.2 joined into 10 isn't announced again.
    final keys = {for (final c in chapters) ...{c.key, ...c.aliases}};
    List<MergedChapter> fresh;
    final known = s.knownChapters;
    if (known != null) {
      fresh = chapters
          .where((c) => !known.contains(c.key) && !c.aliases.any(known.contains))
          // A copy only set apart as doubtful isn't new if its site's own number was already seen.
          .where((c) => !(c.uncertain && c.sourceKeys.any(known.contains)))
          .toList();
      s.knownChapters = known.union(keys);
    } else {
      final weekAgo = now.subtract(const Duration(days: 7));
      fresh = chapters.where((c) => (c.chosen.date ?? DateTime(1970)).isAfter(weekAgo)).toList();
      s.knownChapters = keys;
    }
    if (s.readStatus == ReadStatus.reading) {
      final existing = {for (final u in updates) u.id};
      final add = [
        for (final c in fresh)
          if (!s.isRead(c))
            ChapterUpdate(
              seriesId: id,
              chapterKey: c.key,
              chapterTitle: c.displayTitle,
              source: c.chosen.source,
              released: c.chosen.date,
              found: now,
            ),
      ].where((u) => !existing.contains(u.id)).toList();
      if (add.isNotEmpty) {
        updates.insertAll(0, add.reversed);
        if (updates.length > 500) updates.removeRange(500, updates.length);
      }
    }
    if (notify) {
      changed();
    } else {
      scheduleSave();
    }
  }

  int get unseenUpdateCount => updates
      .where((u) => !u.seen && series[u.seriesId]?.inLibrary == true && !(series[u.seriesId]?.readChapters.contains(u.chapterKey) ?? true))
      .length;

  void markSeen(ChapterUpdate u) {
    if (u.seen) return;
    u.seen = true;
    changed();
  }

  void markUpdatesSeen([String? seriesId]) {
    var any = false;
    for (final u in updates) {
      if (!u.seen && (seriesId == null || u.seriesId == seriesId)) {
        u.seen = true;
        any = true;
      }
    }
    if (any) changed();
  }

  void clearUpdates() {
    updates.clear();
    changed();
  }

  /// True when the privacy switch is on and this title is rated Mature or R18 (unrated titles stay visible).
  bool isHiddenMature(Series s) {
    if (!settings.hideMature) return false;
    final r = ContentRating.of(s.links);
    return r == ContentRating.erotica || r == ContentRating.pornographic;
  }

  void settingsChanged() {
    applySettings();
    changed();
  }

  void applySettings() {
    SourceConfig.language = settings.language;
    SourceConfig.contentRatings = [for (final r in settings.allowedRatings) r.name];
    SourceConfig.dataSaver = settings.dataSaver;
    SourceConfig.domainOverrides = settings.domainOverrides;
    SourceQuality.enabled = settings.autoQuality;
  }

  void scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 1), save);
  }

  /// Everything this store saves, as plain JSON-ready maps (what save() writes).
  Map<String, dynamic> snapshot() => {
    'series': [for (final s in series.values) s.toJson()],
    'settings': settings.toJson(),
    'folders': [for (final f in folders) f.toJson()],
    'updates': [for (final u in updates) u.toJson()],
    if (lastUpdateCheck != null) 'lastUpdateCheck': dateToJson(lastUpdateCheck),
  };

  /// Replaces everything with a snapshot (e.g. from a backup) and saves it.
  Future<void> restore(Map snap) async {
    _apply(snap);
    applySettings();
    notifyListeners();
    await save();
  }

  /// Encodes and writes on a background thread, so saving never costs a frame.
  Future<void> save() async {
    _saveTimer?.cancel();
    final snap = snapshot();
    final path = _file.path;
    await compute(_write, (path, snap));
  }

  static Future<void> _write((String, Map<String, dynamic>) args) async {
    final (path, snap) = args;
    final tmp = File('$path.tmp');
    await tmp.writeAsString(jsonEncode(snap), flush: true);
    await tmp.rename(path);
  }
}

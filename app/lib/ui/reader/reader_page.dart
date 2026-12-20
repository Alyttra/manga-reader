import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/gamepad.dart';
import '../../core/http.dart';
import '../../core/image_store.dart';
import '../../core/net_image.dart';
import '../../models/models.dart';
import '../../services/chapter_service.dart';
import '../../services/history_store.dart';
import '../../services/library_jobs.dart';
import '../../services/library_store.dart';
import '../../services/source_quality.dart';
import '../../sources/source.dart';
import '../widgets.dart';
import 'page_enhance.dart';
import 'page_image.dart';

/// Bouncing physics that makes a finger drag travel [sensitivity] times as far.
/// (Fling speed is scaled once, at the moment the finger lifts: see [_StripPosition].)
class _SensitivePhysics extends BouncingScrollPhysics {
  const _SensitivePhysics({required this.sensitivity, super.parent});
  final double sensitivity;

  @override
  _SensitivePhysics applyTo(ScrollPhysics? ancestor) =>
      _SensitivePhysics(sensitivity: sensitivity, parent: buildParent(ancestor));

  // Without this Flutter keeps the old physics when only the sensitivity changes.
  @override
  bool shouldUpdate(covariant _SensitivePhysics old) => sensitivity != old.sensitivity || super.shouldUpdate(old);

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) =>
      super.applyPhysicsToUserOffset(position, offset * sensitivity);
}

/// Scales fling speed only when a finger drag ends. (Scaling inside the physics instead is
/// wrong: Flutter restarts a fling with its own velocity whenever page sizes change, which
/// would multiply the speed again and again.)
class _StripPosition extends ScrollPositionWithSingleContext {
  _StripPosition(this.sensitivity, {required super.physics, required super.context, super.initialPixels, super.keepScrollOffset, super.oldPosition, super.debugLabel});
  final double Function() sensitivity;

  @override
  void goBallistic(double velocity) => super.goBallistic(activity is DragScrollActivity ? velocity * sensitivity() : velocity);
}

class _StripController extends ScrollController {
  _StripController(this.sensitivity);
  final double Function() sensitivity;

  @override
  ScrollPosition createScrollPosition(ScrollPhysics physics, ScrollContext context, ScrollPosition? oldPosition) =>
      _StripPosition(sensitivity, physics: physics, context: context, initialPixels: initialScrollOffset, keepScrollOffset: keepScrollOffset, oldPosition: oldPosition, debugLabel: debugLabel);
}

/// One entry in the reader: a page, or the divider after a chapter.
class _Item {
  _Item.page(this.chapter, PageRef p, this.pageIndex, this.pageCount) : page = p, isDivider = false;
  _Item.divider(this.chapter) : page = null, pageIndex = 0, pageCount = 0, isDivider = true;

  final int chapter; // index into the chapter list
  final PageRef? page;
  final int pageIndex;
  final int pageCount;
  final bool isDivider;
  String get url => page!.url;
  Map<String, String> get headers => page!.headers;
}

/// The reader. Chapters join seamlessly (the next one is added below, the previous one above);
/// each title remembers scroll or swipe, the swipe direction is one global setting, and the
/// controls appear on press-and-hold. Progress is kept here and saved on pause, chapter change
/// and exit, never on every page, so saving can't cost a frame.
class ReaderPage extends StatefulWidget {
  const ReaderPage({super.key, required this.seriesId, required this.chapters, required this.start, this.startPage = 0});

  final String seriesId;
  final List<MergedChapter> chapters;
  final int start;
  final int startPage;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> with SingleTickerProviderStateMixin {
  final store = LibraryStore.instance;
  late List<MergedChapter> _chapters = widget.chapters;
  late final Series? _series = store.series[widget.seriesId];
  late ReadingLayout _layout = _series?.layout ?? ReadingLayout.paged;
  bool get _strip => _layout == ReadingLayout.vertical;
  bool get _rtl => store.settings.pageDirection == PageDirection.rtl;
  bool _controls = false;
  DateTime _lastScrollAt = DateTime(2000);
  bool _caughtScroll = false; // this touch stopped a moving scroll


  // Items before the starting chapter grow upward (strip mode) so adding a previous
  // chapter never shifts what you are looking at. _before[0] is the item just above.
  final List<_Item> _before = [];
  final List<_Item> _after = [];
  late int _firstLoaded = widget.start;
  late int _lastLoaded = widget.start;
  bool _loadingNext = false, _loadingPrev = false;
  bool _noNext = false, _noPrev = false;
  String? _error;
  String? _nextError;
  final Map<int, SourceID> _loadedFrom = {};

  late final _scroll = _StripController(() => store.settings.stripSensitivity);
  PageController? _pager;
  final _centerKey = UniqueKey();
  int _current = 0; // index into the combined list (before reversed + after)
  int _lastChapterSeen = -1;
  bool _zoomed = false;
  Timer? _commitTimer;
  String? _toast;
  Timer? _toastTimer;

  // Swipe mode has no divider pages (they showed as a black screen between chapters).
  List<_Item> get _all => [..._before.reversed, ..._after].where((it) => _strip || !it.isDivider).toList();

  double get _stripWidth => (_series?.stripWidth ?? store.settings.stripWidth).clamp(0.4, 1.0);

  @override
  void initState() {
    super.initState();
    _claimResources();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _scroll.addListener(_onStripScroll);
    _padSub = Gamepad.events.listen(_onPad);
    _padTicker = Ticker(_onPadTick);
    _loadStart();
  }

  /// The reader takes the image cache and the download slots for itself: decoded covers are
  /// let go and cover prefetching stops until the reader closes.
  void _claimResources() {
    ImageStore.instance.readers++;
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
    // Tall manhwa pages are decoded at full sharpness (tens of MB each): room for many.
    cache.maximumSizeBytes = 1 << 30;
    cache.maximumSize = 1000;
  }

  @override
  void dispose() {
    _padSub?.cancel();
    _padTicker?.stop();
    _padTicker?.dispose();
    // Hand back a clean cache once the last reader closes; covers decode again from disk,
    // off the UI thread. (Switching chapter opens a new reader before the old one closes.)
    if (--ImageStore.instance.readers <= 0) {
      ImageStore.instance.readers = 0;
      PaintingBinding.instance.imageCache
        ..clear()
        ..maximumSizeBytes = 250 << 20
        ..maximumSize = 400;
    }
    _commit();
    HistoryStore.instance.close();
    _commitTimer?.cancel();
    _toastTimer?.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _scroll.dispose();
    _pager?.dispose();
    super.dispose();
  }

  // ---- loading ----

  Future<List<_Item>> _fetch(int c) async {
    final ch = _chapters[c];
    List<PageRef>? pages = await DownloadManager.instance.localPages(widget.seriesId, ch.key);
    if (pages == null) {
      final (opt, p) = await ChapterService.pages(ch);
      _loadedFrom[c] = opt.source;
      pages = p;
    } else {
      _loadedFrom.remove(c);
    }
    if (store.settings.enhanceFaded) {
      // One decision for the whole chapter, from a few sampled pages. The pages are fetched
      // anyway; if it takes long the pages open as they are and are restored when it is done.
      final done = PageEnhance.analyze(pages);
      await done.timeout(const Duration(seconds: 2), onTimeout: () {});
    }
    return [for (var i = 0; i < pages.length; i++) _Item.page(c, pages[i], i, pages.length)];
  }

  Future<void> _loadStart() async {
    try {
      final items = await _fetch(widget.start);
      if (!mounted) return;
      final startPage = widget.startPage.clamp(0, items.isEmpty ? 0 : items.length - 1);
      if (_strip && startPage > 0) {
        // Learn the real size of the pages above the resume point first, so it opens exactly there.
        await Future.wait([
          for (final it in items.take(startPage)) PageShapes.learn(it.url, headers: it.headers),
        ]).timeout(const Duration(seconds: 5), onTimeout: () => []);
        if (!mounted) return;
      }
      setState(() {
        _after.addAll(items);
        _after.add(_Item.divider(widget.start));
        _current = startPage;
        _lastChapterSeen = widget.start;
        _pager = PageController(initialPage: startPage);
      });
      _historyOpen(widget.start, startPage, items.length);
      if (_strip && startPage > 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scroll.hasClients) _scroll.jumpTo(_offsetOf(startPage, _pageWidth));
        });
      }
      _preload();
      _scheduleCommit();
      _downloadAhead();
    } catch (e) {
      if (mounted) setState(() => _error = describe(e));
    }
  }

  Future<void> _loadNext() async {
    if (_loadingNext || _noNext) return;
    final next = _lastLoaded + 1;
    if (next >= _chapters.length) {
      setState(() => _noNext = true);
      return;
    }
    _loadingNext = true;
    try {
      final items = await _fetch(next);
      if (!mounted) return;
      final oldLen = _all.length;
      setState(() {
        _after.addAll(items);
        _after.add(_Item.divider(next));
        _lastLoaded = next;
        _nextError = null;
      });
      // Swiped onto the "loading next chapter" page meanwhile: it is now the real first page.
      if (!_strip && _current >= oldLen) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _arrive(_current);
        });
      }
    } catch (e) {
      if (mounted) setState(() => _nextError = describe(e));
    } finally {
      _loadingNext = false;
    }
  }

  Future<void> _loadPrev() async {
    if (_loadingPrev || _noPrev) return;
    final prev = _firstLoaded - 1;
    if (prev < 0) {
      setState(() => _noPrev = true);
      return;
    }
    _loadingPrev = true;
    try {
      final items = await _fetch(prev);
      if (!mounted) return;
      final added = items.length + (_strip ? 1 : 0);
      setState(() {
        _before.add(_Item.divider(prev));
        _before.addAll(items.reversed);
        _firstLoaded = prev;
        _current += added;
      });
      // In swipe mode the list grew at the front: stay on the same page.
      if (!_strip && _pager?.hasClients == true) _pager!.jumpToPage(_current);
    } catch (_) {
    } finally {
      _loadingPrev = false;
    }
  }

  // ---- position tracking and preloading ----

  double get _pageWidth => MediaQuery.sizeOf(context).width * _stripWidth;

  double _fallbackAspect() => _strip ? 2.5 : 1.42;

  double _itemHeight(_Item it, double width) =>
      it.isDivider ? 140 : snappedHeight(width, PageShapes.of(it.url, _fallbackAspect()), MediaQuery.devicePixelRatioOf(context));

  // Running totals of item heights, so finding the page on screen is a binary search.
  List<double> _afterEnds = const [];
  List<double> _beforeEnds = const [];
  int _endsVersion = -1, _endsAfter = -1, _endsBefore = -1;
  double _endsWidth = -1;

  void _refreshEnds(double width) {
    if (_endsVersion == PageShapes.version && _endsAfter == _after.length && _endsBefore == _before.length && _endsWidth == width) {
      return;
    }
    List<double> sums(List<_Item> items) {
      final out = List<double>.filled(items.length, 0);
      var y = 0.0;
      for (var i = 0; i < items.length; i++) {
        y += _itemHeight(items[i], width);
        out[i] = y;
      }
      return out;
    }

    _afterEnds = sums(_after);
    _beforeEnds = sums(_before);
    _endsVersion = PageShapes.version;
    _endsAfter = _after.length;
    _endsBefore = _before.length;
    _endsWidth = width;
  }

  static int _firstAbove(List<double> ends, double y) {
    var lo = 0, hi = ends.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (ends[mid] > y) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo;
  }

  /// Scroll offset of the top of combined item [index].
  double _offsetOf(int index, double width) {
    _refreshEnds(width);
    if (index >= _before.length) {
      final i = index - _before.length;
      return i == 0 ? 0 : _afterEnds[i - 1];
    }
    return -_beforeEnds[_before.length - 1 - index];
  }

  /// Keeps the view perfectly still when a laid-out page outside it changes height.
  void _onPageResize(double delta, double topY, bool growsUp) {
    if (!_strip || !_scroll.hasClients) return;
    if (!growsUp && topY < 0) {
      _scroll.position.correctBy(delta);
    } else if (growsUp && topY >= 0) {
      _scroll.position.correctBy(-delta);
    }
  }

  void _onStripScroll() {
    _lastScrollAt = DateTime.now();
    if (!_scroll.hasClients || _after.isEmpty) return;
    final pos = _scroll.position;
    final width = _pageWidth;
    _refreshEnds(width);
    final probe = pos.pixels + pos.viewportDimension / 2;
    int idx;
    if (probe >= 0 || _before.isEmpty) {
      idx = _before.length + _firstAbove(_afterEnds, probe).clamp(0, _after.length - 1);
    } else {
      final i = _firstAbove(_beforeEnds, -probe).clamp(0, _before.length - 1);
      idx = _before.length - 1 - i;
    }
    if (idx != _current) _arrive(idx);
    if (pos.pixels > pos.maxScrollExtent - pos.viewportDimension * 4) _loadNext();
    if (pos.pixels < pos.minScrollExtent + pos.viewportDimension) _loadPrev();
  }

  /// Swipe mode: a placeholder page after the last loaded page while the next chapter is not here
  /// yet, so a swipe always turns (and waits or retries) instead of dragging and bouncing back.
  bool get _swipeTail => !_strip && !_noNext && _lastLoaded + 1 < _chapters.length;

  void _onPageChanged(int i) {
    _arrive(i);
    final total = _all.length;
    if (i >= total - 4) _loadNext();
    if (i <= 1) _loadPrev();
  }

  /// A new page is in view: preload, and note a chapter change.
  void _arrive(int idx) {
    _current = idx;
    // Page boundaries are where hitches were felt: never do work inside the scrolling frame.
    _schedulePreload();
    _scheduleCommit();
    final all = _all;
    if (idx < all.length) {
      final c = all[idx].chapter;
      if (c != _lastChapterSeen) {
        if (_lastChapterSeen >= 0 && c > _lastChapterSeen) _markRead(_lastChapterSeen);
        _lastChapterSeen = c;
        final it = all[idx];
        _historyOpen(c, it.pageIndex, it.isDivider ? null : it.pageCount);
        _commit();
        _downloadAhead();
        _showToast(_chapters[c].displayTitle);
      }
    }
    _historyPage(idx);
    if (_controls) setState(() {});
  }

  // ---- reading history ----

  /// Starts (or continues) the history entry for chapter [c].
  void _historyOpen(int c, int page, int? pageCount) {
    final s = store.series[widget.seriesId];
    if (s == null || c < 0 || c >= _chapters.length) return;
    final ch = _chapters[c];
    // No source in _loadedFrom means a downloaded copy; credit the chapter's chosen site.
    HistoryStore.instance.open(series: s, chapter: ch, source: _loadedFrom[c] ?? ch.chosen.source, pageCount: pageCount, page: page);
  }

  void _historyPage(int idx) {
    final all = _all;
    if (idx >= all.length) return;
    final it = all[idx];
    if (it.isDivider) {
      HistoryStore.instance.finish();
    } else {
      HistoryStore.instance.page(it.pageIndex, pageCount: it.pageCount);
    }
  }

  bool _preloadQueued = false;

  void _schedulePreload() {
    if (_preloadQueued) return;
    _preloadQueued = true;
    Timer.run(() {
      _preloadQueued = false;
      if (mounted) _preload();
    });
  }

  final Set<String> _warm = {};
  bool _warming = false;

  /// Decodes pages ahead of you, one at a time, until about ten screens of strip (or eight
  /// swipe pages) are ready at full sharpness. The decode runs on the engine's own threads
  /// and the pictures sit in the (large) image cache, so a page that scrolls into view is
  /// already there: nothing lands mid-scroll.
  Future<void> _warmAhead() async {
    if (_warming) return;
    _warming = true;
    try {
      while (true) {
        if (!mounted) return;
        final all = _all;
        final width = decodeWidth(context);
        final pageW = _pageWidth;
        final budget = MediaQuery.sizeOf(context).height * 10;
        _Item? next;
        var used = 0.0;
        var count = 0;
        for (var k = 1; _current + k < all.length; k++) {
          final it = all[_current + k];
          if (it.isDivider) continue;
          if (_strip) {
            used += _itemHeight(it, pageW);
            if (used > budget) break;
          } else if (++count > 8) {
            break;
          }
          if (_warm.contains(it.url)) continue;
          next = it;
          break;
        }
        if (next == null) break;
        _warm.add(next.url);
        if (!mounted) return;
        await precacheImage(NetImage.sized(next.url, headers: next.headers, width: width), context, onError: (_, _) {});
        await Future<void>.delayed(const Duration(milliseconds: 8));
      }
    } finally {
      _warming = false;
    }
  }

  /// Learns the size of the pages ahead (download + header only) and decodes the next 3 at
  /// full sharpness. Pages behind you get their sizes too, in case you scroll back.
  void _preload() {
    final all = _all;
    final ahead = store.settings.preloadPages.clamp(2, 30) * 2;
    for (var k = 1; k <= ahead && _current + k < all.length; k++) {
      final it = all[_current + k];
      if (it.isDivider) continue;
      PageShapes.learn(it.url, headers: it.headers);
    }
    _warmAhead();
    for (var k = 1; k <= 4 && _current - k >= 0; k++) {
      final it = all[_current - k];
      if (!it.isDivider) PageShapes.learn(it.url, headers: it.headers);
    }
    // Fetch the next chapter early so it is ready when you get there.
    if (_current < all.length) {
      final it = all[_current];
      final lead = store.settings.preloadNextChapter ? (store.settings.preloadPages ~/ 2).clamp(4, 15) : 1;
      if (it.chapter == _lastLoaded && (it.isDivider || it.pageIndex >= it.pageCount - 1 - lead)) _loadNext();
    }
  }

  // ---- progress ----

  void _scheduleCommit() {
    _commitTimer?.cancel();
    _commitTimer = Timer(const Duration(seconds: 2), _commit);
  }

  /// Saves where you are (chapter, page) and marks a finished chapter read.
  void _commit() {
    _commitTimer?.cancel();
    final all = _all;
    if (all.isEmpty || _current >= all.length) return;
    final it = all[_current];
    final key = _chapters[it.chapter].key;
    final count = it.isDivider ? 1 : it.pageCount;
    final page = it.isDivider ? 0 : it.pageIndex;
    final s = store.series[widget.seriesId];
    if (s == null) return;
    final finished = it.isDivider || page >= count - 1;
    if (s.lastChapterKey == key && s.lastPageIndex == page && s.lastPageCount == count && (!finished || s.readChapters.contains(key))) {
      return;
    }
    store.mutate(widget.seriesId, (s) {
      s.lastChapterKey = key;
      s.lastPageIndex = it.isDivider ? 0 : page;
      s.lastPageCount = it.isDivider ? 1 : count;
      s.lastRead = DateTime.now();
      if (finished && s.readChapters.add(key)) store.markRead(widget.seriesId, key, true);
    });
  }

  void _markRead(int c) {
    if (c < 0 || c >= _chapters.length) return;
    final key = _chapters[c].key;
    if (store.series[widget.seriesId]?.readChapters.contains(key) == true) return;
    store.mutate(widget.seriesId, (s) => s.readChapters.add(key));
    store.markRead(widget.seriesId, key, true);
  }

  /// Keeps the next few chapters of saved manga downloaded for offline reading.
  void _downloadAhead() {
    final s = store.series[widget.seriesId];
    final n = store.settings.downloadAhead;
    if (s == null) return;
    final c = _lastChapterSeen < 0 ? widget.start : _lastChapterSeen;
    DownloadManager.instance.pruneAuto(widget.seriesId, _chapters, c);
    if (!s.inLibrary || n <= 0) return;
    final upcoming = _chapters.skip(c + 1).take(n).toList();
    if (upcoming.isNotEmpty) DownloadManager.instance.enqueue(s, upcoming, auto: true);
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    setState(() => _toast = text);
    _toastTimer = Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  // ---- actions ----

  int get _currentChapter {
    final all = _all;
    return all.isEmpty || _current >= all.length ? widget.start : all[_current].chapter;
  }

  void _setLayout(ReadingLayout l) {
    if (l == _layout) return;
    final keep = _current;
    store.mutate(widget.seriesId, (s) => s.readingLayout = l);
    setState(() {
      _layout = l;
      _zoomed = false;
      _pager?.dispose();
      _pager = PageController(initialPage: keep);
    });
    if (_strip) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_offsetOf(keep, _pageWidth));
      });
    }
  }

  /// Reopens the reader at [chapter] (Previous / Next chapter, or after switching source).
  void _reopen(int chapter, {int page = 0}) {
    _commit();
    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        opaque: true,
        pageBuilder: (_, _, _) => ReaderPage(seriesId: widget.seriesId, chapters: _chapters, start: chapter, startPage: page),
        transitionDuration: Duration.zero,
      ),
    );
  }

  // ---- game controller (single Joy-Con, Pro Controller, ...) ----

  StreamSubscription<PadEvent>? _padSub;
  Ticker? _padTicker;
  Duration _padLast = Duration.zero;
  double _padY = 0;
  (int, int) _padDir = (0, 0);

  /// Turn one page (swipe mode) or most of a screen (long strip).
  void _padTurn(bool forward) {
    if (_strip) {
      if (!_scroll.hasClients) return;
      final pos = _scroll.position;
      final step = pos.viewportDimension * 0.85 * (forward ? 1 : -1);
      _scroll.animateTo((pos.pixels + step).clamp(pos.minScrollExtent, pos.maxScrollExtent),
          duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
    } else {
      final p = _pager;
      if (p == null || !p.hasClients) return;
      p.animateToPage((_current + (forward ? 1 : -1)).clamp(0, _all.length - 1),
          duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
    }
  }

  void _onPad(PadEvent e) {
    if (!mounted) return;
    if (e.info != null) return;
    if (!e.isStick) {
      if (padForwardButtons.contains(e.name)) return _padTurn(true);
      if (padBackButtons.contains(e.name)) return _padTurn(false);
      switch (e.name) {
        case 'right':
          _padTurn(!_rtl);
        case 'left':
          _padTurn(_rtl);
        case 'menu':
          setState(() => _controls = !_controls);
      }
      return;
    }
    if (_strip) {
      // Hold the stick to scroll; speed follows how far it is pushed.
      final y = e.y.abs() < 0.15 ? 0.0 : e.y;
      _padY = y;
      final t = _padTicker!;
      if (y != 0 && !t.isActive) {
        _padLast = Duration.zero;
        t.start();
      } else if (y == 0 && t.isActive) {
        t.stop();
      }
    }
    // Flick the stick to turn a page; it must return to centre before it turns again.
    final d = stickDirection(e.x, e.y);
    if (d == _padDir) return;
    _padDir = d;
    if (_strip || d == (0, 0)) return;
    _padTurn(d.$1 != 0 ? (d.$1 > 0) != _rtl : d.$2 < 0);
  }

  void _onPadTick(Duration t) {
    final dt = _padLast == Duration.zero ? 0.016 : (t - _padLast).inMicroseconds / 1e6;
    _padLast = t;
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final v = _padY.abs() * _padY * pos.viewportDimension * 1.6; // px/s, eased
    pos.jumpTo((pos.pixels - v * dt).clamp(pos.minScrollExtent, pos.maxScrollExtent));
  }

  void _goNext() {
    final c = _currentChapter;
    if (c + 1 >= _chapters.length) return;
    _markRead(c);
    final idx = _all.indexWhere((it) => it.chapter == c + 1 && !it.isDivider);
    if (idx >= 0) {
      _jumpTo(idx);
    } else {
      _reopen(c + 1);
    }
  }

  void _goPrev() {
    final c = _currentChapter;
    if (c <= 0) return;
    final idx = _all.indexWhere((it) => it.chapter == c - 1 && !it.isDivider);
    if (idx >= 0) {
      _jumpTo(idx);
    } else {
      _reopen(c - 1);
    }
  }

  void _jumpTo(int idx) {
    if (_strip) {
      if (_scroll.hasClients) _scroll.jumpTo(_offsetOf(idx, _pageWidth));
    } else {
      _pager?.jumpToPage(idx);
    }
    _arrive(idx);
  }

  void _switchSource(SourceID src) {
    final c = _currentChapter;
    final ch = _chapters[c];
    store.prefer(src, ch.key, widget.seriesId, from: ch.chosen.source);
    final s = store.series[widget.seriesId];
    if (s == null) return;
    _chapters = SourceQuality.instance.apply(s, _chapters, store.sourceOrder(s));
    _reopen(c);
  }

  /// In swipe mode, a tap near the left or right edge turns the page; any tap hides the controls.
  void _onTapUp(TapUpDetails d) {
    if (_caughtScroll) return; // a tap that only stopped a moving scroll does nothing
    if (_controls) {
      setState(() => _controls = false);
      return;
    }
    if (_strip || _pager == null || !_pager!.hasClients) return;
    final w = MediaQuery.sizeOf(context).width;
    final x = d.globalPosition.dx / w;
    if (x > 0.22 && x < 0.78) return;
    final leftSide = x <= 0.22;
    final forward = _rtl ? leftSide : !leftSide;
    final target = (_current + (forward ? 1 : -1)).clamp(0, _all.length - 1);
    _pager!.animateToPage(target, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
  }

  /// Press-and-hold toggles the controls, but only near the centre, and never when the touch
  /// began by catching a moving scroll.
  void _onLongPress(LongPressStartDetails d) {
    if (_caughtScroll) return;
    if (!_controls) {
      final size = MediaQuery.sizeOf(context);
      final x = d.globalPosition.dx / size.width, y = d.globalPosition.dy / size.height;
      if (x < 0.22 || x > 0.78 || y < 0.2 || y > 0.8) return;
    }
    HapticFeedback.selectionClick();
    setState(() => _controls = !_controls);
  }

  // ---- UI ----

  String get _positionLabel {
    final all = _all;
    if (all.isEmpty || _current >= all.length) return '';
    final it = all[_current];
    final ch = _chapters[it.chapter];
    if (it.isDivider) return 'End of ${ch.displayTitle}';
    return '${ch.displayTitle} · Page ${it.pageIndex + 1} of ${it.pageCount}';
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_error != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Could not open this chapter.\n$_error', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () {
                  setState(() => _error = null);
                  _loadStart();
                },
                child: const Text('Retry'),
              ),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
            ],
          ),
        ),
      );
    } else if (_after.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = _strip ? _stripView() : _swipeView();
    }
    return Scaffold(
      backgroundColor: Colors.black,
      body: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _caughtScroll = DateTime.now().difference(_lastScrollAt) < const Duration(milliseconds: 150),
        child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapUp: _onTapUp,
        onLongPressStart: _onLongPress,
        child: Stack(
          children: [
            Positioned.fill(child: body),
            if (_toast != null && !_controls)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  child: Center(
                    child: Container(
                      margin: const EdgeInsets.only(top: 12),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.75), borderRadius: BorderRadius.circular(20)),
                      child: Text(_toast!, style: const TextStyle(color: Colors.white)),
                    ),
                  ),
                ),
              ),
            if (_controls) _topBar(),
            if (_controls) _bottomBar(),
          ],
        ),
        ),
      ),
    );
  }

  Widget _stripView() {
    // Always wrapped, so switching the feature on or off never rebuilds the scroll view.
    final on = store.settings.stripSideDrag;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: on
          ? (d) {
              if (!_scroll.hasClients) return;
              final pos = _scroll.position;
              final dir = store.settings.stripSideDragRight ? -1.0 : 1.0;
              final target = pos.pixels - dir * d.delta.dx * store.settings.stripSensitivity;
              pos.jumpTo(target.clamp(pos.minScrollExtent, pos.maxScrollExtent));
            }
          : null,
      onHorizontalDragEnd: on
          ? (d) {
              if (!_scroll.hasClients) return;
              final pos = _scroll.position;
              final dir = store.settings.stripSideDragRight ? 1.0 : -1.0;
              if (pos is ScrollPositionWithSingleContext) pos.goBallistic(dir * d.velocity.pixelsPerSecond.dx * store.settings.stripSensitivity);
            }
          : null,
      child: _stripScroll(),
    );
  }

  Widget _stripScroll() {
    return CustomScrollView(
      controller: _scroll,
      center: _centerKey,
      scrollCacheExtent: const ScrollCacheExtent.viewport(3),
      physics: _SensitivePhysics(sensitivity: store.settings.stripSensitivity),
      slivers: [
        SliverList(
          delegate: SliverChildBuilderDelegate((context, i) => _stripItem(_before[i], growsUp: true), childCount: _before.length),
        ),
        SliverList(
          key: _centerKey,
          delegate: SliverChildBuilderDelegate((context, i) => _stripItem(_after[i]), childCount: _after.length),
        ),
        if (_noNext) const SliverToBoxAdapter(child: _EndNote()),
        if (_nextError != null)
          SliverToBoxAdapter(
            child: _RetryNote(
              message: "Couldn't load the next chapter: $_nextError",
              onRetry: () {
                setState(() => _nextError = null);
                _loadNext();
              },
            ),
          ),
      ],
    );
  }

  Widget _stripItem(_Item it, {bool growsUp = false}) {
    if (it.isDivider) return _Divider(chapters: _chapters, index: it.chapter);
    final page = PageImage(
      growsUp: growsUp,
      onResize: _onPageResize,
      key: ValueKey(it.url),
      url: it.url,
      headers: it.headers,
      fit: BoxFit.fitWidth,
      fallbackAspect: _fallbackAspect(),
    );
    if (_stripWidth >= 1) return page;
    return Center(child: SizedBox(width: _pageWidth, child: page));
  }

  Widget _swipeView() {
    final all = _all;
    // A tiny drag-start threshold so a swipe moves the page right away.
    final mq = MediaQuery.of(context);
    return MediaQuery(
      data: mq.copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 4)),
      child: PageView.builder(
      controller: _pager,
      reverse: _rtl,
      physics: _zoomed ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
      onPageChanged: _onPageChanged,
      itemCount: all.length + (_swipeTail ? 1 : 0),
      itemBuilder: (context, i) {
        if (i >= all.length) {
          return Center(
            child: _nextError != null
                ? _RetryNote(message: _nextError!, onRetry: () {
                    setState(() => _nextError = null);
                    _loadNext();
                  })
                : const CircularProgressIndicator(),
          );
        }
        final it = all[i];
        if (it.isDivider) return Center(child: _Divider(chapters: _chapters, index: it.chapter));
        return _ZoomPage(
          key: ValueKey(it.url),
          onZoomChanged: (z) {
            if (z != _zoomed) setState(() => _zoomed = z);
          },
          child: PageImage(url: it.url, headers: it.headers, fit: BoxFit.contain),
        );
      },
    ));
  }

  Widget _topBar() {
    final c = _currentChapter;
    final ch = _chapters[c];
    final from = _loadedFrom[c];
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: Container(
        color: Colors.black.withValues(alpha: 0.85),
        child: SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              children: [
                IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_series?.title ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(ch.displayTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Colors.white70)),
                    ],
                  ),
                ),
                if (ch.sources.length > 1 || from != null)
                  PopupMenuButton<SourceID>(
                    tooltip: 'Read from',
                    onSelected: _switchSource,
                    itemBuilder: (_) => [
                      for (final src in ch.sources)
                        CheckedPopupMenuItem(value: src, checked: src == (from ?? ch.chosen.source), child: Text(SourceRegistry.name(src))),
                    ],
                    child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: SourceBadge(from ?? ch.chosen.source)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _bottomBar() {
    final c = _currentChapter;
    final prev = _chapterButton('Previous', c > 0, _goPrev, pointsLeft: !_rtl);
    final next = _chapterButton('Next', c + 1 < _chapters.length, _goNext, pointsLeft: _rtl);
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        color: Colors.black.withValues(alpha: 0.85),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_positionLabel, textAlign: TextAlign.center),
              _progressBar(),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SegmentedButton<ReadingLayout>(
                    segments: const [
                      ButtonSegment(value: ReadingLayout.paged, icon: Icon(Icons.auto_stories_outlined), label: Text('Swipe')),
                      ButtonSegment(value: ReadingLayout.vertical, icon: Icon(Icons.swap_vert), label: Text('Scroll')),
                    ],
                    selected: {_layout},
                    onSelectionChanged: (v) => _setLayout(v.first),
                  ),
                  if (!_strip)
                    OutlinedButton.icon(
                      onPressed: () {
                        store.settings.pageDirection = _rtl ? PageDirection.ltr : PageDirection.rtl;
                        store.settingsChanged();
                        setState(() {});
                      },
                      icon: Icon(_rtl ? Icons.arrow_back : Icons.arrow_forward),
                      label: Text(store.settings.pageDirection.label),
                    ),
                ],
              ),
              if (_strip)
                Row(
                  children: [
                    const Text('Width', style: TextStyle(fontSize: 12)),
                    Expanded(
                      child: Slider(
                        value: _stripWidth,
                        min: 0.4,
                        max: 1.0,
                        divisions: 12,
                        onChanged: (w) {
                          // Keep the same page in view when the width (and so every height) changes.
                          final keep = _current;
                          store.mutate(widget.seriesId, (s) => s.stripWidth = (w * 20).round() / 20);
                          setState(() {});
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            if (_scroll.hasClients) _scroll.jumpTo(_offsetOf(keep, _pageWidth));
                          });
                        },
                      ),
                    ),
                    Text('${(_stripWidth * 100).round()}%', style: const TextStyle(fontSize: 12)),
                  ],
                ),
              if (_strip)
                Row(
                  children: [
                    const Text('Speed', style: TextStyle(fontSize: 12)),
                    Expanded(
                      child: Slider(
                        value: store.settings.stripSensitivity,
                        min: 1.0,
                        max: 4.0,
                        divisions: 30,
                        onChanged: (v) {
                          store.settings.stripSensitivity = (v * 10).round() / 10;
                          store.settingsChanged();
                          setState(() {});
                        },
                      ),
                    ),
                    Text('${store.settings.stripSensitivity.toStringAsFixed(1)}x', style: const TextStyle(fontSize: 12)),
                  ],
                ),
              if (_strip)
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Drag sideways to scroll', style: TextStyle(fontSize: 13)),
                  value: store.settings.stripSideDrag,
                  onChanged: (v) {
                    store.settings.stripSideDrag = v;
                    store.settingsChanged();
                    setState(() {});
                  },
                ),
              if (_strip && store.settings.stripSideDrag)
                Align(
                  alignment: Alignment.centerRight,
                  child: SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('Left = forward')),
                      ButtonSegment(value: true, label: Text('Right = forward')),
                    ],
                    selected: {store.settings.stripSideDragRight},
                    onSelectionChanged: (v) {
                      store.settings.stripSideDragRight = v.first;
                      store.settingsChanged();
                      setState(() {});
                    },
                  ),
                ),
              Builder(
                builder: (context) {
                  final c = _currentChapter;
                  final pages = [
                    for (final it in _all)
                      if (it.chapter == c && !it.isDivider) it.page!,
                  ];
                  if (pages.isEmpty) return const SizedBox.shrink();
                  final on = PageEnhance.isOn(pages.first.url);
                  return SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Boost contrast (this chapter)', style: TextStyle(fontSize: 13)),
                    subtitle: Text(PageEnhance.statusFor(pages.first.url), style: const TextStyle(fontSize: 11)),
                    value: on,
                    onChanged: (v) async {
                      await PageEnhance.setOn(pages, v);
                      if (mounted) setState(() {});
                    },
                  );
                },
              ),
              const SizedBox(height: 6),
              // Previous and Next sit on the side that matches the swipe direction.
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: _rtl && !_strip ? [next, prev] : [prev, next],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Chapter progress: drag or tap to jump to any page of the chapter you are in.
  Widget _progressBar() {
    final all = _all;
    if (all.isEmpty || _current >= all.length) return const SizedBox.shrink();
    final c = _currentChapter;
    final pages = <int>[]; // combined-list index of each page of this chapter, in order
    for (var i = 0; i < all.length; i++) {
      if (all[i].chapter == c && !all[i].isDivider) pages.add(i);
    }
    if (pages.length < 2) return const SizedBox.shrink();
    final cur = all[_current];
    final pos = cur.isDivider ? (cur.chapter == c ? pages.length - 1 : 0) : cur.pageIndex.clamp(0, pages.length - 1);
    final slider = Row(
      children: [
        Text('${pos + 1}', style: const TextStyle(fontSize: 12)),
        Expanded(
          child: Slider(
            value: pos.toDouble(),
            min: 0,
            max: (pages.length - 1).toDouble(),
            divisions: pages.length - 1,
            onChanged: (v) {
              final target = pages[v.round().clamp(0, pages.length - 1)];
              if (target != _current) {
                _jumpTo(target);
                setState(() {});
              }
            },
          ),
        ),
        Text('${pages.length}', style: const TextStyle(fontSize: 12)),
      ],
    );
    // Right-to-left swiping runs the bar from right to left too.
    return !_strip && _rtl ? Directionality(textDirection: TextDirection.rtl, child: slider) : slider;
  }

  Widget _chapterButton(String label, bool enabled, VoidCallback onTap, {required bool pointsLeft}) {
    final icon = Icon(pointsLeft ? Icons.keyboard_double_arrow_left : Icons.keyboard_double_arrow_right);
    return TextButton(
      onPressed: enabled ? onTap : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: pointsLeft ? [icon, const SizedBox(width: 4), Text(label)] : [Text(label), const SizedBox(width: 4), icon],
      ),
    );
  }
}

/// Pinch and double-tap zoom for one page in swipe mode.
class _ZoomPage extends StatefulWidget {
  const _ZoomPage({super.key, required this.child, required this.onZoomChanged});
  final Widget child;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomPage> createState() => _ZoomPageState();
}

class _ZoomPageState extends State<_ZoomPage> with SingleTickerProviderStateMixin {
  final _ctrl = TransformationController();
  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 220));
  Animation<Matrix4>? _tween;
  Offset _tapAt = Offset.zero;
  Size _size = Size.zero;
  double _startScale = 1;
  Offset _startFocal = Offset.zero;
  Offset _startTrans = Offset.zero;

  bool get _zoomed => _ctrl.value.getMaxScaleOnAxis() > 1.01;

  @override
  void initState() {
    super.initState();
    _anim.addListener(() => _ctrl.value = _tween!.value);
    _ctrl.addListener(() => widget.onZoomChanged(_zoomed));
  }

  @override
  void dispose() {
    _anim.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  void _doubleTap() {
    const scale = 2.5;
    final target = _zoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(-_tapAt.dx * (scale - 1), -_tapAt.dy * (scale - 1), 0, 1)
            ..scaleByDouble(scale, scale, 1, 1));
    _tween = Matrix4Tween(begin: _ctrl.value, end: target).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic));
    _anim.forward(from: 0);
  }

  void _scaleStart(ScaleStartDetails d) {
    _anim.stop();
    final m = _ctrl.value;
    _startScale = m.getMaxScaleOnAxis();
    _startTrans = Offset(m.storage[12], m.storage[13]);
    _startFocal = d.localFocalPoint;
  }

  void _scaleUpdate(ScaleUpdateDetails d) {
    final s = (_startScale * d.scale).clamp(1.0, 5.0);
    final content = (_startFocal - _startTrans) / _startScale;
    var t = d.localFocalPoint - content * s;
    t = Offset(t.dx.clamp(_size.width * (1 - s), 0.0), t.dy.clamp(_size.height * (1 - s), 0.0));
    _ctrl.value = Matrix4.identity()
      ..translateByDouble(t.dx, t.dy, 0, 1)
      ..scaleByDouble(s, s, 1, 1);
  }

  @override
  Widget build(BuildContext context) {
    // Our own pinch/pan recogniser instead of InteractiveViewer: a one-finger drag is left to the
    // page swiper unless the page is already zoomed, so no swipe is stolen or dropped.
    return RawGestureDetector(
      gestures: {
        _PinchRecognizer: GestureRecognizerFactoryWithHandlers<_PinchRecognizer>(
          () => _PinchRecognizer(() => _zoomed),
          (r) => r
            ..onStart = _scaleStart
            ..onUpdate = _scaleUpdate,
        ),
        DoubleTapGestureRecognizer: GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
          DoubleTapGestureRecognizer.new,
          (r) => r
            ..onDoubleTapDown = ((d) => _tapAt = d.localPosition)
            ..onDoubleTap = _doubleTap,
        ),
      },
      child: LayoutBuilder(
        builder: (context, c) {
          _size = c.biggest;
          return ClipRect(
            child: ValueListenableBuilder<Matrix4>(
              valueListenable: _ctrl,
              builder: (context, m, child) => Transform(transform: m, child: child),
              child: SizedBox.expand(child: widget.child),
            ),
          );
        },
      ),
    );
  }
}

/// Scale recogniser that ignores single-finger drags unless the page is zoomed.
class _PinchRecognizer extends ScaleGestureRecognizer {
  _PinchRecognizer(this.isZoomed);
  final bool Function() isZoomed;
  int _down = 0;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _down++;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _down = (_down - 1).clamp(0, 99);
    } else if (event is PointerMoveEvent && _down < 2 && !isZoomed()) {
      return;
    }
    super.handleEvent(event);
  }
}

class _Divider extends StatelessWidget {
  const _Divider({required this.chapters, required this.index});
  final List<MergedChapter> chapters;
  final int index;

  @override
  Widget build(BuildContext context) {
    final next = index + 1 < chapters.length ? chapters[index + 1] : null;
    return SizedBox(
      height: 140,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Finished ${chapters[index].displayTitle}', style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 6),
            Text(next == null ? 'No more chapters' : 'Next: ${next.displayTitle}', style: const TextStyle(fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

class _EndNote extends StatelessWidget {
  const _EndNote();
  @override
  Widget build(BuildContext context) => const SizedBox(height: 200, child: Center(child: Text("You're all caught up")));
}

class _RetryNote extends StatelessWidget {
  const _RetryNote({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(24),
    child: Column(children: [Text(message, textAlign: TextAlign.center), TextButton(onPressed: onRetry, child: const Text('Retry'))]),
  );
}

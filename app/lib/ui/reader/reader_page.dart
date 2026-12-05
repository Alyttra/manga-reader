import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/net_image.dart';
import '../../sources/mangadex.dart';
import '../perf_badge.dart';
import 'page_image.dart';

enum ReadMode { strip, swipe }

/// Swipe direction is one global setting (the person flips it often), never per title.
class ReaderSettings {
  static bool rightToLeft = true;
  static bool showPerf = true;
}

/// One entry in the reader: a page, or the divider between two chapters.
class _Item {
  _Item.page(this.chapter, this.url, this.pageIndex, this.pageCount) : isDivider = false;
  _Item.divider(this.chapter) : url = null, pageIndex = 0, pageCount = 0, isDivider = true;

  final int chapter; // index into the chapter list
  final String? url;
  final int pageIndex;
  final int pageCount;
  final bool isDivider;
}

class ReaderPage extends StatefulWidget {
  const ReaderPage({super.key, required this.manga, required this.chapters, required this.start});

  final MdManga manga;
  final List<MdChapter> chapters;
  final int start;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> {
  late ReadMode _mode = widget.manga.longStrip ? ReadMode.strip : ReadMode.swipe;
  bool _controls = false;

  // Items before the starting chapter grow upward (strip mode) so adding a previous
  // chapter never shifts what you are looking at. _before[0] is the item just above.
  final List<_Item> _before = [];
  final List<_Item> _after = [];
  late int _firstLoaded = widget.start;
  late int _lastLoaded = widget.start;
  bool _loadingNext = false, _loadingPrev = false;
  bool _noNext = false, _noPrev = false;
  String? _error;

  final _scroll = ScrollController();
  PageController? _pager;
  final _centerKey = UniqueKey();
  int _current = 0; // index into the combined list (before reversed + after)
  bool _zoomed = false;

  Map<String, String> get _headers => MangaDex.headers;

  List<_Item> get _all => [..._before.reversed, ..._after];

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _scroll.addListener(_onStripScroll);
    PageShapes.listeners.add(_onShapeChanged);
    _loadStart();
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    PageShapes.listeners.remove(_onShapeChanged);
    _scroll.dispose();
    _pager?.dispose();
    super.dispose();
  }

  Future<List<_Item>> _fetch(int chapter) async {
    final urls = await MangaDex.pages(widget.chapters[chapter].id);
    return [for (var i = 0; i < urls.length; i++) _Item.page(chapter, urls[i], i, urls.length)];
  }

  Future<void> _loadStart() async {
    try {
      final items = await _fetch(widget.start);
      if (!mounted) return;
      setState(() {
        _after.addAll(items);
        _after.add(_Item.divider(widget.start));
        _pager = PageController();
      });
      _preload();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _loadNext() async {
    if (_loadingNext || _noNext) return;
    final next = _lastLoaded + 1;
    if (next >= widget.chapters.length) {
      setState(() => _noNext = true);
      return;
    }
    _loadingNext = true;
    try {
      final items = await _fetch(next);
      if (!mounted) return;
      setState(() {
        _after.addAll(items);
        _after.add(_Item.divider(next));
        _lastLoaded = next;
      });
    } catch (_) {
      // Leave it; the divider offers a retry by scrolling again.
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
      final added = items.length + 1;
      setState(() {
        _before.add(_Item.divider(prev));
        _before.addAll(items.reversed);
        _firstLoaded = prev;
        _current += added;
      });
      // In swipe mode the list grew at the front: stay on the same page.
      if (_mode == ReadMode.swipe && _pager?.hasClients == true) {
        _pager!.jumpToPage(_current);
      }
    } catch (_) {
    } finally {
      _loadingPrev = false;
    }
  }

  // ---- position tracking and preloading ----

  double get _fallbackAspect => widget.manga.longStrip ? 2.5 : 1.42;

  double _itemHeight(_Item it, double width) => it.isDivider
      ? 140
      : snappedHeight(width, PageShapes.of(it.url!, _fallbackAspect), MediaQuery.devicePixelRatioOf(context));

  // Running totals of item heights, so finding the page on screen is a quick binary
  // search instead of re-adding every page on each scroll tick. Rebuilt only when
  // pages are added or a page's real shape becomes known.
  List<double> _afterEnds = const [];
  List<double> _beforeEnds = const [];
  int _endsVersion = -1, _endsAfter = -1, _endsBefore = -1;
  double _endsWidth = -1;

  void _refreshEnds(double width) {
    if (_endsVersion == PageShapes.version &&
        _endsAfter == _after.length &&
        _endsBefore == _before.length &&
        _endsWidth == width) {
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

  /// First index whose running total is greater than [y].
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

  /// Keeps the view perfectly still when a page outside it changes height (its real size
  /// became known after a placeholder was shown). Without this, everything below that page
  /// would shift, which reads as a jump while scrolling.
  void _onShapeChanged(String url, double? old, double now) {
    if (_mode != ReadMode.strip || !_scroll.hasClients || !mounted) return;
    final width = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final delta = snappedHeight(width, now, dpr) - snappedHeight(width, old ?? _fallbackAspect, dpr);
    if (delta == 0) return;
    final pixels = _scroll.position.pixels;
    // _afterEnds/_beforeEnds still hold the positions from before this change.
    _applyShapeCorrection(url, delta, pixels);
    // Bring the cached positions up to date with this change.
    _refreshEnds(width);
  }

  void _applyShapeCorrection(String url, double delta, double pixels) {
    final ai = _after.indexWhere((it) => it.url == url);
    if (ai >= 0) {
      final top = ai == 0 ? 0.0 : (ai - 1 < _afterEnds.length ? _afterEnds[ai - 1] : double.infinity);
      if (top < pixels) _scroll.position.correctBy(delta);
      return;
    }
    final bi = _before.indexWhere((it) => it.url == url);
    if (bi >= 0) {
      // Earlier chapters grow upward from the start point.
      final top = bi < _beforeEnds.length ? -_beforeEnds[bi] : double.negativeInfinity;
      if (top >= pixels) _scroll.position.correctBy(-delta);
    }
  }

  void _onStripScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final width = MediaQuery.sizeOf(context).width;
    _refreshEnds(width);
    // Offset 0 is the top of the starting chapter; negative offsets are previous chapters.
    final probe = pos.pixels + pos.viewportDimension / 2;
    int idx;
    if (probe >= 0 || _before.isEmpty) {
      idx = _before.length + _firstAbove(_afterEnds, probe).clamp(0, _after.length - 1);
    } else {
      final i = _firstAbove(_beforeEnds, -probe).clamp(0, _before.length - 1);
      idx = _before.length - 1 - i;
    }
    if (idx != _current) {
      _current = idx;
      // Page boundaries are where hitches were felt: never do the preload work inside
      // the frame that is scrolling. Run it right after that frame is drawn instead.
      _schedulePreload();
      if (_controls) setState(() {});
    }
    if (pos.pixels > pos.maxScrollExtent - pos.viewportDimension * 4) _loadNext();
    if (pos.pixels < pos.minScrollExtent + pos.viewportDimension) _loadPrev();
  }

  void _onPageChanged(int i) {
    _current = i;
    _schedulePreload();
    final total = _before.length + _after.length;
    if (i >= total - 4) _loadNext();
    if (i <= 1) _loadPrev();
    if (_controls) setState(() {});
  }

  /// Learns the size of the next 12 pages (download + header only) and decodes the next
  /// 3 at full sharpness before you reach them. Pages behind you get their sizes too, in
  /// case you scroll back.
  bool _preloadQueued = false;

  void _schedulePreload() {
    if (_preloadQueued) return;
    _preloadQueued = true;
    Timer.run(() {
      _preloadQueued = false;
      if (mounted) _preload();
    });
  }

  void _preload() {
    final all = _all;
    final width = decodeWidth(context);
    for (var k = 1; k <= 12 && _current + k < all.length; k++) {
      final it = all[_current + k];
      if (it.url == null) continue;
      PageShapes.learn(it.url!, headers: _headers);
      if (k <= 3) {
        precacheImage(
          NetImage.sized(it.url!, headers: _headers, width: width),
          context,
          onError: (_, _) {},
        );
      }
    }
    for (var k = 1; k <= 3 && _current - k >= 0; k++) {
      final it = all[_current - k];
      if (it.url != null) PageShapes.learn(it.url!, headers: _headers);
    }
  }

  // ---- UI ----

  String get _positionLabel {
    final all = _all;
    if (all.isEmpty || _current >= all.length) return '';
    final it = all[_current];
    final ch = widget.chapters[it.chapter];
    if (it.isDivider) return 'End of ${ch.label}';
    return '${ch.label} · Page ${it.pageIndex + 1} of ${it.pageCount}';
  }

  void _switchMode() {
    final keep = _current;
    setState(() {
      _mode = _mode == ReadMode.strip ? ReadMode.swipe : ReadMode.strip;
      _zoomed = false;
      _pager?.dispose();
      _pager = PageController(initialPage: keep);
    });
    if (_mode == ReadMode.strip) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scroll.hasClients) return;
        _scroll.jumpTo(_offsetOf(keep, MediaQuery.sizeOf(context).width));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_error != null) {
      body = Center(child: Text('Could not open this chapter.\n$_error', textAlign: TextAlign.center));
    } else if (_after.isEmpty) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      body = _mode == ReadMode.strip ? _strip() : _swipe();
    }
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: () {
          HapticFeedback.selectionClick();
          setState(() => _controls = !_controls);
        },
        child: Stack(
          children: [
            Positioned.fill(child: body),
            if (_controls) _topBar(),
            if (_controls) _bottomBar(),
            if (ReaderSettings.showPerf)
              Positioned(
                top: _controls ? 64 : 8,
                left: 0,
                right: 0,
                child: const SafeArea(bottom: false, child: Center(child: PerfBadge())),
              ),
          ],
        ),
      ),
    );
  }

  Widget _strip() {
    // Builds only the pages near the screen; ~3 screens ahead are laid out and decoded early.
    return CustomScrollView(
      controller: _scroll,
      center: _centerKey,
      scrollCacheExtent: const ScrollCacheExtent.viewport(3),
      physics: const BouncingScrollPhysics(),
      slivers: [
        SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, i) => _stripItem(_before[i]),
            childCount: _before.length,
          ),
        ),
        SliverList(
          key: _centerKey,
          delegate: SliverChildBuilderDelegate(
            (context, i) => _stripItem(_after[i]),
            childCount: _after.length,
          ),
        ),
        if (_noNext) const SliverToBoxAdapter(child: _EndNote()),
      ],
    );
  }

  Widget _stripItem(_Item it) {
    if (it.isDivider) return _Divider(chapters: widget.chapters, index: it.chapter);
    return PageImage(
      key: ValueKey(it.url),
      url: it.url!,
      headers: _headers,
      fit: BoxFit.fitWidth,
      fallbackAspect: widget.manga.longStrip ? 2.5 : 1.42,
    );
  }

  Widget _swipe() {
    final all = _all;
    return PageView.builder(
      controller: _pager,
      reverse: ReaderSettings.rightToLeft,
      physics: _zoomed ? const NeverScrollableScrollPhysics() : const PageScrollPhysics(),
      onPageChanged: _onPageChanged,
      itemCount: all.length,
      itemBuilder: (context, i) {
        final it = all[i];
        if (it.isDivider) {
          return Center(
            child: _Divider(chapters: widget.chapters, index: it.chapter),
          );
        }
        return _ZoomPage(
          key: ValueKey(it.url),
          onZoomChanged: (z) {
            if (z != _zoomed) setState(() => _zoomed = z);
          },
          child: PageImage(url: it.url!, headers: _headers, fit: BoxFit.contain),
        );
      },
    );
  }

  Widget _topBar() {
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: Container(
        color: Colors.black.withValues(alpha: 0.82),
        child: SafeArea(
          bottom: false,
          child: Row(
            children: [
              IconButton(icon: const Icon(Icons.arrow_back), onPressed: () => Navigator.pop(context)),
              Expanded(
                child: Text(
                  widget.manga.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton.icon(
                onPressed: _switchMode,
                icon: Icon(_mode == ReadMode.strip ? Icons.swap_vert : Icons.swap_horiz),
                label: Text(_mode == ReadMode.strip ? 'Scroll' : 'Swipe'),
              ),
              if (_mode == ReadMode.swipe)
                TextButton(
                  onPressed: () => setState(() => ReaderSettings.rightToLeft = !ReaderSettings.rightToLeft),
                  child: Text(ReaderSettings.rightToLeft ? 'Right to left' : 'Left to right'),
                ),
              if (_mode == ReadMode.strip)
                IconButton(
                  tooltip: 'Run speed test',
                  icon: const Icon(Icons.play_circle_outline),
                  onPressed: () {
                    setState(() {
                      _controls = false;
                      ReaderSettings.showPerf = true;
                    });
                    runSpeedTest(context, _scroll);
                  },
                ),
              IconButton(
                tooltip: 'Smoothness meter',
                icon: Icon(
                  ReaderSettings.showPerf ? Icons.speed : Icons.speed_outlined,
                  color: ReaderSettings.showPerf ? Colors.lightGreenAccent : null,
                ),
                onPressed: () => setState(() => ReaderSettings.showPerf = !ReaderSettings.showPerf),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _bottomBar() {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        color: Colors.black.withValues(alpha: 0.82),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: SafeArea(top: false, child: Text(_positionLabel, textAlign: TextAlign.center)),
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
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Animation<Matrix4>? _tween;
  Offset _tapAt = Offset.zero;

  @override
  void initState() {
    super.initState();
    _anim.addListener(() => _ctrl.value = _tween!.value);
    _ctrl.addListener(() => widget.onZoomChanged(_ctrl.value.getMaxScaleOnAxis() > 1.01));
  }

  @override
  void dispose() {
    _anim.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  void _doubleTap() {
    final zoomed = _ctrl.value.getMaxScaleOnAxis() > 1.01;
    const scale = 2.5;
    final target = zoomed
        ? Matrix4.identity()
        : (Matrix4.identity()
            ..translateByDouble(-_tapAt.dx * (scale - 1), -_tapAt.dy * (scale - 1), 0, 1)
            ..scaleByDouble(scale, scale, 1, 1));
    _tween = Matrix4Tween(
      begin: _ctrl.value,
      end: target,
    ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic));
    _anim.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (d) => _tapAt = d.localPosition,
      onDoubleTap: _doubleTap,
      child: InteractiveViewer(
        transformationController: _ctrl,
        minScale: 1,
        maxScale: 5,
        child: SizedBox.expand(child: widget.child),
      ),
    );
  }
}

class _Divider extends StatelessWidget {
  const _Divider({required this.chapters, required this.index});
  final List<MdChapter> chapters;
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
            Text('Finished ${chapters[index].label}', style: const TextStyle(color: Colors.white70)),
            const SizedBox(height: 6),
            Text(
              next == null ? 'No more chapters' : 'Next: ${next.label}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

class _EndNote extends StatelessWidget {
  const _EndNote();
  @override
  Widget build(BuildContext context) =>
      const SizedBox(height: 200, child: Center(child: Text("You're all caught up")));
}

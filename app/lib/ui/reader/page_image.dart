import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../core/image_store.dart';

import '../../core/net_image.dart';
import '../../services/library_store.dart';
import 'page_enhance.dart';

/// Remembers each page's shape (height / width) so a page keeps its size when it scrolls
/// away and back, and nothing above you jumps.
class PageShapes {
  static final Map<String, double> _aspect = {};
  static final Set<String> _learning = {};

  /// Bumped whenever a shape changes, so cached page positions know to refresh.
  static int version = 0;

  /// Called with (url, old shape or null, new shape) whenever a page's shape changes,
  /// so the reader can keep what you are looking at perfectly still.
  static final List<void Function(String url, double? old, double now)> listeners = [];

  static double? known(String url) => _aspect[url];
  static double of(String url, double fallback) => _aspect[url] ?? fallback;

  static void set(String url, double aspect) {
    final old = _aspect[url];
    if (old == aspect) return;
    _aspect[url] = aspect;
    version++;
    for (final l in List.of(listeners)) {
      l(url, old, aspect);
    }
  }

  /// Downloads [url] (if needed) and reads only its header to learn its size, without
  /// decoding the picture. Pages ahead get their real height long before you reach them,
  /// so nothing resizes on screen.
  static Future<void> learn(String url, {Map<String, String>? headers}) async {
    if (_aspect.containsKey(url) || !_learning.add(url)) return;
    try {
      final path = await ImageStore.instance.file(url, headers: headers);
      final buffer = await ui.ImmutableBuffer.fromFilePath(path);
      final desc = await ui.ImageDescriptor.encoded(buffer);
      if (desc.width > 0) set(url, desc.height / desc.width);
      desc.dispose();
      buffer.dispose();
    } catch (_) {
      // The page itself will show the error and a retry button.
    } finally {
      _learning.remove(url);
    }
  }
}

/// Page height for [width] and shape [aspect], rounded to whole physical pixels.
double snappedHeight(double width, double aspect, double dpr) => (width * aspect * dpr).roundToDouble() / dpr;

/// Decode width in physical pixels for the current screen, rounded so the cached
/// decode can be reused between the strip and swipe modes.
int decodeWidth(BuildContext context) {
  final mq = MediaQuery.of(context);
  final px = mq.size.width * mq.devicePixelRatio;
  return ((px / 64).ceil() * 64).clamp(256, 4096);
}

/// One manga page. Downloads through the disk cache, decodes at screen size, and paints
/// with [RawImage] so nothing is re-decoded while scrolling.
class PageImage extends StatefulWidget {
  const PageImage({
    super.key,
    required this.url,
    required this.headers,
    required this.fit,
    this.fallbackAspect = 1.42,
    this.growsUp = false,
    this.onResize,
  });

  /// True for pages of earlier chapters, which are laid out upward from the start point.
  final bool growsUp;

  /// Called when this page, while on screen or laid out near it, changes height by
  /// `delta`, with the page's current top edge (`topY`, screen coordinates).
  final void Function(double delta, double topY, bool growsUp)? onResize;

  final String url;
  final Map<String, String>? headers;
  final BoxFit fit;
  final double fallbackAspect;

  @override
  State<PageImage> createState() => _PageImageState();
}

class _PageImageState extends State<PageImage> {
  ImageStream? _stream;
  ImageInfo? _info;
  Object? _error;
  late final ImageStreamListener _listener = ImageStreamListener(_onImage, onError: _onError);

  @override
  void initState() {
    super.initState();
    PageShapes.listeners.add(_onShape);
    PageEnhance.changes.addListener(_onEnhance);
  }

  void _onEnhance() {
    if (mounted) setState(() {});
  }

  // When this page's real size becomes known, resize it right away and tell the reader
  // where it sits, so the reader can keep the view still in the same frame. Only pages
  // that are actually laid out report: pages far away are placed by the list itself when
  // they come back, which never moves what you are looking at.
  void _onShape(String url, double? old, double now) {
    if (url != widget.url || !mounted) return;
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize && box.attached && widget.fit == BoxFit.fitWidth) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final w = box.size.width;
      final delta = snappedHeight(w, now, dpr) - box.size.height;
      if (delta != 0) widget.onResize?.call(delta, box.localToGlobal(Offset.zero).dy, widget.growsUp);
    }
    setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(PageImage old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _resolve();
  }

  void _resolve() {
    final provider = NetImage.sized(widget.url, headers: widget.headers, width: decodeWidth(context));
    final stream = provider.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  void _onImage(ImageInfo info, bool sync) {
    final w = info.image.width, h = info.image.height;
    // The header-read shape is exact; only fall back to the decoded size if it is unknown.
    if (w > 0 && PageShapes.known(widget.url) == null) PageShapes.set(widget.url, h / w);
    if (!mounted) {
      info.dispose();
      return;
    }
    setState(() {
      _info?.dispose();
      _info = info;
      _error = null;
    });
  }

  void _onError(Object error, StackTrace? _) {
    if (mounted) setState(() => _error = error);
  }

  void _retry() {
    _stream?.removeListener(_listener);
    _stream = null;
    // Drop the failed attempt from Flutter's cache so the retry really reloads.
    NetImage.sized(widget.url, headers: widget.headers, width: decodeWidth(context)).evict();
    setState(() => _error = null);
    _resolve();
  }

  @override
  void dispose() {
    PageShapes.listeners.remove(_onShape);
    PageEnhance.changes.removeListener(_onEnhance);
    _stream?.removeListener(_listener);
    _info?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final aspect = PageShapes.of(widget.url, widget.fallbackAspect);
    final info = _info;
    final filter = (LibraryStore.instance.settings.enhanceFaded || PageEnhance.isForced(widget.url)) ? PageEnhance.filterFor(widget.url) : null;
    Widget tint(Widget image) {
      if (filter == null) return image;
      // The first filter is the innermost, so it is applied to the picture first.
      for (final f in filter) {
        image = ColorFiltered(colorFilter: f, child: image);
      }
      return image;
    }
    if (info == null) {
      return LayoutBuilder(
        builder: (context, c) {
          final w = c.maxWidth.isFinite ? c.maxWidth : MediaQuery.sizeOf(context).width;
          final dpr = MediaQuery.devicePixelRatioOf(context);
          final h = widget.fit == BoxFit.fitWidth
              ? snappedHeight(w, aspect, dpr)
              : (c.maxHeight.isFinite ? c.maxHeight : w * aspect);
          return SizedBox(
            width: w,
            height: h,
            child: Center(
              child: _error == null
                  ? const SizedBox(width: 28, height: 28, child: CircularProgressIndicator(strokeWidth: 2.5))
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'Page failed to load',
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.8)),
                        ),
                        const SizedBox(height: 8),
                        FilledButton.tonal(onPressed: _retry, child: const Text('Retry')),
                      ],
                    ),
            ),
          );
        },
      );
    }
    if (widget.fit == BoxFit.fitWidth) {
      return _SnappedHeight(
        aspect: aspect,
        child: tint(RawImage(image: info.image, fit: BoxFit.fill, filterQuality: FilterQuality.medium)),
      );
    }
    return tint(RawImage(image: info.image, fit: widget.fit, filterQuality: FilterQuality.medium));
  }
}

/// Gives a page a height of whole physical pixels (width x shape, rounded), so the seam
/// between two pages always falls exactly on a pixel row: no faint lines or shimmer at
/// page boundaries while scrolling.
class _SnappedHeight extends StatelessWidget {
  const _SnappedHeight({required this.aspect, required this.child});
  final double aspect;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        final h = snappedHeight(w, aspect, dpr);
        return SizedBox(width: w, height: h, child: child);
      },
    );
  }
}

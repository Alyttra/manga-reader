import 'package:material_ui/material_ui.dart';

import '../../core/net_image.dart';

/// Remembers each page's shape (height / width) so a page keeps its size when it scrolls
/// away and back, and nothing above you jumps.
class PageShapes {
  static final Map<String, double> _aspect = {};
  static double of(String url, double fallback) => _aspect[url] ?? fallback;
  static void set(String url, double aspect) => _aspect[url] = aspect;
}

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
  });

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
    if (w > 0) PageShapes.set(widget.url, h / w);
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
    _stream?.removeListener(_listener);
    _info?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final aspect = PageShapes.of(widget.url, widget.fallbackAspect);
    final info = _info;
    if (info == null) {
      return LayoutBuilder(
        builder: (context, c) {
          final w = c.maxWidth.isFinite ? c.maxWidth : MediaQuery.sizeOf(context).width;
          final h = widget.fit == BoxFit.fitWidth
              ? w * aspect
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
      return AspectRatio(
        aspectRatio: 1 / aspect,
        child: RawImage(image: info.image, fit: BoxFit.fill, filterQuality: FilterQuality.medium),
      );
    }
    return RawImage(image: info.image, fit: widget.fit, filterQuality: FilterQuality.medium);
  }
}

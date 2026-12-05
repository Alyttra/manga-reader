import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'image_store.dart';

/// An image loaded through [ImageStore] (disk cache + limited parallel downloads).
///
/// Wrap it in [ResizeImage] (see [NetImage.sized]) so big pages are decoded at screen size,
/// off the main thread, instead of at their full size.
@immutable
class NetImage extends ImageProvider<NetImage> {
  const NetImage(this.url, {this.headers});

  final String url;
  final Map<String, String>? headers;

  /// Decodes at most [width] physical pixels wide, keeping the aspect ratio.
  static ImageProvider sized(String url, {Map<String, String>? headers, required int width}) => ResizeImage(
    NetImage(url, headers: headers),
    width: width,
    policy: ResizeImagePolicy.fit,
  );

  @override
  Future<NetImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(NetImage key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(codec: _load(key, decode), scale: 1.0, debugLabel: key.url);
  }

  Future<ui.Codec> _load(NetImage key, ImageDecoderCallback decode) async {
    final data = await ImageStore.instance.bytes(key.url, headers: key.headers);
    final buffer = await ui.ImmutableBuffer.fromUint8List(data);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) => other is NetImage && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

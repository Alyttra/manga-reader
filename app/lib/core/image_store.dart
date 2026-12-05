import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'net.dart';

/// Downloads images once, keeps them on disk, and hands back their bytes.
///
/// Network fetches run a few at a time so the page you are about to see is never stuck
/// behind a long queue; requests for the same URL share one download.
class ImageStore {
  ImageStore._();
  static final ImageStore instance = ImageStore._();

  static const _maxParallel = 5;

  Directory? _dir;
  final _inFlight = <String, Future<Uint8List>>{};
  final _queue = Queue<Completer<void>>();
  int _running = 0;

  Future<Directory> _cacheDir() async {
    if (_dir != null) return _dir!;
    final base = await getApplicationCacheDirectory();
    final dir = Directory('${base.path}/images');
    await dir.create(recursive: true);
    return _dir = dir;
  }

  String _key(String url) => sha1.convert(url.codeUnits).toString();

  /// Bytes for [url], from disk if already downloaded.
  Future<Uint8List> bytes(String url, {Map<String, String>? headers}) {
    return _inFlight.putIfAbsent(url, () async {
      try {
        final file = File('${(await _cacheDir()).path}/${_key(url)}');
        if (await file.exists()) return await file.readAsBytes();
        await _slot();
        try {
          final res = await Net.get(Uri.parse(url), headers: headers);
          final data = res.bodyBytes;
          if (data.isEmpty) throw const FileSystemException('empty image');
          // Write to a temp name first so a half-written file is never read as an image.
          final tmp = File('${file.path}.part');
          await tmp.writeAsBytes(data, flush: false);
          await tmp.rename(file.path);
          return data;
        } finally {
          _release();
        }
      } finally {
        _inFlight.remove(url);
      }
    });
  }

  /// Starts downloading without waiting (used for preloading).
  void prefetch(String url, {Map<String, String>? headers}) {
    bytes(url, headers: headers).ignore();
  }

  Future<void> _slot() async {
    if (_running < _maxParallel) {
      _running++;
      return;
    }
    final c = Completer<void>();
    _queue.add(c);
    await c.future;
  }

  void _release() {
    if (_queue.isNotEmpty) {
      _queue.removeFirst().complete();
    } else {
      _running--;
    }
  }

  Future<int> diskBytes() async {
    var total = 0;
    await for (final f in (await _cacheDir()).list()) {
      if (f is File) total += await f.length();
    }
    return total;
  }

  Future<void> clear() async {
    final dir = await _cacheDir();
    await dir.delete(recursive: true);
    await dir.create(recursive: true);
  }
}

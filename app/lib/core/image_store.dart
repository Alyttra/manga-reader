import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'net.dart';

/// Downloads images once and keeps them on disk.
///
/// All network and file work runs on a separate background thread (an isolate), so the
/// thread that draws the screen never touches image bytes: it only gets back a file path,
/// and the engine reads and decodes the file natively.
class ImageStore {
  ImageStore._();
  static final ImageStore instance = ImageStore._();

  Directory? _dir;
  final _inFlight = <String, Future<String>>{};
  Future<SendPort>? _worker;
  final _pending = <int, Completer<String?>>{};
  int _nextId = 0;

  Future<Directory> _cacheDir() async {
    if (_dir != null) return _dir!;
    final base = await getApplicationCacheDirectory();
    final dir = Directory('${base.path}/images');
    await dir.create(recursive: true);
    return _dir = dir;
  }

  /// Cache key for [url]. MangaDex serves the same page from changing servers
  /// (`https://<server>/data/<hash>/<file>`), so its pages are keyed by the part after
  /// the server, and a page read once is never downloaded again.
  String _key(String url) {
    final i = url.indexOf('/data/');
    final j = url.indexOf('/data-saver/');
    final stable = i >= 0 ? url.substring(i) : (j >= 0 ? url.substring(j) : url);
    return sha1.convert(stable.codeUnits).toString();
  }

  Future<SendPort> _startWorker() {
    return _worker ??= () async {
      final fromWorker = ReceivePort();
      final ready = Completer<SendPort>();
      fromWorker.listen((msg) {
        if (msg is SendPort) {
          ready.complete(msg);
        } else if (msg is List) {
          // [id, errorOrNull]
          final c = _pending.remove(msg[0] as int);
          c?.complete(msg[1] as String?);
        }
      });
      await Isolate.spawn(_workerMain, fromWorker.sendPort, debugName: 'image-downloads');
      return ready.future;
    }();
  }

  /// Path of the file for [url] on disk, downloading it first if needed.
  Future<String> file(String url, {Map<String, String>? headers}) {
    // Downloaded chapters are already on disk.
    if (url.startsWith('/')) return Future.value(url);
    if (url.startsWith('file://')) return Future.value(Uri.parse(url).toFilePath());
    return _inFlight.putIfAbsent(url, () async {
      try {
        final path = '${(await _cacheDir()).path}/${_key(url)}';
        final worker = await _startWorker();
        final id = _nextId++;
        final done = Completer<String?>();
        _pending[id] = done;
        worker.send([
          id,
          url,
          path,
          {'User-Agent': Net.appUA, ...?headers},
        ]);
        final error = await done.future;
        if (error != null) throw HttpException(error, uri: Uri.tryParse(url));
        return path;
      } finally {
        _inFlight.remove(url);
      }
    });
  }

  /// True while the reader is open: it gets every download slot and the whole image cache,
  /// so background cover prefetching is switched off.
  int readers = 0;
  bool get readerOpen => readers > 0;

  /// Starts downloading without waiting (cover prefetching; does nothing while reading).
  void prefetch(String url, {Map<String, String>? headers}) {
    if (readerOpen) return;
    file(url, headers: headers).ignore();
  }

  /// Bytes the page cache uses on disk.
  Future<int> diskUsage() async {
    var total = 0;
    try {
      await for (final f in (await _cacheDir()).list()) {
        if (f is File) total += await f.length();
      }
    } catch (_) {}
    return total;
  }

  /// Keeps the page cache under [maxBytes] by deleting the oldest files first. Runs on a
  /// background isolate and does nothing while the reader is open.
  Future<void> trim({int maxBytes = 500 << 20}) async {
    if (readerOpen) return;
    final dir = (await _cacheDir()).path;
    try {
      await Isolate.run(() {
        final files = <(File, int, DateTime)>[];
        var total = 0;
        for (final f in Directory(dir).listSync()) {
          if (f is! File) continue;
          final st = f.statSync();
          total += st.size;
          files.add((f, st.size, st.modified));
        }
        if (total <= maxBytes) return;
        files.sort((a, b) => a.$3.compareTo(b.$3));
        for (final (f, size, _) in files) {
          if (total <= maxBytes * 0.9) break;
          try {
            f.deleteSync();
            total -= size;
          } catch (_) {}
        }
      });
    } catch (_) {}
  }

  /// Drops one page from the cache (used once a copy sits in Downloads).
  Future<void> drop(String url) async {
    if (readerOpen || url.startsWith('/') || url.startsWith('file://')) return;
    try {
      await File('${(await _cacheDir()).path}/${_key(url)}').delete();
    } catch (_) {}
  }

  Future<void> clear() async {
    final dir = await _cacheDir();
    await dir.delete(recursive: true);
    await dir.create(recursive: true);
  }
}

// ---- background worker ----

const _maxParallel = 5;

void _workerMain(SendPort toMain) {
  final inbox = ReceivePort();
  toMain.send(inbox.sendPort);
  final client = http.Client();
  final queue = Queue<List>();
  var running = 0;

  Future<void> run(List job) async {
    final id = job[0] as int;
    final url = job[1] as String;
    final path = job[2] as String;
    final headers = Map<String, String>.from(job[3] as Map);
    String? error;
    try {
      final file = File(path);
      if (!await file.exists()) {
        final res = await client.get(Uri.parse(url), headers: headers).timeout(const Duration(seconds: 30));
        if (res.statusCode >= 400) throw HttpException('${Uri.parse(url).host} answered ${res.statusCode}');
        if (res.bodyBytes.isEmpty) throw const HttpException('empty image');
        // Write to a temp name first so a half-written file is never read as an image.
        final tmp = File('$path.part');
        await tmp.writeAsBytes(res.bodyBytes);
        await tmp.rename(path);
      }
    } catch (e) {
      error = '$e';
    }
    toMain.send([id, error]);
  }

  void pump() {
    while (running < _maxParallel && queue.isNotEmpty) {
      running++;
      run(queue.removeFirst()).whenComplete(() {
        running--;
        pump();
      });
    }
  }

  inbox.listen((msg) {
    // Newest requests first: the page you just scrolled to matters more than old preloads.
    queue.addFirst(msg as List);
    pump();
  });
}

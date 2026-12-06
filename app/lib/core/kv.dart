import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Small key-value store for caches and preferences (MAL scores, tag lists, filters).
/// Loaded once at launch; writes are batched and done in the background.
class KV {
  KV._();

  static Map<String, dynamic> _data = {};
  static File? _file;
  static Timer? _saveTimer;

  static Future<void> init() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    _file = File('${dir.path}/mio_prefs.json');
    try {
      if (await _file!.exists()) _data = jsonDecode(await _file!.readAsString()) as Map<String, dynamic>;
    } catch (_) {
      _data = {};
    }
  }

  /// A copy of every stored key.
  static Map<String, dynamic> all() => Map.of(_data);

  static T? get<T>(String key) {
    final v = _data[key];
    return v is T ? v : null;
  }

  static void set(String key, Object? value) {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), flush);
  }

  static Future<void> flush() async {
    _saveTimer?.cancel();
    final f = _file;
    if (f == null) return;
    try {
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(_data));
      await tmp.rename(f.path);
    } catch (_) {}
  }
}

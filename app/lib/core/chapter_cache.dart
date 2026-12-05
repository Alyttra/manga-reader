import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../sources/mangadex.dart';

/// Keeps each series' chapter list on disk, so opening a series shows its chapters
/// instantly; the list is then refreshed quietly in the background.
class ChapterCache {
  ChapterCache._();

  static final Map<String, List<MdChapter>> _memory = {};
  static Directory? _dir;

  static Future<File> _file(String mangaId) async {
    if (_dir == null) {
      final base = await getApplicationSupportDirectory();
      _dir = Directory('${base.path}/flutter-chapters');
      await _dir!.create(recursive: true);
    }
    return File('${_dir!.path}/$mangaId.json');
  }

  static Future<List<MdChapter>?> read(String mangaId) async {
    final mem = _memory[mangaId];
    if (mem != null) return mem;
    try {
      final f = await _file(mangaId);
      if (!await f.exists()) return null;
      final list = (jsonDecode(await f.readAsString()) as List)
          .map((e) => MdChapter(id: e['id'], number: e['n'], title: e['t'], group: e['g']))
          .toList();
      return _memory[mangaId] = list;
    } catch (_) {
      return null;
    }
  }

  static Future<void> write(String mangaId, List<MdChapter> list) async {
    _memory[mangaId] = list;
    try {
      final f = await _file(mangaId);
      final data = [
        for (final c in list) {'id': c.id, 'n': c.number, 't': c.title, 'g': c.group},
      ];
      await f.writeAsString(jsonEncode(data));
    } catch (_) {}
  }
}

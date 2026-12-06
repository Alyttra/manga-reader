import '../core/kv.dart';

/// Remembers removals (and re-adds) so sync doesn't bring back something deleted on another device.
///
/// Merging two libraries combines everything, which on its own would undo removals: a title taken
/// out of the library here would come back from the other device's copy. Each mark is "this thing
/// was present/absent at this time"; when libraries merge, the newest mark for each thing wins.
///
/// Keys are tab-separated (series ids contain colons): [lib, seriesId] (in the library),
/// [folder, folderId] (folder exists), [member, folderId, seriesId] (title in folder),
/// [read, seriesId, chapterKey] (chapter read). Build them with [key].
class SyncMarks {
  SyncMarks._();

  static const kvKey = 'sync.marks';

  /// Marks older than this are dropped; devices are expected to sync at least this often.
  static const keepDays = 120;

  static String key(List<String> parts) => parts.join('\t');

  static void set(String key, bool present) {
    final m = Map<String, dynamic>.from(KV.get<Map>(kvKey) ?? {});
    m[key] = [present ? 1 : 0, DateTime.now().millisecondsSinceEpoch];
    KV.set(kvKey, m);
  }

  static bool has(String key) => KV.get<Map>(kvKey)?.containsKey(key) ?? false;

  static Map<String, dynamic> all() => Map<String, dynamic>.from(KV.get<Map>(kvKey) ?? {});

  static void replace(Map<String, dynamic> marks) => KV.set(kvKey, prune(marks));

  static Map<String, dynamic> prune(Map<String, dynamic> marks, [DateTime? now]) {
    final cutoff = (now ?? DateTime.now()).subtract(const Duration(days: keepDays)).millisecondsSinceEpoch;
    return {
      for (final e in marks.entries)
        if (e.value is List && (e.value as List).length == 2 && ((e.value as List)[1] as num) >= cutoff) e.key: e.value,
    };
  }

  /// Newest mark per key from both sides.
  static Map<String, dynamic> merge(Map a, Map b) {
    final out = <String, dynamic>{};
    for (final m in [a, b]) {
      for (final e in m.entries) {
        final v = e.value;
        if (v is! List || v.length != 2) continue;
        final prev = out['${e.key}'] as List?;
        if (prev == null || (v[1] as num) > (prev[1] as num)) out['${e.key}'] = v;
      }
    }
    return out;
  }

  /// Applies marks to a library snapshot (as produced by LibraryStore.snapshot), in place.
  static Map<String, dynamic> apply(Map<String, dynamic> lib, Map marks) {
    final series = {
      for (final s in (lib['series'] as List? ?? [])) if (s is Map) '${s['id']}': s,
    };
    final folders = {
      for (final f in (lib['folders'] as List? ?? [])) if (f is Map) '${f['id']}': f,
    };
    final deadFolders = <String>{};
    for (final e in marks.entries) {
      final v = e.value;
      if (v is! List || v.length != 2) continue;
      final present = v[0] == 1;
      final parts = '${e.key}'.split('\t');
      switch (parts.first) {
        case 'lib' when parts.length >= 2:
          final s = series[parts.sublist(1).join('\t')];
          if (s == null) continue;
          s['inLibrary'] = present;
          if (!present) s.remove('readStatus');
        case 'folder' when parts.length >= 2:
          if (!present) deadFolders.add(parts.sublist(1).join('\t'));
        case 'member' when parts.length >= 3:
          final f = folders[parts[1]];
          if (f == null) continue;
          final sid = parts.sublist(2).join('\t');
          final ids = [for (final x in (f['seriesIDs'] as List? ?? [])) '$x'];
          ids.remove(sid);
          if (present) ids.add(sid);
          f['seriesIDs'] = ids;
        case 'read' when parts.length >= 3:
          final s = series[parts[1]];
          if (s == null) continue;
          final ck = parts.sublist(2).join('\t');
          final read = [for (final x in (s['readChapters'] as List? ?? [])) '$x'];
          read.remove(ck);
          if (present) read.add(ck);
          s['readChapters'] = read;
      }
    }
    if (deadFolders.isNotEmpty) {
      lib['folders'] = [for (final f in folders.values) if (!deadFolders.contains('${f['id']}')) f];
    }
    return lib;
  }
}

import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/services/backup.dart';

Map<String, dynamic> series(String id, {String? lastRead, List<String> read = const [], bool saved = true, Map? extra, List<Map>? links}) => {
  'id': id,
  'title': 'T$id',
  'links': links ?? [{'source': 'mangadex', 'ref': 'md-$id'}],
  'inLibrary': saved,
  'dateAdded': '2026-01-01T00:00:00.000Z',
  'lastRead': ?lastRead,
  'readChapters': read,
  ...?extra,
};

void main() {
  test('merge keeps titles from both sides and unions read chapters', () {
    final cur = {'series': [series('a', lastRead: '2026-02-01T00:00:00.000Z', read: ['1', '2'])]};
    final inc = {'series': [series('a', lastRead: '2026-01-01T00:00:00.000Z', read: ['3']), series('b')]};
    final out = Backup.mergeLibrary(cur, inc);
    final byId = {for (final s in out['series'] as List) (s as Map)['id']: s};
    expect(byId.keys, containsAll(['a', 'b']));
    expect(((byId['a'] as Map)['readChapters'] as List).toSet(), {'1', '2', '3'});
  });

  test('further-along (more recent) reading position wins', () {
    final cur = {'series': [series('a', lastRead: '2026-01-01T00:00:00.000Z', extra: {'lastChapterKey': 'c1', 'lastPageIndex': 3, 'readStatus': 'reading'})]};
    final inc = {'series': [series('a', lastRead: '2026-03-01T00:00:00.000Z', extra: {'lastChapterKey': 'c9', 'lastPageIndex': 7})]};
    final a = (Backup.mergeLibrary(cur, inc)['series'] as List).single as Map;
    expect(a['lastChapterKey'], 'c9');
    expect(a['lastPageIndex'], 7);
    expect(a['readStatus'], 'reading', reason: 'a value only one side has is kept');
  });

  test('same manga under a different id is matched by source link; folders follow it', () {
    final cur = {'series': [series('a')], 'folders': [{'id': 'f1', 'name': 'Faves', 'seriesIDs': ['a']}]};
    final inc = {
      'series': [series('x', links: [{'source': 'mangadex', 'ref': 'md-a'}, {'source': 'mangafox', 'ref': 'mf'}])],
      'folders': [{'id': 'f2', 'name': 'faves', 'seriesIDs': ['x']}, {'id': 'f3', 'name': 'New', 'seriesIDs': ['x']}],
    };
    final out = Backup.mergeLibrary(cur, inc);
    final s = (out['series'] as List).single as Map;
    expect(s['id'], 'a');
    expect((s['links'] as List).length, 2);
    final folders = out['folders'] as List;
    expect(folders.length, 2);
    expect(folders.every((f) => (f['seriesIDs'] as List).toSet().containsAll(['a']) && !(f['seriesIDs'] as List).contains('x')), true);
  });

  test('saved on either side stays saved; settings from backup win but unknown ones are kept', () {
    final cur = {'series': [series('a', saved: true)], 'settings': {'preloadPages': 6, 'newThing': 1}};
    final inc = {'series': [series('a', saved: false)], 'settings': {'preloadPages': 10}};
    final out = Backup.mergeLibrary(cur, inc);
    expect(((out['series'] as List).single as Map)['inLibrary'], true);
    expect(out['settings'], {'preloadPages': 10, 'newThing': 1});
  });

  test('updates are de-duplicated and stay seen', () {
    final u = {'seriesID': 'a', 'chapterKey': '5', 'chapterTitle': 'Ch 5', 'source': 'mangadex', 'found': '2026-01-01T00:00:00.000Z'};
    final out = Backup.mergeLibrary({'updates': [{...u, 'seen': true}]}, {'updates': [{...u, 'seen': false}]});
    expect((out['updates'] as List).single['seen'], true);
  });

  test('parse accepts backups and bare library files, rejects others', () {
    expect(Backup.parse('{"format":"mio-backup","version":1,"library":{"series":[]}}')['library'], isA<Map>());
    expect(Backup.parse('{"series":[],"settings":{}}')['library'], isA<Map>());
    expect(() => Backup.parse('{"hello":1}'), throwsFormatException);
    expect(() => Backup.parse('{"format":"mio-backup","version":99,"library":{}}'), throwsFormatException);
  });

  test('cache keys are excluded, presets merge by name', () {
    expect(Backup.isCacheKey('malRatings.v3'), true);
    expect(Backup.isCacheKey('tags.mangadex'), true);
    expect(Backup.isCacheKey('discover.presets'), false);
    final p = Backup.mergePresets([{'name': 'A', 'v': 1}, {'name': 'B'}], [{'name': 'a', 'v': 2}]);
    expect(p.length, 2);
    expect(p.firstWhere((x) => x['name'].toString().toLowerCase() == 'a')['v'], 2);
  });
}

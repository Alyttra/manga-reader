import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/services/sync.dart';
import 'package:mangareader/services/sync_marks.dart';

Map<String, dynamic> s(String id, {String? lastRead, List<String> read = const [], bool saved = true}) => {
  'id': id,
  'title': 'T$id',
  'links': [{'source': 'mangadex', 'ref': 'md-$id'}],
  'inLibrary': saved,
  'dateAdded': '2026-01-01T00:00:00.000Z',
  'lastRead': ?lastRead,
  'readChapters': read,
};

List mark(bool present, int at) => [present ? 1 : 0, at];

void main() {
  final id = 'mangadex:abc'; // real ids contain colons

  test('a title removed on one device stays removed', () {
    final local = {'library': {'series': [s(id, saved: false)]}, 'marks': {SyncMarks.key(['lib', id]): mark(false, 200)}};
    final remote = {'library': {'series': [s(id, saved: true)]}, 'marks': {SyncMarks.key(['lib', id]): mark(true, 100)}};
    final out = Sync.mergePayloads(local, remote, localSettingsWin: false);
    expect(((out['library'] as Map)['series'] as List).single['inLibrary'], false);
  });

  test('re-adding after a removal elsewhere keeps it', () {
    final local = {'library': {'series': [s(id, saved: true)]}, 'marks': {SyncMarks.key(['lib', id]): mark(true, 300)}};
    final remote = {'library': {'series': [s(id, saved: false)]}, 'marks': {SyncMarks.key(['lib', id]): mark(false, 200)}};
    final out = Sync.mergePayloads(local, remote, localSettingsWin: false);
    expect(((out['library'] as Map)['series'] as List).single['inLibrary'], true);
  });

  test('read chapters combine, but a newer unread wins', () {
    final local = {'library': {'series': [s(id, read: ['1', '2'])]}, 'marks': {SyncMarks.key(['read', id, '2']): mark(false, 500)}};
    final remote = {'library': {'series': [s(id, read: ['2', '3'])]}, 'marks': {}};
    final out = Sync.mergePayloads(local, remote, localSettingsWin: false);
    final read = (((out['library'] as Map)['series'] as List).single['readChapters'] as List).toSet();
    expect(read, {'1', '3'});
  });

  test('deleted folders and folder removals stick', () {
    final local = {
      'library': {'series': [s('a'), s('b')], 'folders': [{'id': 'f1', 'name': 'Keep', 'seriesIDs': ['a']}]},
      'marks': {SyncMarks.key(['folder', 'f2']): mark(false, 50), SyncMarks.key(['member', 'f1', 'b']): mark(false, 60)},
    };
    final remote = {
      'library': {'series': [s('a'), s('b')], 'folders': [{'id': 'f1', 'name': 'Keep', 'seriesIDs': ['a', 'b']}, {'id': 'f2', 'name': 'Gone', 'seriesIDs': ['a']}]},
      'marks': {},
    };
    final out = Sync.mergePayloads(local, remote, localSettingsWin: false);
    final folders = (out['library'] as Map)['folders'] as List;
    expect(folders.map((f) => f['id']), ['f1']);
    expect(folders.single['seriesIDs'], ['a']);
  });

  test('settings: account copy wins unless this device changed them', () {
    final local = {'library': {'settings': {'preloadPages': 4}}};
    final remote = {'library': {'settings': {'preloadPages': 9}}};
    expect(((Sync.mergePayloads(local, remote, localSettingsWin: false)['library'] as Map)['settings'] as Map)['preloadPages'], 9);
    expect(((Sync.mergePayloads(local, remote, localSettingsWin: true)['library'] as Map)['settings'] as Map)['preloadPages'], 4);
  });

  test('newest mark per key wins, old marks are pruned', () {
    final m = SyncMarks.merge({'k': mark(true, 1)}, {'k': mark(false, 2), 'j': mark(true, 3)});
    expect(m, {'k': mark(false, 2), 'j': mark(true, 3)});
    final now = DateTime(2026, 12, 6);
    final old = now.subtract(const Duration(days: SyncMarks.keepDays + 1)).millisecondsSinceEpoch;
    expect(SyncMarks.prune({'old': mark(true, old), 'new': mark(true, now.millisecondsSinceEpoch)}, now).keys, ['new']);
  });
}

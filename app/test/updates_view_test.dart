import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/models/models.dart';
import 'package:mangareader/services/updates_view.dart';

ChapterUpdate u(String series, String ch, DateTime found, {bool seen = false}) =>
    ChapterUpdate(seriesId: series, chapterKey: ch, chapterTitle: 'Ch. $ch', source: 'mangadex', found: found, seen: seen);

void main() {
  final mon = DateTime(2026, 12, 7, 9);
  final tue = DateTime(2026, 12, 8, 9);
  final titles = {'a': 'Alpha', 'b': 'beta', 'c': 'Gamma'};
  // Stored newest first, as LibraryStore keeps them.
  final updates = [
    u('b', '12', tue),
    u('a', '6', tue, seen: true),
    u('a', '5', mon),
    u('c', '3', mon),
    u('c', '2', mon),
  ];

  List<UpdateSection> build(UpdatesGroup g, UpdatesSort s) =>
      buildUpdateSections(updates, group: g, sort: s, titleOf: (id) => titles[id]!, isNew: (x) => !x.seen);

  test('by day, newest first', () {
    final secs = build(UpdatesGroup.day, UpdatesSort.newest);
    expect(secs.map((s) => s.day), [DateTime(2026, 12, 8), DateTime(2026, 12, 7)]);
    expect(secs.first.items.map((x) => x.chapterKey), ['12', '6']);
  });

  test('by day, oldest first reverses days and chapters', () {
    final secs = build(UpdatesGroup.day, UpdatesSort.oldest);
    expect(secs.first.day, DateTime(2026, 12, 7));
    expect(secs.first.items.map((x) => x.chapterKey), ['2', '3', '5']);
  });

  test('by title, newest first', () {
    final secs = build(UpdatesGroup.title, UpdatesSort.newest);
    expect(secs.map((s) => s.seriesId), ['b', 'a', 'c']);
    expect(secs[1].items.map((x) => x.chapterKey), ['6', '5']);
  });

  test('by title, A-Z ignores case', () {
    expect(build(UpdatesGroup.title, UpdatesSort.title).map((s) => s.seriesId), ['a', 'b', 'c']);
  });

  test('by title, most new chapters', () {
    // c has 2 new, a and b have 1 each; b is more recent than a.
    expect(build(UpdatesGroup.title, UpdatesSort.mostNew).map((s) => s.seriesId), ['c', 'b', 'a']);
  });

  test('title-only sorts fall back to newest when grouped by day', () {
    final secs = build(UpdatesGroup.day, UpdatesSort.title);
    expect(secs.first.day, DateTime(2026, 12, 8));
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/models/models.dart';
import 'package:mangareader/services/chapter_merge.dart';

SourceChapter ch(String src, double? n, {String? title, String? vol, String? group}) =>
    SourceChapter(source: src, ref: '$src-$n-$title-$vol-$group', number: n, title: title, volume: vol, group: group);

/// Every chapter a site lists must show up somewhere: as a copy or as a part of a joined copy.
void expectNothingHidden(Map<String, List<SourceChapter>> lists, List<MergedChapter> merged) {
  final shown = <String>{
    for (final m in merged)
      for (final o in m.options) ...(o.parts ?? [o]).map((p) => '${p.source}:${p.ref}'),
  };
  for (final l in lists.values) {
    for (final c in l) {
      expect(shown, contains('${c.source}:${c.ref}'), reason: 'hidden: ${c.source} ${c.number} ${c.title}');
    }
  }
}

List<MergedChapter> run(Map<String, List<SourceChapter>> lists, [List<String>? order]) {
  final m = ChapterMerger.merge(lists, order ?? lists.keys.toList(), const {});
  expectNothingHidden(lists, m);
  return m;
}

void main() {
  test('same numbers line up, as before', () {
    final m = run({
      'a': [ch('a', 1), ch('a', 2)],
      'b': [ch('b', 1), ch('b', 2), ch('b', 3)],
    });
    expect(m.map((c) => c.key), ['1', '2', '3']);
    expect(m[0].sources, ['a', 'b']);
    expect(m.any((c) => c.uncertain), isFalse);
  });

  test('10.1 + 10.2 on one site join the other site\'s 10', () {
    final m = run({
      'a': [ch('a', 9), ch('a', 10), ch('a', 11)],
      'b': [ch('b', 9), ch('b', 10.1), ch('b', 10.2), ch('b', 11)],
    });
    expect(m.map((c) => c.key), ['9', '10', '11']);
    final ten = m[1];
    expect(ten.aliases, {'10.1', '10.2'});
    final joined = ten.options.firstWhere((o) => o.source == 'b');
    expect(joined.parts!.map((p) => p.number), [10.1, 10.2]);
  });

  test('read parts count as reading the joined chapter', () {
    final m = run({
      'a': [ch('a', 10)],
      'b': [ch('b', 10.1), ch('b', 10.2)],
    });
    final s = Series(id: 'x', title: 'x')..readChapters = {'10.1', '10.2'};
    expect(s.isRead(m.single), isTrue);
    expect(m.single.matchesKey('10.1'), isTrue);
  });

  test('a lone 10.5 stays an extra chapter', () {
    final m = run({
      'a': [ch('a', 10), ch('a', 11)],
      'b': [ch('b', 10), ch('b', 10.5), ch('b', 11)],
    });
    expect(m.map((c) => c.key), ['10', '10.5', '11']);
  });

  test('parts stay separate when no site has the whole chapter', () {
    final m = run({
      'a': [ch('a', 10.1), ch('a', 10.2)],
      'b': [ch('b', 10.1), ch('b', 10.2)],
    });
    expect(m.map((c) => c.key), ['10.1', '10.2']);
  });

  test('a whole site off by one is lined up by titles', () {
    final titles = ['The Beginning Arc', 'Into the Forest', 'A Dark Castle', 'Old Friends Return'];
    final m = run({
      'a': [for (var i = 0; i < 4; i++) ch('a', i + 1.0, title: titles[i])],
      'b': [for (var i = 0; i < 4; i++) ch('b', i + 2.0, title: titles[i])],
    });
    expect(m.map((c) => c.key), ['1', '2', '3', '4']);
    expect(m.every((c) => c.sources.length == 2), isTrue);
    expect(m[0].options[1].note, contains('Numbered 2'));
  });

  test('two title matches are not enough to shift a site', () {
    final m = run({
      'a': [ch('a', 1, title: 'The Beginning Arc'), ch('a', 2, title: 'Into the Forest')],
      'b': [ch('b', 2, title: 'The Beginning Arc'), ch('b', 3, title: 'Into the Forest')],
    });
    expect(m.map((c) => c.key), ['1', '2', '3']);
  });

  test('per-volume numbering is renumbered and confirmed by title', () {
    final m = run({
      'a': [
        ch('a', 1, title: 'Alpha start'),
        ch('a', 2, title: 'Bravo road'),
        ch('a', 3, title: 'Charlie town'),
        ch('a', 4, title: 'Delta storm'),
      ],
      'b': [
        ch('b', 1, vol: '1', title: 'Alpha start'),
        ch('b', 2, vol: '1', title: 'Bravo road'),
        ch('b', 1, vol: '2', title: 'Charlie town'),
        ch('b', 2, vol: '2', title: 'Delta storm'),
      ],
    });
    expect(m.map((c) => c.key), ['1', '2', '3', '4']);
    expect(m.any((c) => c.uncertain), isFalse);
  });

  test('per-volume numbering without matching titles is shown apart, flagged', () {
    final m = run({
      'a': [ch('a', 1), ch('a', 2), ch('a', 3), ch('a', 4)],
      'b': [ch('b', 1, vol: '1'), ch('b', 2, vol: '1'), ch('b', 1, vol: '2'), ch('b', 2, vol: '2')],
    });
    expect(m.where((c) => !c.uncertain).map((c) => c.key), ['1', '2', '3', '4']);
    expect(m.where((c) => c.uncertain).length, 4);
    // Flagged copies sort right after the chapter they probably are.
    expect(m[1].uncertain, isTrue);
    expect(m[1].number, 1);
  });

  test('an extra numbered like a regular chapter is kept apart', () {
    final m = run({
      'a': [ch('a', 1, title: 'First day'), ch('a', 2)],
      'b': [ch('b', 1, title: 'Extra: beach episode'), ch('b', 2)],
    });
    expect(m.length, 3);
    expect(m.where((c) => c.uncertain).single.chosen.source, 'b');
  });

  test('a chapter without a number joins by exact title', () {
    final m = run({
      'a': [ch('a', 5, title: 'Summer Festival')],
      'b': [ch('b', null, title: 'Summer Festival')],
    });
    expect(m.single.key, '5');
    expect(m.single.sources, ['a', 'b']);
  });

  test('two sites that both split 6 still join the third site\'s whole 6', () {
    final m = run({
      'a': [ch('a', 5), ch('a', 6), ch('a', 7)],
      'b': [ch('b', 5), ch('b', 6.1), ch('b', 6.2), ch('b', 7)],
      'c': [ch('c', 6.1), ch('c', 6.2)],
    });
    expect(m.map((c) => c.key), ['5', '6', '7']);
    expect(m[1].sources, containsAll(['a', 'b', 'c']));
  });

  test('a real 6.1 + 6.2 on a site that also has 6 is not joined elsewhere', () {
    final m = run({
      'a': [ch('a', 6)],
      'b': [ch('b', 6), ch('b', 6.1), ch('b', 6.2)],
      'c': [ch('c', 6.1), ch('c', 6.2)],
    });
    expect(m.map((c) => c.key), ['6', '6.1', '6.2']);
  });

  test('a stray 6.5 next to 6.1 + 6.2 stays its own chapter', () {
    final m = run({
      'a': [ch('a', 6)],
      'b': [ch('b', 6.1), ch('b', 6.2), ch('b', 6.5, title: 'Bonus')],
    });
    expect(m.map((c) => c.key), ['6', '6.5']);
  });

  test('16.5 is one chapter even when only one site calls it a bonus', () {
    final m = run({
      'a': [ch('a', 16), ch('a', 16.5), ch('a', 17)],
      'b': [ch('b', 16), ch('b', 16.5, title: 'Bonus'), ch('b', 17)],
      'c': [ch('c', 16.5, title: 'Extra chapters')],
    });
    expect(m.map((c) => c.key), ['16', '16.5', '17']);
    expect(m[1].sources.length, 3);
    expect(m.any((c) => c.uncertain), isFalse);
  });

  test('pinned source still wins', () {
    final lists = {
      'a': [ch('a', 10)],
      'b': [ch('b', 10.1), ch('b', 10.2)],
    };
    final m = ChapterMerger.merge(lists, ['a', 'b'], {'10': 'b'});
    expect(m.single.chosen.source, 'b');
    expect(m.single.chosen.parts, isNotNull);
  });
}

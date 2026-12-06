import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/models/models.dart';
import 'package:mangareader/services/library_store.dart';

MergedChapter ch(double? n) => MergedChapter(
  key: n == null ? 'oneshot' : ChapterKey.format(n),
  number: n,
  options: [SourceChapter(source: 'mangadex', ref: 'r$n', number: n)],
);

void main() {
  final list = [for (final n in [1.0, 2.0, 3.0, 3.5, 4.0, 10.0]) ch(n)];
  int? at(double typed) => LibraryStore.matchImport(list, typed);

  test('typed chapter matches the same number', () {
    expect(list[at(3)!].number, 3);
    expect(list[at(4)!].number, 4);
  });

  test('decimals round to the nearest whole number', () {
    expect(list[at(3.4)!].number, 3);
    expect(list[at(3.6)!].number, 4);
  });

  test('missing chapter picks the closest, earlier on a tie', () {
    expect(list[at(7)!].number, 4);
    expect(list[at(8)!].number, 10);
    expect(list[at(99)!].number, 10);
    expect(list[at(0)!].number, 1);
  });

  test('no numbered chapters means no match', () {
    expect(LibraryStore.matchImport([ch(null)], 5), isNull);
  });

  test('pending import chapter survives saving', () {
    final s = Series(id: 'mangadex:x', title: 'X')..importChapter = 45;
    expect(Series.fromJson(s.toJson())!.importChapter, 45);
    expect(Series.fromJson((Series(id: 'a', title: 'A')).toJson())!.importChapter, isNull);
  });
}

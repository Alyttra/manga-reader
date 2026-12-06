import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/services/history_store.dart';

HistoryEntry _e(String id, String title, DateTime start, List<String> tags, {String chapter = 'Chapter 1'}) => HistoryEntry(
  id: id,
  seriesId: 's$id',
  seriesTitle: title,
  chapterKey: 'c1',
  chapterTitle: chapter,
  source: 'mangadex',
  start: start,
  end: start.add(const Duration(minutes: 10)),
  tags: tags,
);

void main() {
  final a = _e('1', 'Frieren: Beyond Journey\'s End', DateTime(2026, 12, 1, 20), ['Fantasy', 'Adventure']);
  final b = _e('2', 'Blue Lock', DateTime(2026, 12, 4, 9), ['Sports', 'Shounen'], chapter: 'Chapter 41: Ego');
  final c = _e('3', 'Kaguya-sama', DateTime(2026, 11, 2, 22), ['Romance', 'Comedy']);

  test('text search matches every word across title and chapter, ignoring accents and case', () {
    expect((HistoryQuery()..text = 'frieren').matches(a), isTrue);
    expect((HistoryQuery()..text = 'BLUE ego').matches(b), isTrue);
    expect((HistoryQuery()..text = 'blue frieren').matches(b), isFalse);
    expect((HistoryQuery()..text = 'mangadex').matches(c), isTrue);
  });

  test('tags include and exclude by merged key', () {
    final q = HistoryQuery()..include = {'shounen'};
    expect(q.matches(b), isTrue);
    expect(q.matches(a), isFalse);
    final x = HistoryQuery()..exclude = {'romance'};
    expect(x.matches(c), isFalse);
    expect(x.matches(a), isTrue);
  });

  test('date range is inclusive of both days', () {
    final q = HistoryQuery()
      ..from = DateTime(2026, 12, 1)
      ..to = DateTime(2026, 12, 4);
    expect(q.matches(a), isTrue);
    expect(q.matches(b), isTrue);
    expect(q.matches(c), isFalse);
  });

  test('import merges by id and never removes', () async {
    final store = HistoryStore.instance..entries = [a];
    await store.mergeJson({
      'entries': [a.toJson(), b.toJson()],
    });
    expect(store.entries.map((e) => e.id), ['2', '1']);
    final back = HistoryEntry.fromJson(b.toJson())!;
    expect(back.chapterTitle, 'Chapter 41: Ego');
    expect(back.tags, ['Sports', 'Shounen']);
  });
}

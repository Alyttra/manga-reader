import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/models/models.dart';
import 'package:mangareader/services/mal.dart';
import 'package:mangareader/services/recommendations.dart';
import 'package:mangareader/services/tags.dart';

Series _s(String title, ReadStatus? status, List<String> genres, {int? malId, bool inLibrary = true}) {
  final s = Series(id: title, title: title)
    ..inLibrary = inLibrary
    ..readStatus = status
    ..genres = genres;
  if (malId != null) s.links = [SourceManga(source: 'mangadex', ref: title, title: title, malId: malId)];
  return s;
}

RatedManga _m(int id, String title, List<String> genres, {double? score, int? members}) =>
    RatedManga(malId: id, title: title, allTitles: [title], genreNames: genres, score: score, members: members);

void main() {
  final old = DateTime(2020);

  test('taste: reading/read add weight, dropped takes it away, format tags ignored', () {
    final t = Taste.of([
      _s('A', ReadStatus.reading, ['Action', 'Fantasy', 'Long Strip'])..lastRead = old,
      _s('B', ReadStatus.completed, ['Action', 'Romance'])..lastRead = old,
      _s('C', ReadStatus.dropped, ['Romance', 'Horror'])..lastRead = old,
      _s('D', null, ['Comedy']),
      _s('E', ReadStatus.completed, ['Sports'], inLibrary: false),
    ], now: DateTime(2026));
    expect(t.liked.first, TagMerger.key('Action'));
    expect(t.weights.containsKey(TagMerger.key('Long Strip')), isFalse);
    expect(t.weights.containsKey(TagMerger.key('Comedy')), isFalse);
    expect(t.weights.containsKey(TagMerger.key('Sports')), isFalse);
    expect(t.disliked, contains(TagMerger.key('Horror')));
    expect(t.weights[TagMerger.key('Romance')]!.abs(), lessThan(0.01));
  });

  test('taste: recently read titles count more', () {
    final now = DateTime(2026, 12, 1);
    final t = Taste.of([
      _s('A', ReadStatus.completed, ['Action'])..lastRead = now.subtract(const Duration(days: 3)),
      _s('B', ReadStatus.completed, ['Drama'])..lastRead = old,
    ], now: now);
    expect(t.weights[TagMerger.key('Action')]!, greaterThan(t.weights[TagMerger.key('Drama')]!));
  });

  test('ranking prefers liked tags and explains why', () {
    final t = Taste.of([
      _s('A', ReadStatus.completed, ['Action', 'Fantasy'])..lastRead = old,
      _s('C', ReadStatus.dropped, ['Horror'])..lastRead = old,
    ], now: DateTime(2026));
    final good = t.rank(_m(1, 'Good', ['Action', 'Fantasy'], score: 8));
    final bad = t.rank(_m(2, 'Bad', ['Horror'], score: 8));
    expect(good.score, greaterThan(bad.score));
    expect(good.because, containsAll(['Action', 'Fantasy']));
    expect(bad.score, lessThan(0.5));
  });

  test('library filter matches by MAL id or title', () {
    final f = LibraryFilter([
      _s('Solo Leveling', ReadStatus.completed, [], malId: 121496),
      _s('Not Saved', ReadStatus.completed, [], inLibrary: false),
    ]);
    expect(f.has(_m(121496, 'Something else', [])), isTrue);
    expect(f.has(_m(5, 'solo-leveling!', [])), isTrue);
    expect(f.has(_m(6, 'Not Saved', [])), isFalse);
  });

  test('ranking: a famous title loses to an equally good obscure one', () {
    final t = Taste.of([_s('A', ReadStatus.completed, ['Action'])..lastRead = old], now: DateTime(2026));
    final famous = t.rank(_m(1, 'Famous', ['Action'], score: 8.5, members: 900000));
    final hidden = t.rank(_m(2, 'Hidden', ['Action'], score: 8.2, members: 15000));
    expect(hidden.score, greaterThan(famous.score));
    // Unknown reader counts aren't penalised.
    expect(t.rank(_m(3, 'Unknown', ['Action'], score: 8.2)).score, closeTo(hidden.score, 1e-9));
  });

  test('cached picks round-trip', () {
    final m = RatedManga(
      malId: 3,
      title: 'X',
      englishTitle: 'Ex',
      allTitles: ['X', 'Ex'],
      coverUrl: 'https://c/x.jpg',
      score: 7.5,
      type: 'Manga',
      contentRating: ContentRating.safe,
      genreNames: ['Action'],
    );
    final back = ratedFromJson(ratedToJson(m));
    expect(back.malId, 3);
    expect(back.englishTitle, 'Ex');
    expect(back.score, 7.5);
    expect(back.contentRating, ContentRating.safe);
    expect(back.genreNames, ['Action']);
  });
}

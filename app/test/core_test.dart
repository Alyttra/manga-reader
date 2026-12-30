import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:mangareader/core/http.dart';
import 'package:mangareader/models/models.dart';
import 'package:mangareader/services/chapter_service.dart';
import 'package:mangareader/services/tags.dart';
import 'package:mangareader/sources/engines.dart';

void main() {
  test('chapter numbers', () {
    expect(ChapterKey.parse('Chapter 12.5'), 12.5);
    expect(ChapterKey.parse('Ch.012 The start'), 12);
    expect(ChapterKey.parse('/manga/x/v01/c003/1.html'), 3);
    expect(ChapterKey.format(12), '12');
    expect(ChapterKey.format(12.5), '12.5');
  });

  test('titles match across sites', () {
    expect(TitleMatcher.matches(['Solo Leveling'], ['solo-leveling!']), isTrue);
    expect(TitleMatcher.normalize('Pokémon ＡＢＣ'), 'pokemonabc');
    expect(TitleMatcher.matches(['One Piece'], ['One Punch Man']), isFalse);
  });

  test('chapters merge one per number, preferred source first', () {
    final lists = {
      'a': [SourceChapter(source: 'a', ref: '1', number: 1), SourceChapter(source: 'a', ref: '2', number: 2)],
      'b': [SourceChapter(source: 'b', ref: 'x', number: 2), SourceChapter(source: 'b', ref: 'y', number: 3)],
    };
    final merged = ChapterService.merge(lists, ['b', 'a'], {});
    expect([for (final m in merged) m.key], ['1', '2', '3']);
    expect(merged[1].chosen.source, 'b');
    final pinned = ChapterService.merge(lists, ['b', 'a'], {'2': 'a'});
    expect(pinned[1].chosen.source, 'a');
  });

  test('search results join the same manga from two sites', () {
    final results = <SearchResult>[];
    ChapterService.add(SourceManga(source: 'mangadex', ref: '1', title: 'Solo Leveling'), results);
    ChapterService.add(SourceManga(source: 'weebcentral', ref: 'z', title: 'Solo Leveling'), results);
    ChapterService.add(SourceManga(source: 'weebcentral', ref: 'q', title: 'Other'), results);
    expect(results.length, 2);
    expect(results.first.links.length, 2);
  });

  test('tags merge synonyms and rate content', () {
    expect(TagMerger.key('Sci-Fi'), TagMerger.key('Science Fiction'));
    expect(TagMerger.key('Webtoons'), 'longstrip');
    expect(TagMerger.impliesLongStrip({'manhwa'}, null), isTrue);
    expect(TagMerger.impliesLongStrip({'action'}, OriginalLanguage.korean), isTrue);
    expect(TagMerger.impliesLongStrip({'action'}, OriginalLanguage.japanese), isFalse);
    expect(ContentRating.fromTagKeys({'action', 'smut'}), ContentRating.pornographic);
    final merged = TagMerger.merge({
      'a': [SourceTag(source: 'a', value: '1', name: 'Sci-Fi')],
      'b': [SourceTag(source: 'b', value: 'sf', name: 'science-fiction'), SourceTag(source: 'b', value: 'g', name: 'gore')],
    }, ['a', 'b']);
    expect(merged.length, 2);
    expect(merged.first.perSource.length, 2);
    expect(merged.last.group, 'content');
  });

  test('reads the Swift library format', () {
    final s = Series.fromJson({
      'id': 'mangadex:abc',
      'title': 'Test',
      'links': [
        {'source': 'mangadex', 'ref': 'abc', 'title': 'Test', 'contentRating': 'safe', 'malID': 5},
      ],
      'inLibrary': true,
      'dateAdded': 786000000.5,
      'readChapters': ['1', '2'],
      'readingMode': 'pagedLTR',
      'readStatus': 'reading',
      'chapterOverrides': {'3': 'weebcentral'},
    })!;
    expect(s.inLibrary, isTrue);
    expect(s.dateAdded.year, 2025);
    expect(s.readingLayout, ReadingLayout.paged);
    expect(s.readStatus, ReadStatus.reading);
    expect(s.malId, 5);
    expect(Series.fromJson(s.toJson())!.readChapters, {'1', '2'});
  });

  test('planning status survives a save and load', () {
    final s = Series.fromJson({
      'id': 'mangadex:abc',
      'title': 'Test',
      'links': [
        {'source': 'mangadex', 'ref': 'abc', 'title': 'Test'},
      ],
      'inLibrary': true,
      'readStatus': 'planning',
    })!;
    expect(s.readStatus, ReadStatus.planning);
    expect(ReadStatus.planning.label, 'Planning to Read');
    expect(Series.fromJson(s.toJson())!.readStatus, ReadStatus.planning);
  });

  test('old "read" status loads as Completed', () {
    final s = Series.fromJson({
      'id': 'x',
      'title': 'T',
      'links': [
        {'source': 'mangadex', 'ref': 'abc', 'title': 'T'},
      ],
      'inLibrary': true,
      'readStatus': 'read',
    })!;
    expect(s.readStatus, ReadStatus.completed);
    expect(ReadStatus.completed.label, 'Completed');
    expect(Series.fromJson(s.toJson())!.readStatus, ReadStatus.completed);
  });

  test('dates and page finders', () {
    expect(Soup.parseDate('March 5, 2024'), DateTime(2024, 3, 5));
    expect(Soup.parseDate('2024-03-05')?.day, 5);
    expect(Soup.parseDate('3 days ago')!.isBefore(DateTime.now()), isTrue);
    final doc = html_parser.parse(
      '<div><img src="https://x.com/a/1.jpg"><img data-src="https://x.com/a/2.jpg"><img src="https://x.com/a/3.jpg"><img src="https://x.com/logo.png"></div>',
    );
    expect(pagesByDirectory(doc, Uri.parse('https://x.com/')).length, 3);
  });
}

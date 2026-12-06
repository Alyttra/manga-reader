import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/models/models.dart';
import 'package:mangareader/services/library_store.dart';
import 'package:mangareader/services/source_quality.dart';

SourceChapter ch(String src, double n, {String? group}) =>
    SourceChapter(source: src, ref: '$src-$n-$group', number: n, group: group);

CopyQuality q(int width, {int? bytes}) =>
    CopyQuality(width: width, height: width * 3 ~/ 2, bytes: bytes ?? width * width, seconds: 1, checked: DateTime(2026));

MergedChapter merged(double n, List<SourceChapter> options) => MergedChapter(key: '$n', number: n, options: options);

void main() {
  const order = ['a', 'b', 'c'];

  group('rank', () {
    test('sharpest copy first, ahead of source order', () {
      final opts = [ch('a', 1), ch('b', 1)];
      final quality = {'a': q(800), 'b': q(1400)};
      final r = SourceQuality.rank(opts, order, quality: (c) => quality[c.source]);
      expect(r.map((c) => c.source), ['b', 'a']);
    });

    test('small size differences fall back to source order', () {
      final opts = [ch('a', 1), ch('b', 1)];
      final quality = {'a': q(1400, bytes: 1000000), 'b': q(1440, bytes: 1000000)};
      final r = SourceQuality.rank(opts, order, quality: (c) => quality[c.source]);
      expect(r.first.source, 'a');
    });

    test('chapter pin beats title preference beats quality', () {
      final opts = [ch('a', 1), ch('b', 1), ch('c', 1)];
      final quality = {'a': q(2000), 'b': q(800), 'c': q(800)};
      final r = SourceQuality.rank(opts, order, preferred: 'b', quality: (c) => quality[c.source]);
      expect(r.first.source, 'b');
      final pinned = SourceQuality.rank(opts, order, pinned: 'c', preferred: 'b', quality: (c) => quality[c.source]);
      expect(pinned.map((c) => c.source), ['c', 'b', 'a']);
    });

    test('unchecked copies never jump ahead of checked ones', () {
      final opts = [ch('a', 1), ch('b', 1), ch('c', 1)];
      final quality = {'b': q(2000), 'c': q(700)};
      final r = SourceQuality.rank(opts, order, quality: (c) => quality[c.source]);
      expect(r.first.source, 'b');
    });

    test('unreliable sites go behind equally sharp ones', () {
      final opts = [ch('a', 1), ch('b', 1)];
      final r = SourceQuality.rank(opts, order, quality: (_) => q(1400), unreliable: (s) => s == 'a');
      expect(r.first.source, 'b');
    });

    test('turned off: source order only', () {
      SourceQuality.enabled = false;
      addTearDown(() => SourceQuality.enabled = true);
      final opts = [ch('a', 1), ch('b', 1)];
      final r = SourceQuality.rank(opts, order, quality: (c) => c.source == 'b' ? q(2000) : q(500), unreliable: (s) => s == 'a');
      expect(r.first.source, 'a');
    });
  });

  group('pickSamples', () {
    test('earliest shared chapter per copy, one sample each', () {
      final chapters = [
        merged(3, [ch('a', 3, group: 'X'), ch('b', 3, group: 'Y'), ch('b', 3, group: 'Z')]),
        merged(1, [ch('a', 1, group: 'X'), ch('b', 1, group: 'Y')]),
        merged(2, [ch('c', 2)]),
      ];
      final s = SourceQuality.pickSamples(chapters);
      expect(s.keys.toSet(), {'a|X', 'b|Y', 'b|Z'});
      expect(s['a|X']!.number, 1);
      expect(s['b|Y']!.number, 1);
      expect(s['b|Z']!.number, 3);
    });

    test('already checked copies are skipped', () {
      final chapters = [merged(1, [ch('a', 1), ch('b', 1)])];
      expect(SourceQuality.pickSamples(chapters, skip: {'a|', 'b|'}), isEmpty);
    });
  });

  group('learned source order', () {
    test('consistently chosen sources move up, consistently left ones move back', () {
      final r = AppSettings.learnedOrder(['a', 'b', 'c', 'd'], {'c': (4, 0), 'a': (0, 3), 'b': (1, 1)});
      expect(r, ['c', 'b', 'd', 'a']);
    });

    test('fewer than 3 swaps changes nothing', () {
      expect(AppSettings.learnedOrder(['a', 'b'], {'b': (2, 0)}), ['a', 'b']);
    });

    test('swaps are saved and a dragged order is respected', () {
      final s = AppSettings()
        ..sourceOrder = ['mangadex', 'weebcentral']
        ..manualOrder = true;
      for (var i = 0; i < 3; i++) {
        s.recordSwap('mangadex', 'weebcentral');
      }
      expect(s.fullOrder.first, 'mangadex');
      final back = AppSettings.fromJson(s.toJson());
      expect(back.sourceSwaps['weebcentral'], (3, 0));
      expect(back.manualOrder, true);
      back.manualOrder = false;
      expect(back.fullOrder.first, 'weebcentral');
    });
  });
}

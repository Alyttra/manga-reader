import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/ui/reader/page_enhance.dart';

Uint8List _gray(List<int> values) {
  final out = Uint8List(values.length * 4);
  for (var i = 0; i < values.length; i++) {
    out[i * 4] = out[i * 4 + 1] = out[i * 4 + 2] = values[i];
    out[i * 4 + 3] = 255;
  }
  return out;
}

void main() {
  test('faded grayscale page is detected and stretched', () {
    // Washed out: blacks at 70, paper at 225.
    final px = [for (var i = 0; i < 1000; i++) i < 100 ? 70 : (i < 200 ? 140 : 225)];
    final stats = PageStats.fromRgba(_gray(px))!;
    final levels = ChapterLevels.decide([stats, stats, stats])!;
    expect(levels.black, 70);
    expect(levels.white, 225);
    final m = levels.matrix;
    // 70 -> 0 and 225 -> 255 on the red channel.
    expect(m[0] * 70 + m[4], closeTo(0, 0.01));
    expect(m[0] * 225 + m[4], closeTo(255, 0.01));
  });

  test('healthy page is left alone', () {
    final px = [for (var i = 0; i < 1000; i++) i < 100 ? 5 : (i < 200 ? 128 : 252)];
    final stats = PageStats.fromRgba(_gray(px))!;
    expect(ChapterLevels.decide([stats, stats]), isNull);
  });

  test('one dark splash page does not decide the chapter', () {
    final faded = PageStats.fromRgba(_gray([for (var i = 0; i < 1000; i++) i < 100 ? 70 : 225]))!;
    final dark = PageStats.fromRgba(_gray([for (var i = 0; i < 1000; i++) i < 900 ? 10 : 200]))!;
    expect(ChapterLevels.decide([faded, faded, dark]), isNotNull);
  });

  test('grey full-bleed page with a few pure white bubbles is still restored', () {
    // 5% ink at 20, 20% dark tone at 100, 45% mid grey at 190, 25% light grey at 217, 5% pure white bubbles.
    final px = [
      for (var i = 0; i < 2000; i++)
        i < 100 ? 20 : (i < 500 ? 100 : (i < 1400 ? 190 : (i < 1900 ? 217 : 255))),
    ];
    final stats = PageStats.fromRgba(_gray(px))!;
    final levels = ChapterLevels.decide([stats, stats, stats])!;
    expect(levels.white, lessThan(235));
    final m = levels.matrix;
    expect(m[0] * 190 + m[4], greaterThan(190));
  });

  test('force applies a boost even to a page that looks healthy', () {
    final px = [for (var i = 0; i < 1000; i++) i < 100 ? 5 : (i < 200 ? 128 : 250)];
    final stats = PageStats.fromRgba(_gray(px))!;
    expect(ChapterLevels.decide([stats]), isNull);
    final forced = ChapterLevels.decide([stats], force: true)!;
    expect(forced.white, lessThanOrEqualTo(232));
    final m = forced.matrix;
    expect(m[0] * 200 + m[4], greaterThan(200));
  });

  test('healthy chapter with solid black and white paper is left alone', () {
    final px = [for (var i = 0; i < 2000; i++) i < 200 ? 0 : (i < 500 ? 120 : 255)];
    final stats = PageStats.fromRgba(_gray(px))!;
    expect(ChapterLevels.decide([stats, stats, stats]), isNull);
  });

  test('blacks that never get black mark a chapter as faded even with white paper', () {
    final px = [for (var i = 0; i < 2000; i++) i < 200 ? 45 : (i < 500 ? 140 : 252)];
    final stats = PageStats.fromRgba(_gray(px))!;
    final levels = ChapterLevels.decide([stats, stats, stats])!;
    expect(levels.black, 45);
  });
}

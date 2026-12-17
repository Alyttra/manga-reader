import 'dart:math' as math;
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

  test('force on a healthy page changes it only slightly', () {
    final px = [for (var i = 0; i < 1000; i++) i < 100 ? 5 : (i < 200 ? 128 : 250)];
    final stats = PageStats.fromRgba(_gray(px))!;
    expect(ChapterLevels.decide([stats]), isNull);
    final forced = ChapterLevels.decide([stats], force: true)!;
    // Almost no stretch and almost no curve: scaled down by how faded the page measured.
    expect(forced.white, greaterThan(245));
    expect(forced.gamma, lessThan(1.05));
    final m = forced.matrix;
    expect(m[0] * 200 + m[4], closeTo(200, 6));
  });

  test('lost range: 0 for a healthy page, about 0.3 for a typical faded scan', () {
    expect(ChapterLevels.lostRange(0, 255), 0);
    expect(ChapterLevels.lostRange(48, 226), closeTo(0.30, 0.01));
    expect(ChapterLevels.lostRange(49, 205), closeTo(0.39, 0.01));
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

  test('tone curve: black stays black, paper stays white, mid-greys get darker', () {
    const levels = ChapterLevels(black: 48, white: 226, saturation: 1.0);
    final (b, w) = levels.curveLevels;
    double apply(double v) {
      final t = ((v - b) / (w - b)).clamp(0.0, 1.0).toDouble();
      return t <= 0.04045 ? t / 12.92 : math.pow((t + 0.055) / 1.055, 2.4).toDouble();
    }

    expect(apply(48), lessThan(0.05));
    expect(apply(226), greaterThan(0.97));
    final mid = (137 - 48) / (226 - 48); // linear stretch would give 0.5
    expect(apply(137), lessThan(mid));
    expect(levels.filters.length, 2);
  });

  test('a healthy page forced on is drawn with levels only, and the matrix is the identity', () {
    final levels = ChapterLevels.decide([
      PageStats.fromRgba(_gray([for (var i = 0; i < 2000; i++) i < 200 ? 0 : (i < 500 ? 120 : 255)]))!,
    ], force: true)!;
    expect(levels.filters.length, 1);
    final m = levels.matrix;
    expect(m[0] * 120 + m[4], closeTo(120, 1));
    expect(m[0] * 255 + m[4], closeTo(255, 1));
  });

  test('a typical faded scan still gets the curve', () {
    const levels = ChapterLevels(black: 48, white: 226, saturation: 1.0, gamma: 1.3);
    expect(levels.filters.length, 2);
  });

  test('shader formula: a healthy page is returned exactly, a faded one is stretched and deepened', () {
    final healthy = ChapterLevels.decide([
      PageStats.fromRgba(_gray([for (var i = 0; i < 2000; i++) i < 200 ? 0 : (i < 500 ? 120 : 255)]))!,
    ], force: true)!;
    for (final c in [0.0, 0.1, 0.47, 0.8, 1.0]) {
      expect(healthy.mapChannel(c), closeTo(c, 1e-9));
    }
    expect(healthy.shaderUniforms, [0, 1, 1, 1]);
    const faded = ChapterLevels(black: 48, white: 226, saturation: 1.0, gamma: 1.3);
    expect(faded.mapChannel(48 / 255), closeTo(0, 1e-9));
    expect(faded.mapChannel(226 / 255), closeTo(1, 1e-9));
    expect(faded.mapChannel(137 / 255), lessThan(0.5)); // plain stretch would give 0.5
  });
}

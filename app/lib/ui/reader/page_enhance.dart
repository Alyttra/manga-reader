import 'dart:async';
import 'dart:math' as math;
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/widgets.dart';

import '../../core/net_image.dart';
import '../../models/models.dart';

/// Brightness statistics of one sampled page.
class PageStats {
  const PageStats({required this.darkest, required this.white, required this.saturation});

  /// Darkest real tone on the page (0.3rd percentile of brightness, 0..255). A healthy scan
  /// has solid black (about 0); a faded one never gets darker than ~20 or more.
  final double darkest;

  /// Paper tone: the 75th percentile of brightness (0..255). A healthy page is mostly bright
  /// paper (~250); a faded or grey-paper scan sits well below that.
  final double white;

  /// Mean colourfulness, 0 for pure grayscale, up to 1.
  final double saturation;

  /// Reads an RGBA thumbnail. Runs on a background isolate in the reader (see
  /// [PageEnhance]), never on the UI thread.
  static PageStats? fromRgba(Uint8List rgba) {
    final n = rgba.length ~/ 4;
    if (n < 64) return null;
    final hist = List<int>.filled(256, 0);
    var sat = 0.0;
    var counted = 0;
    for (var i = 0; i < n; i++) {
      final r = rgba[i * 4], g = rgba[i * 4 + 1], b = rgba[i * 4 + 2];
      final lum = (0.299 * r + 0.587 * g + 0.114 * b).round();
      hist[lum]++;
      final mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
      final mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
      if (mx > 24) {
        sat += (mx - mn) / mx;
        counted++;
      }
    }
    double pct(double p) {
      final target = n * p;
      var acc = 0;
      for (var v = 0; v < 256; v++) {
        acc += hist[v];
        if (acc >= target) return v.toDouble();
      }
      return 255;
    }

    return PageStats(darkest: pct(0.003), white: pct(0.75), saturation: counted == 0 ? 0 : sat / counted);
  }
}

/// How to restore one chapter: a levels stretch (and a touch of saturation for colour).
/// Decided once for the whole chapter, then applied as a GPU colour matrix: no pixels are
/// touched on the CPU and nothing is re-decoded.
class ChapterLevels {
  const ChapterLevels({required this.black, required this.white, required this.saturation, this.gamma = 1.3});

  final double black;
  final double white;
  final double saturation;

  /// Strength of the mid-grey curve: 1.0 (none) for a healthy page, growing with [lostRange].
  final double gamma;

  /// The part of the full 0..255 range the artwork does not use: 0 when black is at 0 and
  /// paper at 255 (nothing to restore), about 0.3 for a typical faded scan. One objective
  /// measure drives everything: the stretch restores exactly this range and the mid-grey
  /// curve is 1 + lostRange, so a healthy page comes out unchanged even when forced on.
  static double lostRange(double darkest, double paper) => (1 - (paper - darkest) / 255).clamp(0.0, 0.5).toDouble();

  /// Median of the sampled pages (robust against a blank page or a dark splash page), or
  /// null when the chapter already looks fine and should be left untouched.
  /// With [force] the "does it look faded?" check is skipped and the stretch is applied
  /// whatever the page looks like (the reader's manual "Boost contrast" switch).
  static ChapterLevels? decide(List<PageStats> samples, {bool force = false}) {
    if (samples.isEmpty) return null;
    double median(List<double> v) {
      final s = List<double>.from(v)..sort();
      return s[s.length ~/ 2];
    }

    final black = median([for (final s in samples) s.darkest]);
    final white = median([for (final s in samples) s.white]);
    final sat = median([for (final s in samples) s.saturation]);
    if (!force && !looksFaded(black, white)) return null;
    // Never stretch from a black point above 70 or a white point below 170 (that would be a
    // genuinely dark or grey page, not a faded one). The white point is the measured paper
    // tone itself, so a page with real white paper is not stretched at all.
    final b = black.clamp(0.0, 70.0);
    var w = white.clamp(170.0, 255.0);
    if (w - b < 40) return null;
    // Never stretch by more than 1.7x (2x when forced), so screentone detail is not crushed.
    final cap = force ? 2.0 : 1.7;
    if (255 / (w - b) > cap) w = b + 255 / cap;
    final lost = lostRange(black, white);
    return ChapterLevels(
      black: b,
      white: w,
      saturation: sat > 0.15 ? 1 + math.min(0.15, lost / 2) : 1.0,
      gamma: 1 + lost,
    );
  }

  /// A chapter is faded when its blacks never get properly black, or its paper is grey.
  static bool looksFaded(double darkest, double paper) => darkest > 28 || paper < 235;

  /// 4x5 colour matrix: out = saturation(levels(in)).
  List<double> get matrix => _matrixFor(black, white);

  List<double> _matrixFor(double black, double white) {
    final s = 255.0 / (white - black);
    final o = -black * s;
    const lr = 0.2126, lg = 0.7152, lb = 0.0722;
    final a = saturation;
    final r = [lr * (1 - a) + a, lg * (1 - a), lb * (1 - a)];
    final g = [lr * (1 - a), lg * (1 - a) + a, lb * (1 - a)];
    final b = [lr * (1 - a), lg * (1 - a), lb * (1 - a) + a];
    return [
      r[0] * s, r[1] * s, r[2] * s, 0, o, //
      g[0] * s, g[1] * s, g[2] * s, 0, o,
      b[0] * s, b[1] * s, b[2] * s, 0, o,
      0, 0, 0, 1, 0,
    ];
  }

  /// Tone curve that deepens the mid-greys (gamma 1.3 on top of the levels stretch). A colour
  /// matrix is straight-line only, so the curve is made by following a levels matrix with the
  /// engine's sRGB-to-linear step (a power curve), with the matrix's black and white points
  /// chosen so the two together land on "levels, then gamma 1.3".
  static const double curveGamma = 1.3;

  /// The engine's sRGB-to-linear step, sampled once (1025 points) so the search below is cheap.
  static final List<double> _decTable = [
    for (var i = 0; i <= 1024; i++)
      (i / 1024) <= 0.04045 ? (i / 1024) / 12.92 : math.pow(((i / 1024) + 0.055) / 1.055, 2.4).toDouble(),
  ];
  static double _dec(double v) => _decTable[(v.clamp(0.0, 1.0) * 1024).round()];

  /// The intended look at brightness [x] (0..1): the levels stretch, then the curve.
  double _target(double x) => math.pow(((x * 255 - black) / (white - black)).clamp(0.0, 1.0), gamma).toDouble();

  /// Best black and white points (0..255) for the matrix in front of the power curve, and the
  /// largest remaining difference from the intended look (0..1).
  (double, double, double) get curveFit {
    final xs = [for (var i = 0; i < 64; i++) i / 63];
    final target = [for (final x in xs) _target(x)];
    var best = double.infinity;
    var bb = 0.0, bw = 1.0, plain = 0.0;
    for (var i = 0; i <= 60; i++) {
      final fb = -0.1 + 0.5 * i / 60;
      for (var j = 0; j <= 60; j++) {
        final fw = 0.6 + 0.5 * j / 60;
        var err = 0.0, raw = 0.0;
        for (var k = 0; k < xs.length; k++) {
          final y = _dec((xs[k] - fb) / (fw - fb));
          final d = (y - target[k]).abs();
          if (d > raw) raw = d;
          // Blacks matter most: errors near black count three times.
          final w3 = d * (target[k] < 0.15 ? 3 : 1);
          if (w3 > err) err = w3;
        }
        if (err < best) {
          best = err;
          bb = fb;
          bw = fw;
          plain = raw;
        }
      }
    }
    return (bb * 255, bw * 255, plain);
  }

  /// Black and white points (0..255) of the matrix that goes in front of the power curve.
  (double, double) get curveLevels {
    final (b, w, _) = curveFit;
    return (b, w);
  }

  ColorFilter get filter => ColorFilter.matrix(matrix);

  /// What the reader draws with, applied in order. Usually the levels matrix then the power
  /// curve. But the curve can only be approximated with the engine's built-in steps, and for
  /// a page that barely needs it (or where the fit is poor) the approximation is further off
  /// than not applying a curve at all, so then only the levels stretch is used. That is what
  /// keeps a healthy page unchanged.
  List<ColorFilter> get filters {
    final levelsOnly = [ColorFilter.matrix(matrix)];
    if (gamma - 1 < 0.02) return levelsOnly;
    final (b, w, fitErr) = curveFit;
    var levelsErr = 0.0;
    for (var i = 0; i < 64; i++) {
      final x = i / 63;
      final plain = ((x * 255 - black) / (white - black)).clamp(0.0, 1.0);
      final d = (plain - _target(x)).abs();
      if (d > levelsErr) levelsErr = d;
    }
    if (levelsErr <= fitErr) return levelsOnly;
    return [ColorFilter.matrix(_matrixFor(b, w)), const ColorFilter.srgbToLinearGamma()];
  }

  /// The exact formula the shader applies to one colour channel (0..1) of a grey pixel:
  /// levels stretch, then the curve. For testing, and as the single definition of the look.
  double mapChannel(double c) => math.pow(((c * 255 - black) / (white - black)).clamp(0.0, 1.0), gamma).toDouble();

  /// Uniform values for boost.frag after the size: black, white, gamma, saturation.
  List<double> get shaderUniforms => [black / 255, white / 255, gamma, saturation];
}

/// A chapter's restoration, ready to draw: the exact shader where the engine supports it,
/// otherwise the approximate colour filters.
class Enhancement {
  Enhancement(this.levels, this.shader);

  final ChapterLevels levels;
  final ui.ImageFilter? shader;

  /// Only worked out (it is a search) when the shader is not available.
  late final List<ColorFilter> fallback = levels.filters;

  Widget apply(Widget child) {
    final s = shader;
    if (s != null) return ImageFiltered(imageFilter: s, child: child);
    // The first filter is the innermost, so it is applied to the picture first.
    for (final f in fallback) {
      child = ColorFiltered(colorFilter: f, child: child);
    }
    return child;
  }
}

enum _Mode { auto, on, off }

/// Per-chapter restoration of faded scans. A chapter is either all faded or not, so a few
/// sampled pages decide for the whole chapter. Nothing is remembered between chapters or
/// launches: each chapter is judged on its own, and you can override it from the reader menu.
class PageEnhance {
  static final Map<String, Enhancement?> _byUrl = {};
  static final Map<String, Future<void>> _running = {};
  static final Map<String, String> _status = {};
  static final Map<String, List<PageStats>> _samples = {}; // samples per chapter, for the status text
  static final Map<String, _Mode> _mode = {}; // keyed by the chapter's first page url

  /// Bumped when a chapter's decision changes, so pages already on screen can repaint.
  static final ValueNotifier<int> changes = ValueNotifier(0);

  /// Filter for this page's chapter, or null (not analysed yet, or not applied).
  static Enhancement? filterFor(String url) => _byUrl[url];

  /// True while this chapter's pages are being altered (by auto-detect or by you).
  static bool isOn(String url) => _byUrl[url] != null;

  /// True when the chapter was switched on by hand, even if the Settings toggle is off.
  static bool isForced(String url) => _modeOf(url) == _Mode.on;

  static final Map<String, String> _chapterOf = {};
  static _Mode _modeOf(String url) => _mode[_chapterOf[url] ?? url] ?? _Mode.auto;

  /// What was decided for this page's chapter, for the reader's menu.
  static String statusFor(String url) => _status[url] ?? 'Not checked yet';

  /// Samples up to 3 pages spread across the chapter and records one decision for all of
  /// its pages. Pixels are read on a background isolate.
  static Future<void> analyze(List<PageRef> pages) {
    if (pages.isEmpty) return Future.value();
    final key = pages.first.url;
    for (final p in pages) {
      _chapterOf[p.url] = key;
    }
    if (_mode[key] == _Mode.off) return Future.value();
    return _running.putIfAbsent(key, () => _analyze(pages, _mode[key] == _Mode.on));
  }

  /// The reader's switch: on forces the stretch for this chapter, off removes it. Only this
  /// chapter, only for this session.
  static Future<void> setOn(List<PageRef> pages, bool on) async {
    if (pages.isEmpty) return;
    final key = pages.first.url;
    for (final p in pages) {
      _chapterOf[p.url] = key;
    }
    if (on) {
      _mode[key] = _Mode.on;
      _running.remove(key);
      await (_running[key] = _analyze(pages, true));
    } else {
      _mode[key] = _Mode.off;
      // Say what auto-detect itself thought, not just that you turned it off.
      final seen = _samples[key];
      final String note;
      if (seen == null || seen.isEmpty) {
        note = 'Off';
      } else {
        final d = seen.map((e) => e.darkest).reduce((a, b) => a + b) / seen.length;
        final w = seen.map((e) => e.white).reduce((a, b) => a + b) / seen.length;
        final fine = ChapterLevels.decide(seen) == null;
        note = fine
            ? 'Judged fine, left as is (darkest ${d.round()}, paper ${w.round()})'
            : 'Judged faded, but you turned it off (darkest ${d.round()}, paper ${w.round()})';
      }
      for (final p in pages) {
        _byUrl[p.url] = null;
        _status[p.url] = note;
      }
      changes.value++;
    }
  }

  static Future<void> _analyze(List<PageRef> pages, bool force) async {
    // Sample 3 pages. If none could be read (slow network, a page still queued behind other
    // downloads), try again with other pages before giving up.
    final n = pages.length;
    var ok = <PageStats>[];
    for (final set in [
      [n ~/ 4, n ~/ 2, n * 3 ~/ 4],
      [n ~/ 3, n - 1, 0],
    ]) {
      final picks = set.toSet().toList();
      final stats = await Future.wait([for (final i in picks) _stats(pages[i])]);
      ok = [for (final s in stats) ?s];
      if (ok.isNotEmpty) break;
    }
    _samples[pages.first.url] = ok;
    final levels = ChapterLevels.decide(ok, force: force);
    final f = levels == null ? null : await _enhancement(levels);
    final String note;
    if (ok.isEmpty) {
      note = 'Could not read the pages to measure them';
    } else {
      final d = ok.map((e) => e.darkest).reduce((a, b) => a + b) / ok.length;
      final w = ok.map((e) => e.white).reduce((a, b) => a + b) / ok.length;
      final seen = 'darkest ${d.round()}, paper ${w.round()}';
      if (levels == null) {
        note = 'Looks fine, left as is ($seen)';
      } else {
        note = '${force ? 'Boosted by you' : 'Faded, boosted automatically'} ($seen)';
      }
    }
    for (final p in pages) {
      _byUrl[p.url] = f;
      _status[p.url] = note;
    }
    // A failed read is not a decision: let the next try (reopening the chapter, or the
    // switch) measure again instead of reusing the failure.
    if (ok.isEmpty) _running.remove(pages.first.url);
    changes.value++;
  }

  /// Kept in its own method on purpose: a closure made inside the image callback would drag
  /// the image, the completer and the stream along to the isolate, which cannot send them
  /// ("unsendable object") and so every read failed. Here the closure holds only the bytes.
  static Future<PageStats?> _measure(TransferableTypedData bytes) =>
      Isolate.run(() => PageStats.fromRgba(bytes.materialize().asUint8List()));

  static ui.FragmentProgram? _program;
  static Future<void>? _programLoad;

  /// Loads the shader once. Any failure just leaves [_program] null, and the colour-filter
  /// fallback is used.
  static Future<void> _loadProgram() => _programLoad ??= () async {
    try {
      if (!ui.ImageFilter.isShaderFilterSupported) return;
      _program = await ui.FragmentProgram.fromAsset('shaders/boost.frag');
    } catch (e) {
      debugPrint('boost shader unavailable, using colour filters: $e');
    }
  }();

  static Future<Enhancement> _enhancement(ChapterLevels levels) async {
    await _loadProgram();
    ui.ImageFilter? shader;
    final program = _program;
    if (program != null) {
      try {
        final fs = program.fragmentShader();
        // Slots 0 and 1 are the size, which the engine fills in.
        final u = levels.shaderUniforms;
        for (var i = 0; i < u.length; i++) {
          fs.setFloat(2 + i, u[i]);
        }
        shader = ui.ImageFilter.shader(fs);
      } catch (e) {
        debugPrint('boost shader failed, using colour filters: $e');
      }
    }
    return Enhancement(levels, shader);
  }

  static Future<PageStats?> _stats(PageRef p) async {
    final c = Completer<PageStats?>();
    final stream = NetImage.sized(p.url, headers: p.headers, width: 512).resolve(ImageConfiguration.empty);
    late ImageStreamListener l;
    l = ImageStreamListener(
      (info, _) async {
        stream.removeListener(l);
        try {
          final data = await info.image.toByteData(format: ui.ImageByteFormat.rawRgba);
          if (data == null) {
            c.complete(null);
          } else {
            // Count the pixels on a background isolate so the UI thread never does it.
            final bytes = TransferableTypedData.fromList([data.buffer.asUint8List()]);
            c.complete(await _measure(bytes));
          }
        } catch (_) {
          c.complete(null);
        } finally {
          info.dispose();
        }
      },
      onError: (_, _) {
        stream.removeListener(l);
        c.complete(null);
      },
    );
    stream.addListener(l);
    return c.future.timeout(const Duration(seconds: 45), onTimeout: () {
      stream.removeListener(l);
      return null;
    });
  }
}

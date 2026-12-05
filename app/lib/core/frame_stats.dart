import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Measures how smooth the app is running: frames drawn, how many missed the screen's
/// deadline (a "dropped" frame is a visible stutter), and the slowest frame.
class FrameStats extends ChangeNotifier {
  FrameStats._() {
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }
  static final FrameStats instance = FrameStats._();

  int frames = 0;
  int dropped = 0;
  double worstMs = 0;
  double _sumMs = 0;
  DateTime _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);

  /// Frame budget in ms for the current display (8.3 ms at 120 Hz, 16.7 ms at 60 Hz).
  double get budgetMs {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final hz = views.isEmpty ? 60.0 : views.first.display.refreshRate;
    return 1000 / (hz <= 0 ? 60 : hz);
  }

  double get refreshHz => 1000 / budgetMs;
  double get averageMs => frames == 0 ? 0 : _sumMs / frames;
  double get droppedPercent => frames == 0 ? 0 : dropped * 100 / frames;

  void _onTimings(List<FrameTiming> timings) {
    final budget = budgetMs;
    for (final t in timings) {
      // A frame stutters if either the build (UI thread) or the drawing (raster thread)
      // takes longer than one screen refresh.
      final build = t.buildDuration.inMicroseconds / 1000;
      final raster = t.rasterDuration.inMicroseconds / 1000;
      final ms = build > raster ? build : raster;
      frames++;
      _sumMs += ms;
      if (ms > budget) dropped++;
      if (ms > worstMs) worstMs = ms;
    }
    // Update the on-screen meter at most twice a second so it costs nothing while scrolling.
    final now = DateTime.now();
    if (now.difference(_lastNotify).inMilliseconds >= 500) {
      _lastNotify = now;
      notifyListeners();
    }
  }

  void reset() {
    frames = 0;
    dropped = 0;
    worstMs = 0;
    _sumMs = 0;
    notifyListeners();
  }

  String summary() =>
      '${refreshHz.round()} Hz screen\n'
      'Frames drawn: $frames\n'
      'Dropped: $dropped (${droppedPercent.toStringAsFixed(1)}%)\n'
      'Average frame: ${averageMs.toStringAsFixed(1)} ms (budget ${budgetMs.toStringAsFixed(1)} ms)\n'
      'Slowest frame: ${worstMs.toStringAsFixed(0)} ms';
}

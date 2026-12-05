import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/frame_stats.dart';

/// Live smoothness readout. Green: under 1% dropped frames. Tap to reset.
class PerfBadge extends StatelessWidget {
  const PerfBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final s = FrameStats.instance;
    // Its own layer, so updating the numbers never repaints the pages behind it.
    return RepaintBoundary(
      child: ListenableBuilder(
        listenable: s,
        builder: (context, _) {
          final pct = s.droppedPercent;
          final color = pct < 1 ? Colors.lightGreenAccent : (pct < 3 ? Colors.amberAccent : Colors.redAccent);
          return GestureDetector(
            onTap: s.reset,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: color, width: 1.5),
              ),
              child: Text(
                '${s.refreshHz.round()} Hz · dropped ${s.dropped} of ${s.frames} '
                '(${pct.toStringAsFixed(1)}%) · slowest ${s.worstMs.toStringAsFixed(0)} ms',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: color,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Scrolls [controller] at a fixed speed for [seconds], measuring every frame, then shows
/// the result. Same speed every run, so numbers compare across devices and builds.
Future<void> runSpeedTest(BuildContext context, ScrollController controller, {int seconds = 15}) async {
  if (!controller.hasClients) return;
  const pxPerSecond = 2400.0; // a brisk continuous scroll
  final stats = FrameStats.instance;
  final start = controller.offset;
  final done = Future<void>.delayed(Duration(seconds: seconds));
  stats.reset();
  final ticker = Ticker((elapsed) {
    if (!controller.hasClients) return;
    final p = controller.position;
    final target = start + elapsed.inMicroseconds / 1e6 * pxPerSecond;
    p.jumpTo(target.clamp(p.minScrollExtent, p.maxScrollExtent));
  }, debugLabel: 'speed test')..start();
  await done;
  ticker.dispose();
  if (!context.mounted) return;
  final text = stats.summary();
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Speed test result'),
      content: Text(text),
      actions: [
        TextButton(
          onPressed: () => Clipboard.setData(ClipboardData(text: text)),
          child: const Text('Copy'),
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    ),
  );
}

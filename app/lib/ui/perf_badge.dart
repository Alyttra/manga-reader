import 'package:material_ui/material_ui.dart';

import '../core/frame_stats.dart';

/// Small live readout of smoothness. Green: under 1% dropped frames. Tap to reset.
class PerfBadge extends StatelessWidget {
  const PerfBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final s = FrameStats.instance;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        final pct = s.droppedPercent;
        final color = pct < 1 ? Colors.lightGreenAccent : (pct < 3 ? Colors.amberAccent : Colors.redAccent);
        return GestureDetector(
          onTap: s.reset,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: color.withValues(alpha: 0.7)),
            ),
            child: DefaultTextStyle(
              style: const TextStyle(
                fontSize: 12,
                fontFeatures: [FontFeature.tabularFigures()],
                color: Colors.white,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${s.refreshHz.round()} Hz screen',
                    style: TextStyle(color: color, fontWeight: FontWeight.w700),
                  ),
                  Text('Dropped ${s.dropped} of ${s.frames} (${pct.toStringAsFixed(1)}%)'),
                  Text('Avg ${s.averageMs.toStringAsFixed(1)} ms · worst ${s.worstMs.toStringAsFixed(0)} ms'),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

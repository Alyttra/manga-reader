import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/gamepad.dart';

/// Calibrates the controller: three quick steps, each learned from what you press.
class ControllerPage extends StatefulWidget {
  const ControllerPage({super.key});

  @override
  State<ControllerPage> createState() => _ControllerPageState();
}

class _ControllerPageState extends State<ControllerPage> {
  StreamSubscription<PadEvent>? _sub;
  String _controller = 'No controller seen yet.';
  int _step = 0; // 0 stick up, 1 next-page buttons, 2 previous-page buttons, 3 done
  final _next = <String>{}, _prev = <String>{};
  String _last = 'Nothing yet. Pair the controller in iPad Settings › Bluetooth, then press a button.';

  static const _prompts = [
    'Hold the Joy-Con the way you read, then push the stick firmly toward the top of the screen.',
    'Press every button you want for NEXT page, then tap Done.',
    'Press every button you want for PREVIOUS page, then tap Done.',
    'All set. Try them in the reader.',
  ];

  @override
  void initState() {
    super.initState();
    _sub = Gamepad.rawEvents.listen((e) {
      if (!mounted) return;
      if (e.info != null) {
        _controller = e.info!;
      } else if (e.isStick) {
        _last = 'Stick: x ${e.x.toStringAsFixed(2)}, y ${e.y.toStringAsFixed(2)}';
        final q = stickQuarter(e.x, e.y, threshold: 0.8);
        if (_step == 0 && q != null) {
          padRotation = q;
          _step = 1;
        }
      } else {
        _last = 'Button: ${e.name}';
        final n = e.name!;
        if (n != 'menu' && n != 'button menu') {
          if (_step == 1) _next.add(n);
          if (_step == 2 && !_next.contains(n)) _prev.add(n);
        }
      }
      setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Controller')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text('Step ${_step < 3 ? _step + 1 : 3} of 3', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(_prompts[_step], style: const TextStyle(fontSize: 16)),
          const SizedBox(height: 16),
          Text('Last input: $_last'),
          const SizedBox(height: 8),
          Text('Controller: $_controller', style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 16),
          if (_step == 1 || _step == 2) ...[
            Text('Chosen: ${(_step == 1 ? _next : _prev).isEmpty ? 'none yet' : (_step == 1 ? _next : _prev).join(', ')}'),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: (_step == 1 ? _next : _prev).isEmpty
                  ? null
                  : () => setState(() {
                        if (_step == 1) {
                          padForwardButtons = Set.of(_next);
                          _step = 2;
                        } else {
                          padBackButtons = Set.of(_prev);
                          _step = 3;
                        }
                      }),
              child: const Text('Done'),
            ),
            const SizedBox(height: 16),
          ],
          OutlinedButton(onPressed: () => setState(() { _step = 0; _next.clear(); _prev.clear(); }), child: const Text('Start over')),
          const SizedBox(height: 16),
          const Text('In the reader: the stick flicks pages (or scrolls in Scroll mode), and the menu button shows the controls.'),
        ],
      ),
    );
  }
}

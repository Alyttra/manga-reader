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
  int _step = 0; // 0 stick up, 1 next-page button, 2 previous-page button, 3 done
  String _last = 'Nothing yet. Pair the controller in iPad Settings › Bluetooth, then press a button.';

  static const _prompts = [
    'Hold the Joy-Con the way you read, then push the stick firmly toward the top of the screen.',
    'Press the button you want for NEXT page.',
    'Press the button you want for PREVIOUS page.',
    'All set. Try them in the reader.',
  ];

  @override
  void initState() {
    super.initState();
    _sub = Gamepad.rawEvents.listen((e) {
      if (!mounted) return;
      if (e.isStick) {
        _last = 'Stick: x ${e.x.toStringAsFixed(2)}, y ${e.y.toStringAsFixed(2)}';
        final q = stickQuarter(e.x, e.y, threshold: 0.8);
        if (_step == 0 && q != null) {
          padRotation = q;
          _step = 1;
        }
      } else {
        _last = 'Button: ${e.name}';
        if (_step == 1 && e.name != 'menu') {
          padForwardButton = e.name!;
          _step = 2;
        } else if (_step == 2 && e.name != 'menu' && e.name != padForwardButton) {
          padBackButton = e.name!;
          _step = 3;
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
          const SizedBox(height: 16),
          OutlinedButton(onPressed: () => setState(() => _step = 0), child: const Text('Start over')),
          const SizedBox(height: 16),
          const Text('In the reader: the stick flicks pages (or scrolls in Scroll mode), and the menu button shows the controls.'),
        ],
      ),
    );
  }
}

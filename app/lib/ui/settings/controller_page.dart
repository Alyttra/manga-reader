import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/gamepad.dart';

/// Calibrates the controller: hold it the way you read, push the stick up.
class ControllerPage extends StatefulWidget {
  const ControllerPage({super.key});

  @override
  State<ControllerPage> createState() => _ControllerPageState();
}

class _ControllerPageState extends State<ControllerPage> {
  StreamSubscription<PadEvent>? _sub;
  String _last = 'Nothing yet. Pair the controller in iPad Settings › Bluetooth, then press a button.';
  String? _done;

  @override
  void initState() {
    super.initState();
    _sub = Gamepad.rawEvents.listen((e) {
      if (!mounted) return;
      if (e.isStick) {
        final q = stickQuarter(e.x, e.y, threshold: 0.8);
        if (q != null) {
          padRotation = q;
          setState(() => _done = 'Saved. Pushing that way now counts as up.');
        }
        return;
      }
      setState(() => _last = 'Button: ${e.name}');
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
          const Text('Hold the Joy-Con the way you read, then push the stick firmly toward the top of the screen.', style: TextStyle(fontSize: 16)),
          const SizedBox(height: 16),
          Text(_done ?? 'Waiting for the stick…', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 16),
          Text(_last),
          const SizedBox(height: 16),
          OutlinedButton(onPressed: () => setState(() { padRotation = 0; _done = 'Reset.'; }), child: const Text('Reset')),
          const SizedBox(height: 16),
          const Text('In the reader: the bottom or right button goes forward, the top or left button goes back, the stick flicks pages (or scrolls in Scroll mode), and the menu button shows the controls.'),
        ],
      ),
    );
  }
}

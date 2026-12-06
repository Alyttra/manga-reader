import 'package:material_ui/material_ui.dart';

import '../../services/feedback.dart';

class FeedbackPage extends StatefulWidget {
  const FeedbackPage({super.key});
  @override
  State<FeedbackPage> createState() => _FeedbackPageState();
}

class _FeedbackPageState extends State<FeedbackPage> {
  final _text = TextEditingController();
  String _type = 'bug';
  bool _sending = false;
  String? _error;
  bool _sent = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final size = MediaQuery.sizeOf(context);
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await FeedbackService.send(type: _type, text: _text.text, screenSize: '${size.width.round()}x${size.height.round()}');
      if (mounted) setState(() => _sent = true);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Send feedback')),
      body: _sent
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.check_circle_outline, size: 48, color: scheme.primary),
                  const SizedBox(height: 12),
                  const Text('Thank you! Your feedback was sent.', style: TextStyle(fontSize: 16)),
                  const SizedBox(height: 16),
                  FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
                ]),
              ),
            )
          : ListView(padding: const EdgeInsets.all(16), children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'bug', label: Text('Bug'), icon: Icon(Icons.bug_report_outlined)),
                  ButtonSegment(value: 'idea', label: Text('Idea'), icon: Icon(Icons.lightbulb_outline)),
                ],
                selected: {_type},
                onSelectionChanged: (s) => setState(() => _type = s.first),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _text,
                minLines: 6,
                maxLines: 12,
                maxLength: FeedbackService.maxLength,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  hintText: _type == 'bug' ? 'What went wrong? What were you doing, and which title or site?' : 'What would make the app better?',
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Sent with your report: app version, device type and OS, and the screen you were on (${FeedbackService.screen}). No account details or library.',
                style: TextStyle(fontSize: 12, color: scheme.outline),
              ),
              if (_error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(_error!, style: TextStyle(color: scheme.error))),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _sending || _text.text.trim().isEmpty || !FeedbackService.available ? null : _send,
                child: _sending ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Send'),
              ),
              if (!FeedbackService.available)
                Padding(padding: const EdgeInsets.only(top: 8), child: Text('Feedback is not set up in this build.', style: TextStyle(color: scheme.error))),
            ]),
    );
  }
}

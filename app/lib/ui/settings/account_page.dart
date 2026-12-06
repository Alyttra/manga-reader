import 'package:material_ui/material_ui.dart';

import '../../services/account.dart';
import '../../services/firebase_config.dart';
import '../../services/sync.dart';

/// Settings › Account and sync. Optional: without an account everything stays on this device.
class AccountPage extends StatelessWidget {
  const AccountPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Account and sync')),
      body: ListenableBuilder(
        listenable: Listenable.merge([Account.instance, Sync.instance]),
        builder: (context, _) {
          if (!FirebaseConfig.ready) {
            return const Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                "Accounts aren't switched on in this build yet. Your library is saved on this device, "
                'and Settings › Backup and restore still works.',
              ),
            );
          }
          return Account.instance.signedIn ? const _SignedIn() : const _SignInForm();
        },
      ),
    );
  }
}

void _toast(BuildContext context, String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

class _SignedIn extends StatelessWidget {
  const _SignedIn();

  String _ago(DateTime? t) {
    if (t == null) return 'Not yet';
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'Just now';
    if (d.inHours < 1) return '${d.inMinutes} min ago';
    if (d.inDays < 1) return '${d.inHours} h ago';
    return '${d.inDays} days ago';
  }

  Future<String?> _ask(BuildContext context, String title, String label, {bool secret = false}) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          obscureText: secret,
          autocorrect: false,
          decoration: InputDecoration(labelText: label),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Save')),
        ],
      ),
    );
  }

  Future<void> _run(BuildContext context, Future<void> Function() f, String done) async {
    try {
      await f();
      if (context.mounted) _toast(context, done);
    } on AccountException catch (e) {
      if (context.mounted) _toast(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = Account.instance.info!;
    final s = Sync.instance;
    return ListView(
      children: [
        ListTile(
          leading: Icon(a.provider == 'google.com' ? Icons.account_circle : Icons.person),
          title: Text(a.displayName),
          subtitle: Text(a.provider == 'google.com' ? 'Google account' : (a.hasRealEmail ? a.email : 'No email added')),
        ),
        const Divider(),
        ListTile(
          title: const Text('Last synced'),
          subtitle: s.error != null
              ? Text(s.error!, style: TextStyle(color: Theme.of(context).colorScheme.error))
              : (s.busy && s.stage.isNotEmpty ? Text(s.stage) : null),
          trailing: s.busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(_ago(s.lastSynced)),
        ),
        ListTile(leading: const Icon(Icons.sync), title: const Text('Sync now'), onTap: s.busy ? null : s.sync),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Text(
            'Syncs when the app opens, closes or comes back. Titles, progress, statuses, folders, '
            'settings and presets are merged per title, so nothing read on either device is lost.',
            style: TextStyle(fontSize: 13, color: Colors.white60),
          ),
        ),
        if (a.provider == 'password') ...[
          const Divider(),
          if (!a.hasRealEmail)
            ListTile(
              leading: const Icon(Icons.alternate_email),
              title: const Text('Add an email for password resets'),
              onTap: () async {
                final e = await _ask(context, 'Add email', 'Email');
                if (e == null || e.trim().isEmpty || !context.mounted) return;
                await _run(context, () => Account.instance.addEmail(e), 'Check your inbox and tap the link to confirm.');
              },
            ),
          ListTile(
            leading: const Icon(Icons.password),
            title: const Text('Change password'),
            onTap: () async {
              final p = await _ask(context, 'New password', 'Password', secret: true);
              if (p == null || p.isEmpty || !context.mounted) return;
              await _run(context, () => Account.instance.changePassword(p), 'Password changed.');
            },
          ),
        ],
        const Divider(),
        ListTile(
          leading: const Icon(Icons.logout),
          title: const Text('Sign out'),
          subtitle: const Text('Your library stays on this device.'),
          onTap: () => Account.instance.signOut(),
        ),
      ],
    );
  }
}

class _SignInForm extends StatefulWidget {
  const _SignInForm();
  @override
  State<_SignInForm> createState() => _SignInFormState();
}

class _SignInFormState extends State<_SignInForm> {
  bool _create = false;
  bool _busy = false;
  final _login = TextEditingController();
  final _password = TextEditingController();
  final _email = TextEditingController();

  @override
  void dispose() {
    _login.dispose();
    _password.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _go(Future<void> Function() f, [String? done]) async {
    setState(() => _busy = true);
    try {
      await f();
      if (mounted && done != null) _toast(context, done);
    } on AccountException catch (e) {
      if (mounted) _toast(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const Text(
          'Sign in to keep your library the same on your iPad and Android. Optional: without an account '
          'everything stays on this device.',
        ),
        const SizedBox(height: 16),
        SegmentedButton<bool>(
          segments: const [
            ButtonSegment(value: false, label: Text('Sign in')),
            ButtonSegment(value: true, label: Text('Create account')),
          ],
          selected: {_create},
          onSelectionChanged: (v) => setState(() => _create = v.first),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _login,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.none,
          decoration: InputDecoration(labelText: _create ? 'Username' : 'Username or email'),
        ),
        TextField(controller: _password, obscureText: true, decoration: const InputDecoration(labelText: 'Password')),
        if (_create)
          TextField(
            controller: _email,
            autocorrect: false,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Email (optional)', helperText: 'Only used to reset a forgotten password.'),
          ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _busy
              ? null
              : () => _go(
                  () => _create
                      ? Account.instance.createWithUsername(username: _login.text, password: _password.text, email: _email.text)
                      : Account.instance.signInWithPassword(_login.text, _password.text),
                ),
          child: Text(_create ? 'Create account' : 'Sign in'),
        ),
        if (!_create)
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    if (_login.text.trim().isEmpty) {
                      _toast(context, 'Type your username or email first.');
                      return;
                    }
                    _go(() => Account.instance.sendPasswordReset(_login.text), 'Reset link sent. Check your email.');
                  },
            child: const Text('Forgot password?'),
          ),
        if (FirebaseConfig.googleReady) ...[
          const SizedBox(height: 12),
          const Row(
            children: [
              Expanded(child: Divider()),
              Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('or')),
              Expanded(child: Divider()),
            ],
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _go(Account.instance.signInWithGoogle),
            icon: const Icon(Icons.account_circle),
            label: const Text('Continue with Google'),
          ),
        ],
        if (_busy) const Padding(padding: EdgeInsets.only(top: 16), child: Center(child: CircularProgressIndicator())),
      ],
    );
  }
}

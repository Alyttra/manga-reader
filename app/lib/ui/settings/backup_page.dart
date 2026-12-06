import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../services/backup.dart';

/// Settings › Backup and restore: export to a file, import from one, and the automatic daily copies.
class BackupPage extends StatefulWidget {
  const BackupPage({super.key});
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  List<File>? _auto;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final files = await Backup.autoBackups();
    if (mounted) setState(() => _auto = files);
  }

  void _toast(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _export(BuildContext anchor) async {
    final box = anchor.findRenderObject() as RenderBox?;
    final origin = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    setState(() => _busy = true);
    try {
      final f = await Backup.exportFile();
      await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'application/json')], sharePositionOrigin: origin));
    } catch (e) {
      _toast('Export failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickAndImport() async {
    final picked = await FilePicker.pickFiles(type: FileType.any);
    final path = picked.firstOrNull?.path;
    if (path == null) return;
    await _import(File(path));
  }

  Future<void> _import(File file) async {
    Map<String, dynamic> b;
    try {
      b = Backup.parse(await file.readAsString());
    } catch (e) {
      _toast(e is FormatException ? e.message : 'Could not read that file');
      return;
    }
    if (!mounted) return;
    final mode = await _confirm(Backup.summarize(b));
    if (mode == null) return;
    setState(() => _busy = true);
    try {
      await Backup.apply(b, mode);
      _toast(mode == ImportMode.merge ? 'Backup merged into your library' : 'Library restored from backup');
    } catch (e) {
      _toast('Import failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
      _refresh();
    }
  }

  Future<ImportMode?> _confirm(BackupSummary s) => showModalBottomSheet<ImportMode>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Import backup', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text([
              if (s.created != null) 'Made ${_when(s.created!)}',
              '${s.saved} saved titles, ${s.folders} folders, ${s.chaptersRead} chapters read',
              if (s.parts.isNotEmpty) 'Also includes: ${s.parts.join(', ')}',
            ].join('\n')),
            const SizedBox(height: 16),
            FilledButton(onPressed: () => Navigator.pop(ctx, ImportMode.merge), child: const Text('Merge with my library')),
            const SizedBox(height: 4),
            Text(
              'Keeps everything on this device and adds what the backup has. For each title, the further-along reading spot wins.',
              style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.outline),
            ),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: () => Navigator.pop(ctx, ImportMode.replace), child: const Text('Replace my library')),
            const SizedBox(height: 4),
            Text(
              'Makes this device exactly match the backup. Your current library is saved as an automatic backup first.',
              style: TextStyle(fontSize: 12, color: Theme.of(ctx).colorScheme.outline),
            ),
          ],
        ),
      ),
    ),
  );

  static String _when(DateTime d) {
    String two(int n) => n.toString().padLeft(2, '0');
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    return '${d.year}-${two(d.month)}-${two(d.day)} at $h:${two(d.minute)} ${d.hour < 12 ? 'AM' : 'PM'}';
  }

  String _label(File f) {
    final name = f.uri.pathSegments.last;
    final when = _when(f.statSync().modified);
    if (name.startsWith('before-import')) return 'Before import · $when';
    if (name.startsWith('daily')) return 'Daily · $when';
    return when;
  }

  @override
  Widget build(BuildContext context) {
    final auto = _auto;
    return Scaffold(
      appBar: AppBar(title: const Text('Backup and restore')),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(
          children: [
            if (_busy) const LinearProgressIndicator(),
            Builder(
              builder: (anchor) => ListTile(
                leading: const Icon(Icons.ios_share),
                title: const Text('Export backup'),
                subtitle: const Text('Save to Files, Google Drive, OneDrive…'),
                onTap: () => _export(anchor),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.file_open_outlined),
              title: const Text('Import backup'),
              subtitle: const Text('From a Mio backup file'),
              onTap: _pickAndImport,
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                'A backup holds every title you saved or opened, statuses, folders, read chapters and your exact page, '
                'reader choices per title, all settings, Discover presets and the Updates list. Downloaded chapter images are not included.',
                style: TextStyle(fontSize: 12),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 24, 16, 4),
              child: Text(
                'Automatic backups',
                style: TextStyle(fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.primary),
              ),
            ),
            if (auto == null)
              const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()))
            else if (auto.isEmpty)
              const ListTile(title: Text('None yet. One is made each day you use the app.'))
            else
              for (final f in auto)
                ListTile(
                  title: Text(_label(f)),
                  trailing: const Text('Restore'),
                  onTap: () => _import(f),
                ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              child: Text(
                'The last ${Backup.keepDaily} days are kept on this device${Platform.isIOS ? ' (Files › On My iPad › Mio Manga › Backups)' : ''}. '
                'They are lost if the app is deleted, so export one somewhere safe now and then.',
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

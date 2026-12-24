import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../core/http.dart';
import '../core/image_store.dart';
import '../models/models.dart';
import '../services/chapter_service.dart';
import '../services/library_jobs.dart';
import '../services/library_store.dart';
import '../sources/source.dart';
import 'settings/account_page.dart';
import 'settings/backup_page.dart';
import 'settings/controller_page.dart';
import 'settings/feedback_page.dart';
import 'settings/manual_import_page.dart';
import 'widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final store = LibraryStore.instance;
  int? _cacheBytes;
  int? _downloadBytes;
  String _version = '';

  static const _languages = [
    ('en', 'English'), ('es-la', 'Spanish (LatAm)'), ('es', 'Spanish'), ('pt-br', 'Portuguese (BR)'), ('fr', 'French'),
    ('de', 'German'), ('it', 'Italian'), ('ru', 'Russian'), ('id', 'Indonesian'), ('vi', 'Vietnamese'),
  ];

  @override
  void initState() {
    super.initState();
    ImageStore.instance.diskUsage().then((b) => mounted ? setState(() => _cacheBytes = b) : null);
    DownloadManager.instance.diskUsage().then((b) => mounted ? setState(() => _downloadBytes = b) : null);
    PackageInfo.fromPlatform().then((p) => mounted ? setState(() => _version = '${p.version} (${p.buildNumber})') : null);
  }

  void _set(void Function(AppSettings s) change) {
    change(store.settings);
    store.settingsChanged();
  }

  static String _bytes(int b) {
    if (b < 1 << 20) return '${(b / 1024).toStringAsFixed(0)} KB';
    if (b < 1 << 30) return '${(b / (1 << 20)).toStringAsFixed(0)} MB';
    return '${(b / (1 << 30)).toStringAsFixed(1)} GB';
  }

  Widget _section(String title) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
    child: Text(title, style: TextStyle(fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.primary)),
  );

  Widget _footer(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
    child: Text(text, style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.outline)),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final st = store.settings;
        return Scaffold(
          appBar: AppBar(title: const Text('Settings')),
          body: ListView(
            children: [
              ListTile(
                leading: const Icon(Icons.public),
                title: const Text('Sources'),
                trailing: Text('${st.enabledOrder.length} of ${SourceRegistry.all.length} on'),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SourcesPage())),
              ),
              _footer('Turn sites on or off, set which one wins, and test which ones work.'),
              _section('Language and content'),
              ListTile(
                title: const Text('Chapter language (MangaDex)'),
                trailing: DropdownButton<String>(
                  value: st.language,
                  underline: const SizedBox.shrink(),
                  items: [for (final l in _languages) DropdownMenuItem(value: l.$1, child: Text(l.$2))],
                  onChanged: (v) => _set((s) => s.language = v ?? s.language),
                ),
              ),
              SwitchListTile(title: const Text('Show ecchi titles'), value: st.showSuggestive, onChanged: (v) => _set((s) => s.showSuggestive = v)),
              SwitchListTile(title: const Text('Show mature titles'), value: st.showErotica, onChanged: (v) => _set((s) => s.showErotica = v)),
              SwitchListTile(title: const Text('Show R18 titles'), value: st.showPornographic, onChanged: (v) => _set((s) => s.showPornographic = v)),
              SwitchListTile(
                title: const Text('Data saver (smaller MangaDex images)'),
                value: st.dataSaver,
                onChanged: (v) => _set((s) => s.dataSaver = v),
              ),
              _section('Reading'),
              ListTile(
                title: const Text('Swipe direction (all swiped titles)'),
                trailing: SegmentedButton<PageDirection>(
                  segments: [for (final d in PageDirection.values) ButtonSegment(value: d, label: Text(d.label))],
                  selected: {st.pageDirection},
                  onSelectionChanged: (v) => _set((s) => s.pageDirection = v.first),
                ),
              ),
              ListTile(
                title: Text('Vertical scroll page width: ${(st.stripWidth * 100).round()}%'),
                subtitle: Slider(
                  value: st.stripWidth,
                  min: 0.4,
                  max: 1.0,
                  divisions: 12,
                  onChanged: (v) => _set((s) => s.stripWidth = v),
                ),
              ),
              ListTile(
                title: Text('Vertical scroll sensitivity: ${st.stripSensitivity.toStringAsFixed(1)}x'),
                subtitle: Slider(
                  value: st.stripSensitivity,
                  min: 1.0,
                  max: 4.0,
                  divisions: 30,
                  onChanged: (v) => _set((s) => s.stripSensitivity = (v * 10).round() / 10),
                ),
              ),
              SwitchListTile(
                title: const Text('Drag sideways to scroll'),
                subtitle: const Text('In vertical mode, dragging left or right also scrolls '),
                value: st.stripSideDrag,
                onChanged: (v) => _set((s) => s.stripSideDrag = v),
              ),
              if (st.stripSideDrag)
                ListTile(
                  title: const Text('Sideways drag direction'),
                  trailing: SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: false, label: Text('Left = forward')),
                      ButtonSegment(value: true, label: Text('Right = forward')),
                    ],
                    selected: {st.stripSideDragRight},
                    onSelectionChanged: (v) => _set((s) => s.stripSideDragRight = v.first),
                  ),
                ),
              ListTile(
                title: Text('Preload ${st.preloadPages} pages ahead'),
                trailing: _stepper(st.preloadPages, 2, 30, (v) => _set((s) => s.preloadPages = v)),
              ),
              SwitchListTile(
                title: const Text('Preload the next chapter'),
                value: st.preloadNextChapter,
                onChanged: (v) => _set((s) => s.preloadNextChapter = v),
              ),
              SwitchListTile(
                title: const Text('Restore faded scans'),
                subtitle: const Text('Detects washed-out chapters and restores their contrast. Judged once per chapter.'),
                value: st.enhanceFaded,
                onChanged: (v) => _set((s) => s.enhanceFaded = v),
              ),
              ListTile(
                title: Text(st.downloadAhead == 0 ? 'Download ahead: off' : 'Download ${st.downloadAhead} chapters ahead'),
                trailing: _stepper(st.downloadAhead, 0, 10, (v) => _set((s) => s.downloadAhead = v)),
              ),
              ListTile(
                title: const Text('Controller'),
                subtitle: const Text('Calibrate a Joy-Con for how you hold it'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const ControllerPage())),
              ),
              _footer(
                'Each title remembers scroll or swipe on its own. Manhwa, manhua and webtoons start in vertical scroll; manga start in swipe. Press and hold while reading to show the controls.',
              ),
              _section('Storage'),
              ListTile(title: const Text('Page cache'), subtitle: const Text('Kept under 500 MB; oldest pages are removed first'), trailing: Text(_cacheBytes == null ? '…' : _bytes(_cacheBytes!))),
              ListTile(
                title: const Text('Clear page cache', style: TextStyle(color: Colors.red)),
                onTap: () async {
                  await ImageStore.instance.clear();
                  final b = await ImageStore.instance.diskUsage();
                  if (mounted) setState(() => _cacheBytes = b);
                },
              ),
              ListTile(
                title: const Text('Downloads'),
                subtitle: Text(_downloadBytes == null ? '…' : _bytes(_downloadBytes!)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DownloadsPage())),
              ),
              _footer('Downloaded chapters are separate from the page cache and are kept until you delete them in Downloads (automatic ones are cleaned up once read).'),
              _section('Account'),
              ListTile(
                title: const Text('Account and sync'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AccountPage())),
              ),
              _footer('Optional. Sign in to keep your library the same on every device.'),
              _section('Backup'),
              ListTile(
                title: const Text('Backup and restore'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const BackupPage())),
              ),
              _footer('Your library, progress, folders and settings, saved to a file. A copy is also made automatically every day.'),
              ListTile(
                title: const Text('Manual Library Import'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ManualImportPage())),
              ),
              _footer("Coming from another app? Search each title and type the chapter you're on."),
              _section('About'),
              ListTile(
                leading: const Icon(Icons.rate_review_outlined),
                title: const Text('Send feedback'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const FeedbackPage())),
              ),
              ListTile(title: const Text('Version'), trailing: Text(_version)),
              ListTile(title: const Text('Saved manga'), trailing: Text('${store.library.length}')),
              const SizedBox(height: 40),
            ],
          ),
        );
      },
    );
  }

  Widget _stepper(int value, int min, int max, ValueChanged<int> onChanged) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton(icon: const Icon(Icons.remove), onPressed: value > min ? () => onChanged(value - 1) : null),
      IconButton(icon: const Icon(Icons.add), onPressed: value < max ? () => onChanged(value + 1) : null),
    ],
  );
}

/// Turn sites on and off, drag to set priority, test them, fix addresses, unlock browser checks.
class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key});
  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  final store = LibraryStore.instance;
  final Map<SourceID, (bool, String)> _health = {};
  bool _checking = false;
  int _checked = 0;
  SourceID? _capturing;

  Future<void> _checkAll() async {
    setState(() {
      _checking = true;
      _checked = 0;
      _health.clear();
    });
    store.applySettings();
    final ids = store.settings.enabledOrder;
    await Future.wait(
      ids.map((id) async {
        final src = SourceRegistry.source(id)!;
        (bool, String) h;
        try {
          var r = await withTimeout(20, () => src.search('one piece'));
          if (r.isEmpty) r = await withTimeout(20, () => src.search('the'));
          if (r.isEmpty) r = await withTimeout(20, () => src.search('a'));
          h = r.isEmpty ? (false, 'Site answered, but no titles could be read. Its layout may have changed.') : (true, 'Working (${r.length} results)');
        } catch (e) {
          h = (false, describe(e));
        }
        if (!mounted) return;
        setState(() {
          _health[id] = h;
          _checked++;
        });
      }),
    );
    if (mounted) setState(() => _checking = false);
  }

  /// Runs a search and copies the raw page the site sent, so it can be shared for debugging.
  Future<void> _capture(SourceID id) async {
    final src = SourceRegistry.source(id)!;
    setState(() => _capturing = id);
    String note;
    try {
      final r = await withTimeout(25, () => src.search('one piece'));
      note = 'results: ${r.length}';
    } catch (e) {
      note = 'error: ${describe(e)}';
    }
    final page = Http.lastPages[Uri.parse(src.baseUrl).host];
    final text = '<!-- source: $id\n url: ${page?.$1 ?? src.baseUrl}\n $note -->\n${page?.$2 ?? '(no page was received)'}';
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _capturing = null);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Test page from ${src.name} copied ($note). Paste it to Claude.')));
  }

  Future<void> _editAddress(SourceID id) async {
    final src = SourceRegistry.source(id)!;
    final t = await askText(
      context,
      title: 'Site address',
      initial: src.baseUrl,
      hint: 'https://example.com',
      message: "Enter the site's current address. Leave empty to use the built-in one.",
    );
    if (t == null) return;
    var v = t.trim();
    while (v.endsWith('/')) {
      v = v.substring(0, v.length - 1);
    }
    if (v.isNotEmpty && !v.startsWith('http')) v = 'https://$v';
    if (v.isEmpty || v == src.defaultBaseUrl) {
      store.settings.domainOverrides.remove(id);
    } else {
      store.settings.domainOverrides[id] = v;
    }
    _health.remove(id);
    store.settingsChanged();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([store, SourceStats.instance]),
      builder: (context, _) {
        final st = store.settings;
        final order = st.fullOrder;
        final cs = Theme.of(context).colorScheme;
        return Scaffold(
          appBar: AppBar(title: const Text('Sources')),
          body: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: _checking
                    ? Column(
                        children: [
                          Text('Testing sources: $_checked of ${st.enabledOrder.length}'),
                          const SizedBox(height: 4),
                          LinearProgressIndicator(value: _checked / (st.enabledOrder.isEmpty ? 1 : st.enabledOrder.length)),
                        ],
                      )
                    : FilledButton.icon(onPressed: _checkAll, icon: const Icon(Icons.health_and_safety_outlined), label: const Text('Test all enabled sources')),
              ),
              SwitchListTile(
                title: const Text('Auto-pick best quality'),
                subtitle: const Text('Checks one sample page per site and group, once per title, and reads the sharpest copy first. Your own picks always win.'),
                value: st.autoQuality,
                onChanged: (v) {
                  st.autoQuality = v;
                  store.settingsChanged();
                },
              ),
              if (st.manualOrder)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.auto_graph),
                    label: const Text('Let my source swaps sort this list'),
                    onPressed: () {
                      st.manualOrder = false;
                      st.sourceOrder = SourceRegistry.defaultOrder;
                      store.settingsChanged();
                    },
                  ),
                )
              else if (st.sourceSwaps.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text(
                    'Sorted by your source swaps: sites you keep switching to move up, sites you keep leaving move down. Drag to set your own order.',
                    style: TextStyle(fontSize: 12, color: cs.outline),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  'Drag to set priority: higher sources win when several have the same chapter. HTTP 403 means the site wants a browser check: tap ⋯ then Unlock. "No longer exists" means the site moved: tap ⋯ then Change address.',
                  style: TextStyle(fontSize: 12, color: cs.outline),
                ),
              ),
              Expanded(
                child: ReorderableListView.builder(
                  itemCount: order.length,
                  onReorderItem: (from, to) {
                    final o = [...order];
                    final x = o.removeAt(from);
                    o.insert(to.clamp(0, o.length), x);
                    st.sourceOrder = o;
                    st.manualOrder = true;
                    store.settingsChanged();
                  },
                  itemBuilder: (context, i) {
                    final id = order[i];
                    final src = SourceRegistry.source(id)!;
                    final enabled = !st.disabledSources.contains(id);
                    final speed = SourceStats.instance.summary(id);
                    final h = _health[id];
                    return ListTile(
                      key: ValueKey(id),
                      leading: Switch(
                        value: enabled,
                        onChanged: (on) {
                          on ? st.disabledSources.remove(id) : st.disabledSources.add(id);
                          store.settingsChanged();
                        },
                      ),
                      title: Row(
                        children: [
                          Text(src.name),
                          if (src.isAdult) const Padding(padding: EdgeInsets.only(left: 6), child: Text('18+', style: TextStyle(color: Colors.red, fontSize: 11, fontWeight: FontWeight.bold))),
                        ],
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(Uri.parse(src.baseUrl).host + (st.domainOverrides[id] != null ? ' (custom)' : ''), style: const TextStyle(fontSize: 12)),
                          if (speed != null) Text('${SourceStats.instance.isSlow(id) ? '🐢 Slow · ' : ''}$speed', style: const TextStyle(fontSize: 12)),
                          if (_capturing == id) const Text('Fetching a test page…', style: TextStyle(fontSize: 12)),
                          if (h != null) Text(h.$2, maxLines: 3, style: TextStyle(fontSize: 12, color: h.$1 ? Colors.green : Colors.red)),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!src.isApi)
                            PopupMenuButton<String>(
                              onSelected: (v) {
                                switch (v) {
                                  case 'unlock':
                                    Navigator.push(context, MaterialPageRoute(builder: (_) => SiteBrowserPage(source: id)));
                                  case 'address':
                                    _editAddress(id);
                                  case 'reset':
                                    st.domainOverrides.remove(id);
                                    store.settingsChanged();
                                  case 'capture':
                                    _capture(id);
                                }
                              },
                              itemBuilder: (_) => [
                                const PopupMenuItem(value: 'unlock', child: Text('Unlock (open site)')),
                                const PopupMenuItem(value: 'address', child: Text('Change address')),
                                if (st.domainOverrides[id] != null) const PopupMenuItem(value: 'reset', child: Text('Use built-in address')),
                                const PopupMenuItem(value: 'capture', child: Text('Copy test page for Claude')),
                              ],
                            ),
                          ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// Opens a site in a real browser view, so you can pass its browser check; the cookies it earns
/// are then used by the app's own requests.
class SiteBrowserPage extends StatelessWidget {
  const SiteBrowserPage({super.key, required this.source});
  final SourceID source;

  @override
  Widget build(BuildContext context) {
    final src = SourceRegistry.source(source)!;
    final url = Uri.parse('${src.baseUrl}/');
    return Scaffold(
      appBar: AppBar(
        title: Text(src.name),
        actions: [
          TextButton(
            onPressed: () async {
              await WebFetcher.copyCookies(url);
              if (context.mounted) Navigator.pop(context);
            },
            child: const Text('Done'),
          ),
        ],
      ),
      body: Column(
        children: [
          const Padding(
            padding: EdgeInsets.all(12),
            child: Text('If the site shows a check ("Just a moment…", a checkbox), complete it, then tap Done.'),
          ),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(url: WebUri.uri(url)),
              initialSettings: InAppWebViewSettings(userAgent: Http.safariUA),
              onLoadStop: (_, _) => WebFetcher.copyCookies(url),
            ),
          ),
        ],
      ),
    );
  }
}

String _chapterLabel(String key) => double.tryParse(key) != null ? 'Chapter $key' : key;
int _chapterOrder(String a, String b) =>
    (double.tryParse(a) ?? double.infinity).compareTo(double.tryParse(b) ?? double.infinity);

/// One row per downloaded series (cover, title, chapter count). Tap to manage its chapters, or use
/// Select to delete whole series at once.
class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  final downloads = DownloadManager.instance;
  final store = LibraryStore.instance;
  bool _selecting = false;
  final Set<String> _picked = {};

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final ids = downloads.downloaded.entries.where((e) => e.value.isNotEmpty).map((e) => e.key).toList()
          ..sort((a, b) => (store.series[a]?.title ?? downloads.titles[a] ?? a).compareTo(store.series[b]?.title ?? downloads.titles[b] ?? b));
        _picked.removeWhere((id) => !ids.contains(id));
        final cs = Theme.of(context).colorScheme;
        return Scaffold(
          appBar: AppBar(
            title: Text(_selecting ? '${_picked.length} selected' : 'Downloads'),
            actions: [
              if (ids.isNotEmpty)
                TextButton(
                  onPressed: () => setState(() {
                    _selecting = !_selecting;
                    _picked.clear();
                  }),
                  child: Text(_selecting ? 'Done' : 'Select'),
                ),
              if (!_selecting)
                TextButton(
                  onPressed: () async {
                    final n = [for (final id in ids) ...downloads.readDeletable(store, id)].length;
                    if (n == 0) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No read chapters to delete (the 2 latest read are kept).')));
                      return;
                    }
                    if (await confirm(context, 'Delete $n read chapters?', message: 'The 2 latest read chapters of each title are kept for context.', action: 'Delete read', destructive: true)) {
                      downloads.deleteRead(store);
                    }
                  },
                  child: const Text('Delete read'),
                ),
            ],
          ),
          bottomNavigationBar: _selecting
              ? Material(
                  elevation: 8,
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(
                        children: [
                          TextButton(
                            onPressed: () => setState(() => _picked.length == ids.length ? _picked.clear() : _picked.addAll(ids)),
                            child: Text(_picked.length == ids.length ? 'Clear' : 'Select all'),
                          ),
                          const Spacer(),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(backgroundColor: Colors.red),
                            onPressed: _picked.isEmpty
                                ? null
                                : () async {
                                    final n = _picked.length;
                                    if (await confirm(context, 'Delete downloads of $n series?', message: 'Every downloaded chapter of the selected series is removed.', action: 'Delete', destructive: true)) {
                                      for (final id in _picked.toList()) {
                                        await downloads.deleteAll(id);
                                      }
                                      if (mounted) setState(_picked.clear);
                                    }
                                  },
                            icon: const Icon(Icons.delete_outline),
                            label: Text('Delete (${_picked.length})'),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : null,
          body: ListView(
            children: [
              if (ids.isNotEmpty)
                FutureBuilder<int>(
                  key: ValueKey(downloads.downloaded.values.fold<int>(0, (a, b) => a + b.length)),
                  future: downloads.diskUsage(),
                  builder: (context, snap) => Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(
                      snap.hasData ? '${ids.length} series · using ${_SettingsPageState._bytes(snap.data!)} on this device' : 'Counting…',
                      style: TextStyle(color: cs.outline),
                    ),
                  ),
                ),
              if (downloads.queue.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Text('Downloading (${downloads.queue.length} in queue)', style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              for (final j in downloads.queue.take(5))
                ListTile(
                  title: Text('${j.seriesTitle} · ${j.chapter.displayTitle}', maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: j.error != null
                      ? Text(j.error!, style: const TextStyle(color: Colors.red))
                      : LinearProgressIndicator(value: j.total == 0 ? null : j.progress),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (j.total > 0) Text('${j.done}/${j.total}', style: const TextStyle(fontSize: 12)),
                      if (j.error != null) IconButton(icon: const Icon(Icons.refresh), onPressed: () => downloads.retry(j)),
                      IconButton(icon: const Icon(Icons.close), onPressed: () => downloads.cancel(j)),
                    ],
                  ),
                ),
              if (downloads.queue.length > 5)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text('…and ${downloads.queue.length - 5} more', style: TextStyle(color: cs.outline)),
                ),
              if (ids.isEmpty && downloads.queue.isEmpty)
                const EmptyState(
                  icon: Icons.download_outlined,
                  title: 'No downloads',
                  message: 'Tap the download icon next to a chapter, or turn on Download ahead in Settings.',
                ),
              for (final id in ids) _seriesRow(id, cs),
            ],
          ),
        );
      },
    );
  }

  Widget _seriesRow(String id, ColorScheme cs) {
    final s = store.series[id];
    final count = downloads.downloaded[id]?.length ?? 0;
    final read = downloads.readDeletable(store, id).length;
    final picked = _picked.contains(id);
    return ListTile(
      selected: _selecting && picked,
      leading: _selecting
          ? Checkbox(value: picked, onChanged: (_) => setState(() => picked ? _picked.remove(id) : _picked.add(id)))
          : SizedBox(width: 44, height: 62, child: CoverImage(url: s?.coverUrl, source: s?.coverSource, radius: 4)),
      title: Text(s?.title ?? downloads.titles[id] ?? id, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text('$count chapter${count == 1 ? '' : 's'} downloaded${read > 0 ? ' · $read read' : ''}'),
      trailing: _selecting ? null : const Icon(Icons.chevron_right),
      onTap: _selecting
          ? () => setState(() => picked ? _picked.remove(id) : _picked.add(id))
          : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DownloadedSeriesPage(seriesId: id))),
      onLongPress: _selecting
          ? null
          : () => setState(() {
              _selecting = true;
              _picked.add(id);
            }),
    );
  }
}

/// The downloaded chapters of one series: tick any number and delete them, or use the quick picks.
class DownloadedSeriesPage extends StatefulWidget {
  const DownloadedSeriesPage({super.key, required this.seriesId});
  final String seriesId;

  @override
  State<DownloadedSeriesPage> createState() => _DownloadedSeriesPageState();
}

class _DownloadedSeriesPageState extends State<DownloadedSeriesPage> {
  final downloads = DownloadManager.instance;
  final store = LibraryStore.instance;
  final Set<String> _picked = {};
  int? _anchor;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final id = widget.seriesId;
        final s = store.series[id];
        final keys = (downloads.downloaded[id] ?? <String>{}).toList()..sort(_chapterOrder);
        _picked.removeWhere((k) => !keys.contains(k));
        final cs = Theme.of(context).colorScheme;
        bool isRead(String k) => s?.readChapters.contains(k) ?? false;
        void select(bool Function(String) test) => setState(() {
              _picked
                ..clear()
                ..addAll(keys.where(test));
            });
        return Scaffold(
          appBar: AppBar(
            title: Text(_picked.isEmpty ? (s?.title ?? downloads.titles[id] ?? 'Downloads') : '${_picked.length} selected', maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
          bottomNavigationBar: Material(
            elevation: 8,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          ActionChip(label: const Text('All'), onPressed: () => select((_) => true)),
                          const SizedBox(width: 6),
                          ActionChip(label: const Text('Read'), onPressed: () => select(isRead)),
                          const SizedBox(width: 6),
                          ActionChip(label: const Text('Read (keep latest 2)'), onPressed: () => select(downloads.readDeletable(store, id).contains)),
                          const SizedBox(width: 6),
                          ActionChip(label: const Text('Unread'), onPressed: () => select((k) => !isRead(k))),
                          const SizedBox(width: 6),
                          ActionChip(label: const Text('Clear'), onPressed: () => setState(_picked.clear)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(backgroundColor: Colors.red),
                        onPressed: _picked.isEmpty
                            ? null
                            : () async {
                                final n = _picked.length;
                                if (await confirm(context, 'Delete $n downloaded chapters?', message: 'They can be downloaded again later.', action: 'Delete', destructive: true)) {
                                  for (final k in _picked.toList()) {
                                    await downloads.delete(id, k);
                                  }
                                  if (mounted) setState(_picked.clear);
                                }
                              },
                        icon: const Icon(Icons.delete_outline),
                        label: Text('Delete (${_picked.length})'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          body: keys.isEmpty
              ? const EmptyState(icon: Icons.download_outlined, title: 'No downloads', message: 'Nothing downloaded for this title.')
              : ListView.builder(
                  itemCount: keys.length,
                  itemBuilder: (context, i) {
                    final k = keys[i];
                    final picked = _picked.contains(k);
                    return CheckboxListTile(
                      dense: true,
                      value: picked,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(_chapterLabel(k), style: TextStyle(color: isRead(k) ? cs.outline : null)),
                      subtitle: isRead(k) ? const Text('Read') : null,
                      onChanged: (_) => setState(() {
                        picked ? _picked.remove(k) : _picked.add(k);
                        _anchor = i;
                      }),
                      secondary: GestureDetector(
                        // Long-press the right side to pick everything from the last tapped chapter to here.
                        onLongPress: () => setState(() {
                          final a = _anchor ?? i;
                          for (var x = a < i ? a : i; x <= (a < i ? i : a); x++) {
                            _picked.add(keys[x]);
                          }
                          _anchor = i;
                        }),
                        child: const Icon(Icons.linear_scale, size: 20),
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

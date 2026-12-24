import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:material_ui/material_ui.dart';

import 'core/kv.dart';
import 'services/feedback.dart';
import 'services/backup.dart';
import 'services/history_store.dart';
import 'core/image_store.dart';
import 'services/library_jobs.dart';
import 'services/library_store.dart';
import 'services/manual_import.dart';
import 'services/sync.dart';
import 'ui/library_page.dart';
import 'ui/search_page.dart';
import 'ui/settings_page.dart';
import 'ui/updates_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Portrait only, on every device.
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  // Android phones often start apps at 60 Hz; ask for the screen's fastest rate.
  if (Platform.isAndroid) {
    try {
      await FlutterDisplayMode.setHighRefreshRate();
    } catch (_) {}
  }
  // Room for about 15 decoded full-screen pages; pages far behind you are let go.
  PaintingBinding.instance.imageCache
    ..maximumSizeBytes = 250 << 20
    ..maximumSize = 400;
  await KV.init();
  await LibraryStore.instance.load();
  await HistoryStore.instance.load();
  Backup.register(
    'history',
    BackupPart(
      export: HistoryStore.instance.toJson,
      import: (j, mode) async {
        if (mode == ImportMode.replace) HistoryStore.instance.clear();
        await HistoryStore.instance.mergeJson(j);
      },
    ),
  );
  await DownloadManager.instance.init();
  Backup.start();
  DownloadManager.instance.sweep(LibraryStore.instance);
  ImageStore.instance.trim();
  Sync.instance.start();
  runApp(const MioApp());
}

class MioApp extends StatelessWidget {
  const MioApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mio Manga',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFFB9A3E3), brightness: Brightness.dark),
        // Apple-style scrolling feel (bounce, flick) on every device.
        platform: TargetPlatform.iOS,
      ),
      home: const RootPage(),
    );
  }
}

/// Library · Updates · Search · Downloads · Settings, each tab keeping its own page stack.
class RootPage extends StatefulWidget {
  const RootPage({super.key});
  @override
  State<RootPage> createState() => _RootPageState();
}

class _RootPageState extends State<RootPage> with WidgetsBindingObserver {
  int _tab = 0;
  static const _tabNames = ['Library', 'Updates', 'Search', 'Downloads', 'Settings'];
  final _navKeys = List.generate(5, (_) => GlobalKey<NavigatorState>());
  final _built = <int>{0};

  static const _pages = <Widget>[LibraryPage(), UpdatesPage(), SearchPage(), DownloadsPage(), SettingsPage()];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    LibraryUpdater.instance.checkIfStale();
    ManualImport.instance.resumePending();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      LibraryUpdater.instance.checkIfStale();
      DownloadManager.instance.sweep(LibraryStore.instance);
      ImageStore.instance.trim();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      LibraryStore.instance.save();
      HistoryStore.instance.save();
      KV.flush();
    }
  }

  Widget _tabNavigator(int i) => Navigator(
    key: _navKeys[i],
    onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => _pages[i]),
  );

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final nav = _navKeys[_tab].currentState;
        if (nav != null && nav.canPop()) nav.pop();
      },
      child: Scaffold(
        body: IndexedStack(
          index: _tab,
          children: [for (var i = 0; i < 5; i++) _built.contains(i) ? _tabNavigator(i) : const SizedBox.shrink()],
        ),
        bottomNavigationBar: ListenableBuilder(
          listenable: LibraryStore.instance,
          builder: (context, _) {
            final unseen = LibraryStore.instance.unseenUpdateCount;
            return NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: (i) {
                if (i == _tab) {
                  _navKeys[i].currentState?.popUntil((r) => r.isFirst);
                } else {
                  if (i == 4) FeedbackService.screen = _tabNames[_tab];
                  setState(() {
                    _tab = i;
                    _built.add(i);
                  });
                }
              },
              destinations: [
                const NavigationDestination(icon: Icon(Icons.collections_bookmark_outlined), label: 'Library'),
                NavigationDestination(
                  icon: Badge(isLabelVisible: unseen > 0, label: Text('$unseen'), child: const Icon(Icons.notifications_none)),
                  label: 'Updates',
                ),
                const NavigationDestination(icon: Icon(Icons.search), label: 'Search'),
                const NavigationDestination(icon: Icon(Icons.download_outlined), label: 'Downloads'),
                const NavigationDestination(icon: Icon(Icons.settings_outlined), label: 'Settings'),
              ],
            );
          },
        ),
      ),
    );
  }
}

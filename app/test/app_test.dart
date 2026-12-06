import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/core/kv.dart';
import 'package:mangareader/main.dart';
import 'package:mangareader/models/models.dart';
import 'package:mangareader/services/library_jobs.dart';
import 'package:mangareader/services/library_store.dart';
import 'package:mangareader/ui/series_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _FakePaths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => '$root/support';
  @override
  Future<String?> getApplicationDocumentsPath() async => '$root/docs';
  @override
  Future<String?> getApplicationCachePath() async => '$root/cache';
}

void main() {
  late Directory root;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('mio');
    PathProviderPlatform.instance = _FakePaths(root.path);
    await Directory('${root.path}/support').create(recursive: true);
    // A library saved by the Swift app: imported on first launch, never written.
    final swift = File('${root.path}/support/library.json');
    await swift.writeAsString(jsonEncode({
      'series': [
        {
          'id': 'mangadex:abc',
          'title': 'Imported Title',
          'inLibrary': true,
          'readStatus': 'reading',
          'links': [
            {'source': 'mangadex', 'ref': 'abc', 'title': 'Imported Title'},
          ],
          'dateAdded': 786000000,
        },
      ],
      'settings': {'pageDirection': 'ltr'},
      'folders': [
        {'id': 'f1', 'name': 'Favourites', 'seriesIDs': ['mangadex:abc']},
      ],
    }));
    await KV.init();
    await LibraryStore.instance.load();
    await DownloadManager.instance.init();
  });

  test('Swift library is imported once and left untouched', () async {
    final store = LibraryStore.instance;
    expect(store.importedFromSwift, 1);
    expect(store.library.single.title, 'Imported Title');
    expect(store.settings.pageDirection, PageDirection.ltr);
    expect(store.folders.single.name, 'Favourites');
    expect(File('${root.path}/support/mio_library.json').existsSync(), isTrue);
    final swift = jsonDecode(File('${root.path}/support/library.json').readAsStringSync()) as Map;
    expect((swift['series'] as List).single['title'], 'Imported Title');
  });

  testWidgets('every tab and the series page build', (tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(const MioApp());
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('Library'), findsWidgets);
      expect(find.text('Imported Title'), findsWidgets);
      for (final tab in ['Updates', 'Search', 'Downloads', 'Settings']) {
        await tester.tap(find.text(tab).last);
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('Library').last);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('Imported Title').first);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(SeriesPage), findsOneWidget);
      expect(find.text('Add to Library'), findsNothing);
      expect(find.text('In Library'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

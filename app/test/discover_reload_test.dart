import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/core/kv.dart';
import 'package:mangareader/models/models.dart';
import 'package:mangareader/services/chapter_service.dart';
import 'package:mangareader/services/discover_model.dart';
import 'package:mangareader/services/library_store.dart';
import 'package:mangareader/services/tags.dart';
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

SearchResult _result(String ref, String title) => SearchResult([SourceManga(source: 'mangadex', ref: ref, title: title)]);

void main() {
  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('mio-discover');
    PathProviderPlatform.instance = _FakePaths(root.path);
    await Directory('${root.path}/support').create(recursive: true);
    await KV.init();
    await LibraryStore.instance.load();
    LibraryStore.instance.settings.hasChaptersOnly = false; // no live MangaDex check in a test
  });

  final model = DiscoverModel.instance;
  final allowed = {ContentRating.safe, ContentRating.suggestive};

  setUp(() async {
    model.clearTags();
    model.query = '';
    model.setSort(BrowseSort.popular);
    await model.reload([], allowed, force: true);
    model.debugSeed([_result('a', 'Alpha'), _result('b', 'Beta')]);
  });

  test('closing the tag sheet with unchanged filters keeps the loaded results and starts no search', () async {
    final gen = model.debugGeneration;
    await model.reload([], allowed);
    expect(model.debugGeneration, gen);
    expect(model.visible.map((s) => s.result.title), ['Alpha', 'Beta']);
  });

  test('pull-to-refresh starts a fresh search', () async {
    final gen = model.debugGeneration;
    await model.reload([], allowed, force: true);
    expect(model.debugGeneration, gen + 1);
    expect(model.visible, isEmpty);
  });

  test('changing tags starts a new search but keeps titles that still pass until new ones arrive', () async {
    final gen = model.debugGeneration;
    model.cycle('action');
    await model.reload([], allowed);
    expect(model.debugGeneration, gen + 1);
    expect(model.visible.map((s) => s.result.title), ['Alpha', 'Beta']);
  });

  test('a changed sort or name search does not carry old results over', () async {
    model.setSort(BrowseSort.newest);
    await model.reload([], allowed);
    expect(model.visible, isEmpty);
  });

  test('a title saved as Reading stays hidden when another site lists it, from the first moment', () {
    final saved = LibraryStore.instance.resolve([SourceManga(source: 'mangadex', ref: 'm1', title: 'Monster Musume no Iru Nichijou')]);
    saved.readStatus = ReadStatus.reading;
    model.debugSeed([
      _result('a', 'Alpha'),
      SearchResult([SourceManga(source: 'mangafox', ref: 'x9', title: 'Monster Musume no Iru Nichijou')]),
    ]);
    expect(model.visible.map((s) => s.result.title), ['Alpha']);
    saved.readStatus = null;
  });

  test('"has chapters" hides only titles known to have none; unchecked titles show', () {
    LibraryStore.instance.settings.hasChaptersOnly = true;
    addTearDown(() => LibraryStore.instance.settings.hasChaptersOnly = false);
    model.debugSeed([_result('a', 'Alpha'), _result('b', 'Beta')]);
    expect(model.visible.map((s) => s.result.title), ['Alpha', 'Beta']);
    model.debugMarkChecked(checked: {'a', 'b'}, readable: {'a'});
    expect(model.visible.map((s) => s.result.title), ['Alpha']);
  });

  test('saved chapter counts are used without asking MangaDex, and a low one expires', () async {
    final t = DateTime.now().millisecondsSinceEpoch;
    KV.set('mdChapterCounts.v1', {
      'hi': [45, t - const Duration(days: 30).inMilliseconds], // meets the minimum: good for good
      'lo': [5, t], // below it, recent
      'old': [5, t - const Duration(days: 5).inMilliseconds], // below it, stale: asked again
    });
    model.debugReloadCounts();
    model.minChapters = 20;
    expect(model.debugSavedCount('hi'), 45);
    expect(model.debugSavedCount('lo'), 5);
    expect(model.debugSavedCount('old'), isNull);
    expect(model.debugSavedCount('never-seen'), isNull);
    model.minChapters = 0;
  });

  test('the signature ignores tag order and filters applied on this side', () {
    model.cycle('action');
    model.cycle('drama');
    final a = model.signatureFor([], allowed);
    model.clearTags();
    model.cycle('drama');
    model.cycle('action');
    expect(model.signatureFor([], allowed), a);
    model.cycle('action'); // action: include -> exclude
    expect(model.signatureFor([], allowed), isNot(a));
  });
}

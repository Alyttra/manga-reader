import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/models/models.dart';
import 'package:mangareader/services/library_store.dart';
import 'package:mangareader/sources/source.dart';

void main() {
  const wanted = ['mangadex', 'weebcentral', 'mangafox', 'mangaread', 'toonily', 'rizzcomic', 'kingofshojo', 'manga18fx'];

  test('default sources and order match the maintainer setup', () {
    expect(SourceRegistry.defaultOrder, wanted);
    expect(SourceRegistry.defaultDisabled, isEmpty);
  });

  test('retired sources are gone from the registry', () {
    for (final id in SourceRegistry.retired) {
      expect(SourceRegistry.source(id), isNull);
    }
  });

  test('an untouched old default order moves to the new default', () {
    final s = AppSettings.fromJson({
      'sourceOrder': ['mangadex', 'weebcentral', 'mangafox', 'natomanga', 'mangakakalot', 'mangaread', 'toonily', 'manga18fx', 'mangagalaxy', 'rizzcomic', 'kingofshojo'],
      'disabledSources': ['toonily', 'natomanga'],
    });
    expect(s.sourceOrder, wanted);
    expect(s.disabledSources, {'toonily'});
  });

  test('a hand-dragged order keeps its shape minus retired sites', () {
    final s = AppSettings.fromJson({
      'sourceOrder': ['mangafox', 'natomanga', 'mangadex', 'weebcentral'],
    });
    expect(s.sourceOrder, ['mangafox', 'mangadex', 'weebcentral']);
    expect(s.fullOrder.first, 'mangafox');
    expect(s.fullOrder.every((id) => SourceRegistry.source(id) != null), isTrue);
  });
}

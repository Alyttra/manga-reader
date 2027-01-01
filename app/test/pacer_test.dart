import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/core/http.dart';

void main() {
  test('slots are spaced by the gap', () {
    var t = DateTime(2026);
    final p = Pacer(const Duration(milliseconds: 500), clock: () => t);
    expect(p.reserve(), Duration.zero);
    expect(p.reserve(), const Duration(milliseconds: 500));
    expect(p.reserve(), const Duration(milliseconds: 1000));
    t = t.add(const Duration(seconds: 10));
    expect(p.reserve(), Duration.zero);
  });

  test('a 429 hold pushes later slots out', () {
    final t = DateTime(2026);
    final p = Pacer(const Duration(milliseconds: 500), clock: () => t);
    p.holdUntil(t.add(const Duration(seconds: 4)));
    expect(p.reserve(), const Duration(seconds: 4));
  });

  test('counts and background lookups wait for a pending search, in tier order', () async {
    final p = Pacer(const Duration(milliseconds: 1));
    final order = <String>[];
    p.begin(0);
    final counts = p.slot(tier: 1).then((_) => order.add('counts'));
    final lookup = p.slot(tier: 2).then((_) => order.add('lookup'));
    await Future.delayed(const Duration(milliseconds: 250));
    expect(order, isEmpty);
    await p.slot(); // the search itself goes at once
    order.add('search');
    p.end(0);
    p.begin(1); // counts now in progress: background still waits
    await counts;
    await Future.delayed(const Duration(milliseconds: 250));
    expect(order, ['search', 'counts']);
    p.end(1);
    await lookup;
    expect(order, ['search', 'counts', 'lookup']);
  });

  test('a search is not delayed by counts in progress', () async {
    final p = Pacer(const Duration(milliseconds: 1));
    p.begin(1);
    p.begin(2);
    final sw = Stopwatch()..start();
    await p.slot();
    expect(sw.elapsedMilliseconds, lessThan(100));
    p.end(1);
    p.end(2);
  });
}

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

  test('background requests wait for foreground ones, which never wait for them', () async {
    final p = Pacer(const Duration(milliseconds: 1));
    final order = <String>[];
    p.foregroundStart();
    final bg = p.slot(background: true).then((_) => order.add('background'));
    await Future.delayed(const Duration(milliseconds: 250));
    expect(order, isEmpty);
    await p.slot();
    order.add('foreground');
    p.foregroundEnd();
    await bg;
    expect(order, ['foreground', 'background']);
  });

  test('foreground slot is not delayed by queued background work', () async {
    final p = Pacer(const Duration(milliseconds: 500));
    expect(p.foregroundPending, 0);
    p.foregroundStart();
    final sw = Stopwatch()..start();
    await p.slot();
    expect(sw.elapsedMilliseconds, lessThan(100));
    p.foregroundEnd();
    expect(p.foregroundPending, 0);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:mangareader/main.dart';

void main() {
  testWidgets('app starts on the speed-test grid', (tester) async {
    await tester.pumpWidget(const MioApp());
    expect(find.text('Mio Manga · speed test'), findsOneWidget);
  });
}

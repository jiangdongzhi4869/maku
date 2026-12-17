import 'package:flutter_test/flutter_test.dart';

import 'package:maku/main.dart';

void main() {
  testWidgets('home page shows the app title', (WidgetTester tester) async {
    await tester.pumpWidget(const MakuApp());
    expect(find.text('Maku'), findsOneWidget);
  });
}

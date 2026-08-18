import 'package:flutter_test/flutter_test.dart';

import 'package:tethr_app/main.dart';

void main() {
  testWidgets('App boots and shows home screen', (WidgetTester tester) async {
    await tester.pumpWidget(const TethrApp());
    expect(find.text('Your sessions'), findsOneWidget);
  });
}

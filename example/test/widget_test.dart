import 'package:dyuti_db_example/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Renders DyutiDB example home screen', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const DyutiDbExampleApp());
    expect(find.text('DyutiDB Offline Demo'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
  });
}

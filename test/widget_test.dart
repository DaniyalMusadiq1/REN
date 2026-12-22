import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ren_remote/main.dart';

void main() {
  testWidgets('REN dashboard renders gateway setup and SMS entry', (tester) async {
    await tester.pumpWidget(const RenApp());
    expect(find.text('Remote SIM'), findsOneWidget);
    expect(find.text('Gateway'), findsOneWidget);
    expect(find.text('Enable SMS access'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('SMS inbox'), 300, scrollable: find.byType(Scrollable).first);
    expect(find.text('SMS inbox'), findsOneWidget);
  });
}

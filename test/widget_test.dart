import 'package:flutter_test/flutter_test.dart';
import 'package:ren_remote/main.dart';

void main() {
  testWidgets('REN offers clear phone setup choices', (tester) async {
    await tester.pumpWidget(const RenApp());
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('REN'), findsOneWidget);
    expect(find.text('This phone has the SIM'), findsOneWidget);
    expect(find.text('Use another phone’s SIM'), findsOneWidget);
    expect(find.text('Your email'), findsOneWidget);
  });
}

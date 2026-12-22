import 'package:flutter_test/flutter_test.dart';
import 'package:ren_remote/main.dart';

void main() {
  testWidgets('REN displays registration and gateway setup', (tester) async {
    await tester.pumpWidget(const RenApp());
    expect(find.text('REN · Remote SIM'), findsOneWidget);
    expect(find.text('SIM Gateway'), findsWidgets);
    expect(find.text('Register this gateway'), findsOneWidget);
  });
}

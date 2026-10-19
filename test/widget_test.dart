import 'package:flutter_test/flutter_test.dart';

import 'package:reservalab/main.dart';

void main() {
  testWidgets('La app arranca en la pantalla de inicio de sesión', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ReservaLabApp());

    expect(find.text('ReservaLab'), findsWidgets);
    expect(find.text('Usuario'), findsOneWidget);
  });
}
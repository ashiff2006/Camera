import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:aura_care/screens/auth_gate.dart';

void main() {
  testWidgets('login screen shows camera pairing actions', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: LoginScreen()));

    expect(find.text('Camere'), findsOneWidget);
    expect(find.text('Log in'), findsOneWidget);
    expect(find.byIcon(Icons.login), findsOneWidget);
  });
}

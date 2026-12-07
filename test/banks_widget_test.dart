import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/bank.dart';
import 'package:stom_pi_hmi/banks.dart';
import 'package:stom_pi_hmi/hmi_server.dart';

void main() {
  testWidgets('only editable banks get an actions menu', (tester) async {
    final hmi = HMIServer.init(port: 0, alsoListen: const []);
    await hmi.ready;
    addTearDown(hmi.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BanksWidget(
            hmiServer: hmi,
            selectedBankId: 1,
            banks: [
              Bank(id: 0, title: 'ALL PEDALBOARDS'),
              Bank(id: 1, title: 'My Bank'),
            ],
            onBankSelected: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('New bank'), findsOneWidget);
    expect(find.text('ALL PEDALBOARDS'), findsOneWidget);
    expect(find.text('My Bank'), findsOneWidget);

    // Only "My Bank" is editable; the All bank has no menu.
    expect(find.byType(PopupMenuButton<String>), findsOneWidget);

    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    expect(find.text('Edit contents'), findsOneWidget);
  });

  testWidgets('without a host there are no management actions', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BanksWidget(
            selectedBankId: 1,
            banks: [Bank(id: 1, title: 'My Bank')],
            onBankSelected: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('New bank'), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
  });
}

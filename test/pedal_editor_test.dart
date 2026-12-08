import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/pedal.dart';
import 'package:stom_pi_hmi/pedal_editor.dart';

Pedal _pedal({bool enabled = true, String instance = 'ratatouille'}) => Pedal(
      instanceName: instance,
      pluginUri: 'http://example.com/plugin',
      instanceNumber: 1,
      enabled: enabled,
    );

Widget _editor(Pedal pedal) => MaterialApp(
      home: Scaffold(
        body: PedalEditorWidget(pedal: pedal, onBack: () {}),
      ),
    );

void main() {
  testWidgets('the header toggles the pedal bypass state', (tester) async {
    await tester.pumpWidget(_editor(_pedal()));

    final power = find.byIcon(Icons.power_settings_new);
    expect(power, findsOneWidget);
    expect(find.text('BYPASSED'), findsNothing);
    expect(tester.widget<Icon>(power).color, Colors.green);

    await tester.tap(power);
    await tester.pump();
    expect(find.text('BYPASSED'), findsOneWidget);
    expect(tester.widget<Icon>(power).color, Colors.orange);

    await tester.tap(find.byIcon(Icons.power_settings_new));
    await tester.pump();
    expect(find.text('BYPASSED'), findsNothing);
    expect(tester.widget<Icon>(find.byIcon(Icons.power_settings_new)).color,
        Colors.green);
  });

  testWidgets('a bypassed pedal opens in the bypassed state', (tester) async {
    await tester.pumpWidget(_editor(_pedal(enabled: false)));

    expect(find.text('BYPASSED'), findsOneWidget);
    expect(tester.widget<Icon>(find.byIcon(Icons.power_settings_new)).color,
        Colors.orange);
  });
}

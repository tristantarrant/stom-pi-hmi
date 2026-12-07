import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/tuner.dart';

void main() {
  testWidgets('tuner settings bar exposes input, reference and mute',
      (tester) async {
    // No HMIServer: the controls must still be fully usable locally (commands
    // are no-ops without a host, exactly like the nullable hmiServer in main).
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TunerWidget())),
    );

    expect(find.text('IN 1'), findsOneWidget);
    expect(find.text('440 Hz'), findsOneWidget);
    expect(find.text('Audible'), findsOneWidget);

    await tester.tap(find.text('IN 1'));
    await tester.pump();
    expect(find.text('IN 2'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();
    expect(find.text('441 Hz'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.remove));
    await tester.pump();
    expect(find.text('440 Hz'), findsOneWidget);

    await tester.tap(find.text('Audible'));
    await tester.pump();
    expect(find.text('Muted'), findsOneWidget);
    expect(find.text('Audible'), findsNothing);
  });

  testWidgets('reference frequency stops at the firmware range', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: TunerWidget())),
    );

    for (var i = 0; i < 13; i++) {
      await tester.tap(find.byIcon(Icons.add));
      await tester.pump();
    }
    expect(find.text('453 Hz'), findsOneWidget);

    for (var i = 0; i < 30; i++) {
      await tester.tap(find.byIcon(Icons.remove));
      await tester.pump();
    }
    expect(find.text('427 Hz'), findsOneWidget);
  });
}

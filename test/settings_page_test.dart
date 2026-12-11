import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/backgrounds.dart';
import 'package:stom_pi_hmi/settings.dart';

void main() {
  testWidgets('lists the backgrounds and reports the tapped one',
      (tester) async {
    AppBackground? chosen;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SettingsPage(
            backgroundId: 'rust',
            onBackgroundSelected: (background) => chosen = background,
          ),
        ),
      ),
    );

    for (final background in appBackgrounds) {
      expect(find.text(background.label), findsOneWidget);
    }
    expect(
        find.byKey(const ValueKey('background-selected-rust')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('background-selected-tweed')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('background-tweed')));
    await tester.pump();

    expect(chosen?.id, 'tweed');
  });

  testWidgets('marks the stored selection', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: SettingsPage(
            backgroundId: 'wood',
            onBackgroundSelected: (_) {},
          ),
        ),
      ),
    );

    expect(
        find.byKey(const ValueKey('background-selected-wood')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('background-selected-rust')), findsNothing);
  });
}

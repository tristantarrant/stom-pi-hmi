import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/clock_pane.dart';
import 'package:stom_pi_hmi/home.dart';
import 'package:stom_pi_hmi/pane_layout.dart';
import 'package:stom_pi_hmi/pedalboards.dart';
import 'package:stom_pi_hmi/player_pane.dart';
import 'package:stom_pi_hmi/track_player.dart';

void main() {
  late Directory dir;
  late TrackPlayer player;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('home_widget_test');
    player = TrackPlayer(settingsDirectory: dir.path);
    addTearDown(() {
      player.dispose();
      dir.deleteSync(recursive: true);
    });
  });

  Future<void> pumpHome(
    WidgetTester tester,
    PaneMode mode, {
    String backgroundAsset = 'assets/rust.jpg',
  }) async {
    tester.view.physicalSize = const Size(800, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: HomeWidget(
            mode: mode,
            player: player,
            clockNow: () => DateTime(2026, 12, 10, 14, 5),
            backgroundAsset: backgroundAsset,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('one pane is the pedalboard alone (the old home page)',
      (tester) async {
    await pumpHome(tester, PaneMode.one);

    final board =
        tester.widget<PedalboardsWidget>(find.byType(PedalboardsWidget));
    expect(board.compact, isFalse);
    expect(find.byType(PlayerPane), findsNothing);
    expect(find.byType(ClockPane), findsNothing);
    expect(tester.getRect(find.byType(PedalboardsWidget)),
        const Rect.fromLTWH(0, 0, 800, 480));
  });

  testWidgets('two panes are the pedalboard and the player', (tester) async {
    await pumpHome(tester, PaneMode.two);

    final board =
        tester.widget<PedalboardsWidget>(find.byType(PedalboardsWidget));
    expect(board.compact, isTrue);
    expect(find.byType(PlayerPane), findsOneWidget);
    expect(find.byType(ClockPane), findsNothing);

    // Side by side: the main pane takes 60%, the player 40%.
    final pedalboard = tester.getRect(find.byType(PedalboardsWidget));
    final player = tester.getRect(find.byType(PlayerPane));
    expect(pedalboard.width, moreOrLessEquals(479.4, epsilon: 0.6));
    expect(player.width, moreOrLessEquals(319.6, epsilon: 0.6));
    expect(player.left, greaterThan(pedalboard.right));
  });

  testWidgets('three panes add the clock', (tester) async {
    await pumpHome(tester, PaneMode.three);

    final board =
        tester.widget<PedalboardsWidget>(find.byType(PedalboardsWidget));
    expect(board.compact, isTrue);
    expect(find.byType(PlayerPane), findsOneWidget);
    expect(find.byType(ClockPane), findsOneWidget);
    expect(find.text('14:05'), findsOneWidget);
  });

  testWidgets('three panes: pedalboard 60% left, player over clock right',
      (tester) async {
    await pumpHome(tester, PaneMode.three);

    final pedalboard = tester.getRect(find.byType(PedalboardsWidget));
    final player = tester.getRect(find.byType(PlayerPane));
    final clock = tester.getRect(find.byType(ClockPane));

    // The main pane takes 60% of the width, full height.
    expect(pedalboard.width, moreOrLessEquals(479.4, epsilon: 0.6));
    expect(pedalboard.height, moreOrLessEquals(480, epsilon: 0.1));

    // Player and clock share the right 40%, stacked with a 1 px divider.
    expect(player.width, moreOrLessEquals(319.6, epsilon: 0.6));
    expect(clock.width, moreOrLessEquals(319.6, epsilon: 0.6));
    expect(player.left, greaterThan(pedalboard.right));
    expect(clock.left, moreOrLessEquals(player.left, epsilon: 0.1));
    expect(player.top, moreOrLessEquals(0, epsilon: 0.1));
    expect(clock.top - player.bottom, moreOrLessEquals(1, epsilon: 0.1));
    expect(clock.bottom, moreOrLessEquals(480, epsilon: 0.1));
  });

  testWidgets('draws the selected background asset', (tester) async {
    await pumpHome(tester, PaneMode.one, backgroundAsset: 'assets/tweed.jpg');

    final images = tester.widgetList<Image>(find.byType(Image)).toList();
    expect(images, isNotEmpty);
    expect(
      (images.first.image as AssetImage).assetName,
      'assets/tweed.jpg',
    );
  });

  testWidgets('the player pane shows an idle player', (tester) async {
    await pumpHome(tester, PaneMode.three);

    expect(find.text('Nothing playing'), findsOneWidget);
    expect(find.text('no BPM'), findsOneWidget);
    expect(find.text('Tap for the player'), findsNothing);

    // The transport buttons are the enlarged ones (no compact density).
    final stop =
        tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.stop));
    expect(stop.iconSize, 26);
    final play = tester
        .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.play_arrow));
    expect(play.iconSize, 30);
  });
}

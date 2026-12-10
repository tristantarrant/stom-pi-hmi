import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/clock_pane.dart';
import 'package:stom_pi_hmi/system_stats.dart';

void main() {
  Widget pane({DateTime Function()? now, SystemStats? Function()? stats}) {
    return MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(body: ClockPane(now: now, stats: stats)),
    );
  }

  testWidgets('shows the time and the date', (tester) async {
    await tester.pumpWidget(
      pane(now: () => DateTime(2026, 12, 10, 14, 5, 30)),
    );

    expect(find.text('14:05'), findsOneWidget);
    expect(find.text('Thursday, 10 December 2026'), findsOneWidget);
  });

  testWidgets('tap cycles clock+date → clock only → CPU/memory → clock+date',
      (tester) async {
    await tester.pumpWidget(pane(
      now: () => DateTime(2026, 12, 10, 14, 5, 30),
      stats: () => const SystemStats(cpu: 0.25, memory: 0.5),
    ));

    // 1. clock + date
    expect(find.text('Thursday, 10 December 2026'), findsOneWidget);

    // 2. clock only
    await tester.tap(find.byType(ClockPane));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('14:05'), findsOneWidget);
    expect(find.text('Thursday, 10 December 2026'), findsNothing);

    // 3. CPU + memory (no clock)
    await tester.tap(find.byType(ClockPane));
    await tester.pump();
    expect(find.text('14:05'), findsNothing);
    expect(find.text('CPU'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
    expect(find.text('MEM'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);

    // 4. back to clock + date
    await tester.tap(find.byType(ClockPane));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('14:05'), findsOneWidget);
    expect(find.text('Thursday, 10 December 2026'), findsOneWidget);
    expect(find.text('CPU'), findsNothing);
  });

  testWidgets('the whole pane is the tap target', (tester) async {
    await tester.pumpWidget(
      pane(now: () => DateTime(2026, 12, 10, 14, 5, 30)),
    );

    // A corner of the pane, far away from the centred text.
    final topLeft = tester.getTopLeft(find.byType(ClockPane));
    await tester.tapAt(topLeft + const Offset(20, 20));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Thursday, 10 December 2026'), findsNothing);
  });

  testWidgets('redraws when the minute changes', (tester) async {
    var now = DateTime(2026, 12, 10, 14, 5, 0);
    await tester.pumpWidget(pane(now: () => now));
    expect(find.text('14:05'), findsOneWidget);

    now = DateTime(2026, 12, 10, 14, 6, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('14:06'), findsOneWidget);
  });

  testWidgets('the meters follow the sampler while the system face is shown',
      (tester) async {
    var cpu = 0.20;
    var memory = 0.40;
    await tester.pumpWidget(pane(
      now: () => DateTime(2026, 12, 10, 14, 5),
      stats: () => SystemStats(cpu: cpu, memory: memory),
    ));

    // Enter the system face (clock+date → clock → system).
    await tester.tap(find.byType(ClockPane));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byType(ClockPane));
    await tester.pump();
    expect(find.text('20%'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);

    cpu = 0.60;
    memory = 0.75;
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('60%'), findsOneWidget);
    expect(find.text('75%'), findsOneWidget);
  });

  testWidgets('unreadable stats show a hint instead of meters', (tester) async {
    await tester.pumpWidget(pane(
      now: () => DateTime(2026, 12, 10, 14, 5),
      stats: () => const SystemStats(),
    ));

    await tester.tap(find.byType(ClockPane));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.byType(ClockPane));
    await tester.pump();

    expect(find.text('System stats unavailable'), findsOneWidget);
  });
}

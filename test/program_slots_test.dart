import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/program_slots.dart';

void main() {
  group('program blocks', () {
    test('are aligned to groups of five', () {
      expect(programBlockStart(0), 0);
      expect(programBlockStart(2), 0);
      expect(programBlockStart(4), 0);
      expect(programBlockStart(5), 5);
      expect(programBlockStart(6), 5);
      expect(programBlockStart(10), 10);
      expect(programBlockStart(-1), 0);
    });

    test('cover the five positions containing the selection', () {
      expect(programBlockPositions(2), [0, 1, 2, 3, 4]);
      expect(programBlockPositions(6), [5, 6, 7, 8, 9]);
      expect(programBlockPositions(10), [10, 11, 12, 13, 14]);
    });
  });

  group('ProgramSlots', () {
    Future<void> pumpSlots(
      WidgetTester tester, {
      required List<String?> names,
      int selected = 0,
      ValueChanged<int>? onSelect,
      double width = 400,
      double height = 200,
    }) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                height: height,
                child: ProgramSlots(
                  names: names,
                  selected: selected,
                  onSelect: onSelect,
                ),
              ),
            ),
          ),
        ),
      );
    }

    test('slot accents are orange, green, blue, red and silver', () {
      expect(programSlotColors, const [
        Colors.orange,
        Colors.green,
        Colors.blue,
        Colors.red,
        Color(0xFFC0C0C0),
      ]);
    });

    testWidgets('shows the fixed numbers 1-5 with the block names',
        (tester) async {
      await pumpSlots(tester, names: [
        'Alpha',
        'Bravo',
        'Charlie',
        'Delta',
        'Echo',
      ]);

      for (var slot = 0; slot < 5; slot++) {
        expect(find.text('${slot + 1}'), findsOneWidget);
      }
      for (final name in ['Alpha', 'Bravo', 'Charlie', 'Delta', 'Echo']) {
        expect(find.text(name), findsOneWidget);
      }
    });

    testWidgets('keeps the boxes square in a tall narrow pane', (tester) async {
      // The lower half of the 60% main pane: ~467 x 198 logical pixels.
      await pumpSlots(
        tester,
        names: ['Alpha', 'Bravo', 'Charlie', 'Delta', 'Echo'],
        width: 467,
        height: 198,
      );

      final rects = [
        for (var slot = 0; slot < programSlotCount; slot++)
          tester.getRect(find.byKey(ValueKey('program-slot-$slot'))),
      ];
      for (final rect in rects) {
        expect(rect.width, moreOrLessEquals(rect.height, epsilon: 0.1),
            reason: 'a box is not square');
        expect(rect.width, moreOrLessEquals(rects.first.width, epsilon: 0.1));
      }
      // Centred in the (much taller) lower half instead of stretched.
      final area = tester.getRect(find.byType(ProgramSlots));
      expect(rects.first.top, greaterThan(area.top));
      expect(rects.first.bottom, lessThan(area.bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('shrinks instead of overflowing in a short pane',
        (tester) async {
      await pumpSlots(
        tester,
        names: ['Alpha', 'Bravo', 'Charlie', 'Delta', 'Echo'],
        width: 400,
        height: 40,
      );

      final rect = tester.getRect(find.byKey(const ValueKey('program-slot-0')));
      expect(rect.width, moreOrLessEquals(40, epsilon: 0.1));
      expect(rect.height, moreOrLessEquals(40, epsilon: 0.1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('highlights the selected slot in its own colour',
        (tester) async {
      Border borderOf(int slot) {
        final container = tester
            .widget<Container>(find.byKey(ValueKey('program-slot-$slot')));
        return (container.decoration! as BoxDecoration).border! as Border;
      }

      for (var selected = 0; selected < programSlotCount; selected++) {
        await pumpSlots(
          tester,
          names: ['Alpha', 'Bravo', 'Charlie', 'Delta', 'Echo'],
          selected: selected,
        );

        final border = borderOf(selected);
        expect(border.top.color, programSlotColors[selected]);
        expect(border.top.width, 2);

        // The number keeps that slot's colour, selected or not.
        final number = tester.widget<Text>(find.text('${selected + 1}'));
        expect(number.style?.color, programSlotColors[selected]);

        for (var slot = 0; slot < programSlotCount; slot++) {
          if (slot == selected) continue;
          expect(borderOf(slot).top.color, Colors.white24);
        }
      }
    });

    testWidgets('empty slots keep their number but no name', (tester) async {
      await pumpSlots(
        tester,
        names: ['Alpha', 'Bravo', null, null, null],
        selected: 1,
      );

      expect(find.text('1'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('Bravo'), findsOneWidget);
      expect(find.byKey(const ValueKey('program-slot-4')), findsOneWidget);
    });

    testWidgets('tapping a box reports its slot', (tester) async {
      int? tapped;
      await pumpSlots(
        tester,
        names: ['Alpha', 'Bravo', 'Charlie', 'Delta', 'Echo'],
        onSelect: (slot) => tapped = slot,
      );

      await tester.tap(find.byKey(const ValueKey('program-slot-3')));
      await tester.pump();
      expect(tapped, 3);
    });
  });
}

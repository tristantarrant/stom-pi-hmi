import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/clock_pane.dart';
import 'package:stom_pi_hmi/pane_layout.dart';

void main() {
  group('PaneMode', () {
    test('cycles 1 → 2 → 3 → 1', () {
      expect(PaneMode.one.next, PaneMode.two);
      expect(PaneMode.two.next, PaneMode.three);
      expect(PaneMode.three.next, PaneMode.one);
    });

    test('fixed priority: pedalboard, then player, then clock', () {
      expect(PaneMode.one.panes, [HomePane.pedalboard]);
      expect(PaneMode.two.panes, [HomePane.pedalboard, HomePane.player]);
      expect(PaneMode.three.panes,
          [HomePane.pedalboard, HomePane.player, HomePane.clock]);
    });

    test('number and tooltip match the pane count', () {
      expect(PaneMode.values.map((m) => m.number), [1, 2, 3]);
      expect(PaneMode.one.tooltip, 'Layout: 1 pane');
      expect(PaneMode.three.tooltip, 'Layout: 3 panes');
    });

    test('unknown counts fall back to one pane', () {
      expect(PaneMode.fromCount(null), PaneMode.one);
      expect(PaneMode.fromCount(0), PaneMode.one);
      expect(PaneMode.fromCount(9), PaneMode.one);
      expect(PaneMode.fromCount(2), PaneMode.two);
    });
  });

  group('PaneLayoutStore', () {
    late Directory dir;
    late PaneLayoutStore store;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('pane_layout_test');
      store = PaneLayoutStore(settingsDirectory: dir.path);
      addTearDown(() => dir.deleteSync(recursive: true));
    });

    test('a missing file means one pane', () {
      expect(store.loadSync(), PaneMode.one);
    });

    test('round-trips the pane count through ui.json', () async {
      await store.save(PaneMode.three);
      expect(File('${dir.path}/ui.json').existsSync(), isTrue);
      expect(store.loadSync(), PaneMode.three);

      await store.save(PaneMode.two);
      expect(store.loadSync(), PaneMode.two);
    });

    test('a corrupt or unknown file falls back to one pane', () async {
      File('${dir.path}/ui.json').writeAsStringSync('{not json');
      expect(store.loadSync(), PaneMode.one);

      File('${dir.path}/ui.json').writeAsStringSync('{"panes": 9}');
      expect(store.loadSync(), PaneMode.one);
    });
  });

  group('clock formatting', () {
    test('24-hour HH:mm', () {
      expect(formatClock(DateTime(2026, 12, 10, 9, 5)), '09:05');
      expect(formatClock(DateTime(2026, 12, 10, 23, 59)), '23:59');
      expect(formatClock(DateTime(2026, 12, 10, 0, 0)), '00:00');
    });

    test('weekday, day month year', () {
      expect(formatDate(DateTime(2026, 12, 10, 14, 5)),
          'Thursday, 10 December 2026');
      expect(formatDate(DateTime(2027, 1, 1)), 'Friday, 1 January 2027');
    });
  });
}

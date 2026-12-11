import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/hmi_protocol.dart';
import 'package:stom_pi_hmi/hmi_server.dart';
import 'package:stom_pi_hmi/midi_settings.dart';

/// Minimal fake mod-ui: one null-terminated UTF-8 line per message.
class _Wire {
  _Wire(this._socket);

  final Socket _socket;

  static Future<_Wire> connect(int port) async =>
      _Wire(await Socket.connect(InternetAddress.loopbackIPv4, port));

  void send(String line) => _socket.add(utf8.encode('$line\x00'));

  void destroy() => _socket.destroy();
}

void main() {
  testWidgets('program change channels list pedalboards before snapshots',
      (tester) async {
    // Tall enough that the whole settings ListView is built.
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: MIDISettingsWidget())),
    );

    final pedalboards = tester.getTopLeft(find.text('Pedalboards')).dy;
    final snapshots = tester.getTopLeft(find.text('Snapshots')).dy;
    expect(pedalboards, lessThan(snapshots));
  });

  testWidgets('seeds the program-change channels from the host cache',
      (tester) async {
    late HMIServer hmi;
    late _Wire wire;

    // Real socket I/O has to happen in runAsync: the widget test's fake clock
    // never advances otherwise.
    await tester.runAsync(() async {
      hmi = HMIServer.init(port: 0, alsoListen: const []);
      await hmi.ready;
      wire = await _Wire.connect(hmi.port);
      // Clock source 1, clock send 1, snapshots on 4, pedalboards on 3 — the
      // shape of mod-ui's set_profile_values() after an HMI (re)connect.
      wire.send('${HMIProtocol.CMD_MENU_ITEM_CHANGE} 5 1 6 1 7 4 8 3');
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    addTearDown(() {
      wire.destroy();
      hmi.dispose();
    });

    expect(hmi.menuItemValue(HMIProtocol.MENU_ID_PB_PRGCHNGE), 3);
    expect(hmi.menuItemValue(HMIProtocol.MENU_ID_SNAPSHOT_PRGCHGE), 4);

    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: MIDISettingsWidget(hmiServer: hmi))),
    );
    await tester.pump();

    // The Program Change card's dropdowns are the last two in the page.
    final dropdowns = tester
        .widgetList<DropdownButton<int>>(find.byType(DropdownButton<int>))
        .toList();
    final programChanges = dropdowns.sublist(dropdowns.length - 2);
    expect(programChanges[0].value, 3, reason: 'Pedalboards');
    expect(programChanges[1].value, 4, reason: 'Snapshots');
  });
}

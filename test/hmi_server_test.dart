import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/hmi_protocol.dart';
import 'package:stom_pi_hmi/hmi_server.dart';

/// A fake mod-ui connected to [HMIServer]: one null-terminated UTF-8 line per
/// message, exactly like `TcpHMI` in `mod/hmi.py`.
class Wire {
  final Socket _socket;
  final List<String> _lines = [];
  final List<Completer<String>> _waiters = [];
  final List<int> _buffer = [];

  Wire._(this._socket) {
    _socket.listen((data) {
      _buffer.addAll(data);
      while (true) {
        final end = _buffer.indexOf(0);
        if (end < 0) break;
        final line = utf8.decode(_buffer.sublist(0, end));
        _buffer.removeRange(0, end + 1);
        if (_waiters.isEmpty) {
          _lines.add(line);
        } else {
          _waiters.removeAt(0).complete(line);
        }
      }
    });
  }

  static Future<Wire> connect(int port) async =>
      Wire._(await Socket.connect(InternetAddress.loopbackIPv4, port));

  Future<String> next({Duration timeout = const Duration(seconds: 2)}) {
    if (_lines.isNotEmpty) return Future.value(_lines.removeAt(0));
    final completer = Completer<String>();
    _waiters.add(completer);
    return completer.future.timeout(timeout);
  }

  /// Assert that the server sent nothing for a moment.
  Future<void> expectSilence(
      [Duration window = const Duration(milliseconds: 250)]) async {
    await Future<void>.delayed(window);
    expect(_lines, isEmpty, reason: 'unexpected message from the HMI');
  }

  /// Answer the host's one-in-flight command with `r <status> [data]`.
  void reply([int status = 1, String? data]) => send(data == null
      ? '${HMIProtocol.CMD_RESPONSE} $status'
      : '${HMIProtocol.CMD_RESPONSE} $status $data');

  void send(String line) => _socket.add(utf8.encode('$line\x00'));

  void destroy() => _socket.destroy();
}

void main() {
  late HMIServer hmi;
  final wires = <Wire>[];

  Future<Wire> connect() async {
    await hmi.ready;
    final wire = await Wire.connect(hmi.port);
    wires.add(wire);
    return wire;
  }

  /// Wait until the server has processed a client disconnect.
  Future<void> waitDisconnected() async {
    for (var i = 0; i < 100 && hmi.connected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(hmi.connected, isFalse, reason: 'server still has a client');
  }

  setUp(() async {
    hmi = HMIServer.init(port: 0, alsoListen: const []);
    await hmi.ready;
  });

  tearDown(() {
    for (final wire in wires) {
      wire.destroy();
    }
    wires.clear();
    hmi.dispose();
  });

  group('tuner lifecycle', () {
    test('a fresh app asks the host to remove a leftover tuner', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();
    });

    test('opening the tuner sends tn, and a reconnect asks for it again',
        () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      hmi.tunerOn();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_ON);
      wire.reply();

      // mod-ui restarts: its host-side tuner state is gone, so the still-open
      // tuner screen must get `tn` again or no `ts` will ever arrive.
      wire.destroy();
      await waitDisconnected();
      final again = await connect();
      expect(await again.next(), HMIProtocol.CMD_TUNER_ON);
      again.reply();
    });

    test('leaving the tuner sends tf and a reconnect then stays quiet',
        () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      hmi.tunerOn();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_ON);
      wire.reply();

      hmi.tunerOff();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      wire.destroy();
      await waitDisconnected();
      final again = await connect();
      await again.expectSilence();
    });

    test('a tf dropped while disconnected is replayed on the next connect',
        () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      hmi.tunerOn();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_ON);
      wire.reply();

      // Host goes away while the tuner page is still open, then the user
      // leaves: tf cannot be delivered and must be retried later, otherwise
      // the host keeps the tuner (and possibly the mute) active.
      wire.destroy();
      await waitDisconnected();
      hmi.tunerOff();

      final again = await connect();
      expect(await again.next(), HMIProtocol.CMD_TUNER_OFF);
      again.reply();
    });

    test('ts is parsed into a tuner event and acknowledged', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final events = <TunerEvent>[];
      final sub = hmi.onTuner.listen(events.add);

      wire.send('${HMIProtocol.CMD_TUNER} 440.000000 A4 -3');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(events, hasLength(1));
      expect(events.single.frequency, 440.0);
      expect(events.single.note, 'A4');
      expect(events.single.cents, -3);
      expect(events.single.isValid, isTrue);

      // no-signal form used by mod-ui's set_tuner_value()
      wire.send('${HMIProtocol.CMD_TUNER} 0.000000 ? 0');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events, hasLength(2));
      expect(events.last.isValid, isFalse);

      await sub.cancel();
    });

    test('ti/tr pushed by the host update the tuner settings', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      wire.send('${HMIProtocol.CMD_TUNER_INPUT} 2');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      expect(hmi.tunerInput, 2);

      wire.send('${HMIProtocol.CMD_TUNER_REF_FREQ} 432');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      expect(hmi.tunerRefFreq, 432);

      // out of range is ignored but still acknowledged, like cb_tuner_input /
      // cb_tuner_ref_freq in the firmware
      wire.send('${HMIProtocol.CMD_TUNER_INPUT} 7');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      expect(hmi.tunerInput, 2);

      wire.send('${HMIProtocol.CMD_TUNER_REF_FREQ} 500');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      expect(hmi.tunerRefFreq, 432);
    });

    test('outgoing ti/tr are validated', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      hmi.setTunerInput(2);
      expect(await wire.next(), '${HMIProtocol.CMD_TUNER_INPUT} 2');
      wire.reply();

      hmi.setTunerRefFreq(432);
      expect(await wire.next(), '${HMIProtocol.CMD_TUNER_REF_FREQ} 432');
      wire.reply();

      // rejected before hitting the wire
      hmi.setTunerInput(0);
      hmi.setTunerRefFreq(200);
      await wire.expectSilence();

      expect(hmi.tunerInput, 2);
      expect(hmi.tunerRefFreq, 432);
    });

    test('settings changed while disconnected are replayed on connect',
        () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      wire.destroy();
      await waitDisconnected();

      hmi.setTunerInput(2);
      hmi.setTunerRefFreq(432);
      hmi.setTunerMute(true);
      expect(hmi.tunerInput, 2);
      expect(hmi.tunerRefFreq, 432);
      expect(hmi.tunerMute, isTrue);

      final again = await connect();
      expect(await again.next(), '${HMIProtocol.CMD_TUNER_INPUT} 2');
      again.reply();
      expect(await again.next(), '${HMIProtocol.CMD_TUNER_REF_FREQ} 432');
      again.reply();
      expect(
          await again.next(),
          '${HMIProtocol.CMD_MENU_ITEM_CHANGE} '
          '${HMIProtocol.MENU_ID_TUNER_MUTE} 1');
      again.reply();
      await again.expectSilence();
    });

    test('boot and c carry the tuner mute into the state', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final boots = <BootEvent>[];
      final sub = hmi.onBoot.listen(boots.add);

      wire.send('${HMIProtocol.CMD_DUO_BOOT} 1 1 1 2');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(boots, hasLength(1));
      expect(boots.single.tunerMute, isTrue);
      expect(hmi.tunerMute, isTrue);

      // the host can also push it as a plain menu item
      wire.send(
          '${HMIProtocol.CMD_MENU_ITEM_CHANGE} ${HMIProtocol.MENU_ID_TUNER_MUTE} 0');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(hmi.tunerMute, isFalse);

      hmi.setTunerMute(true);
      expect(await wire.next(),
          '${HMIProtocol.CMD_MENU_ITEM_CHANGE} ${HMIProtocol.MENU_ID_TUNER_MUTE} 1');
      wire.reply();

      await sub.cancel();
    });

    test('ti/tr announcements reach onTunerSettings', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final settings = <TunerSettingsEvent>[];
      final sub = hmi.onTunerSettings.listen(settings.add);

      wire.send('${HMIProtocol.CMD_TUNER_INPUT} 2');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(settings, hasLength(1));
      expect(settings.single.input, 2);
      expect(settings.single.refFreq, 440);

      await sub.cancel();
    });
  });

  group('pedalboard save', () {
    test('savePedalboard resolves when the host replies', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final saved = hmi.savePedalboard();
      expect(await wire.next(), HMIProtocol.CMD_PEDALBOARD_SAVE);
      wire.reply(1);
      expect(await saved, isTrue);

      final failed = hmi.savePedalboard();
      expect(await wire.next(), HMIProtocol.CMD_PEDALBOARD_SAVE);
      wire.reply(-1);
      expect(await failed, isFalse);
    });

    test('a plain "r 0" reply is a refusal', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      // mod-ui formats its HMI callbacks' boolean result with %d: 1 = done,
      // 0 = refused (error codes such as -1 pass through).
      final on = hmi.tunerOn();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_ON);
      wire.reply(0);
      expect(await on, isFalse);

      final saved = hmi.savePedalboard();
      expect(await wire.next(), HMIProtocol.CMD_PEDALBOARD_SAVE);
      wire.reply(0);
      expect(await saved, isFalse);
    });

    test('savePedalboard fails without a host', () async {
      expect(await hmi.savePedalboard(), isFalse);
    });

    test('savePedalboardAs validates and sends the title', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      expect(await hmi.savePedalboardAs('   '), isFalse);
      await wire.expectSilence();

      final saved = hmi.savePedalboardAs('My "Board"');
      expect(
          await wire.next(), '${HMIProtocol.CMD_PEDALBOARD_SAVE_AS} My Board');
      wire.reply(1);
      expect(await saved, isTrue);

      final duplicate = hmi.savePedalboardAs('Taken');
      expect(await wire.next(), '${HMIProtocol.CMD_PEDALBOARD_SAVE_AS} Taken');
      wire.reply(-2);
      expect(await duplicate, isFalse);
    });
  });

  group('bank management', () {
    test('createBank sends the title and validates input', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      expect(await hmi.createBank('   '), isFalse);
      await wire.expectSilence();

      final created = hmi.createBank('My "Bank"');
      expect(await wire.next(), '${HMIProtocol.CMD_BANK_NEW} My Bank');
      wire.reply(1);
      expect(await created, isTrue);

      final duplicate = hmi.createBank('Taken');
      expect(await wire.next(), '${HMIProtocol.CMD_BANK_NEW} Taken');
      wire.reply(-2);
      expect(await duplicate, isFalse);
    });

    test('deleteBank sends the id', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final deleted = hmi.deleteBank(5);
      expect(await wire.next(), '${HMIProtocol.CMD_BANK_DELETE} 5');
      wire.reply(1, '2');
      expect(await deleted, isTrue);

      expect(await hmi.deleteBank(-1), isFalse);
      await wire.expectSilence();
    });

    test('addPedalboardsToBank dedupes and sorts positions', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final added = hmi.addPedalboardsToBank(3, 1, [2, 0, 2, -1]);
      expect(await wire.next(), '${HMIProtocol.CMD_ADD_PBS_TO_BANK} 3 1 0 2');
      wire.reply(1);
      expect(await added, isTrue);

      expect(await hmi.addPedalboardsToBank(3, 1, const []), isFalse);
      await wire.expectSilence();
    });

    test('mergeBanksIntoBank uses the -1 source form', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final merged = hmi.mergeBanksIntoBank(3, [5, 1, 5]);
      expect(await wire.next(), '${HMIProtocol.CMD_ADD_PBS_TO_BANK} 3 -1 1 5');
      wire.reply(1);
      expect(await merged, isTrue);
    });

    test('removePedalboardFromBank / reorderPedalboardInBank', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final removed = hmi.removePedalboardFromBank(3, 4);
      expect(await wire.next(), '${HMIProtocol.CMD_PEDALBOARD_DELETE} 3 4');
      wire.reply(1);
      expect(await removed, isTrue);

      final moved = hmi.reorderPedalboardInBank(3, 4, 1);
      expect(await wire.next(), '${HMIProtocol.CMD_REORDER_PBS_IN_BANK} 3 4 1');
      wire.reply(1);
      expect(await moved, isTrue);

      expect(await hmi.reorderPedalboardInBank(3, 2, 2), isFalse);
      await wire.expectSilence();
    });
  });

  group('host tempo', () {
    test('setTempo writes c and announces the change locally', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final events = <MenuItemEvent>[];
      final sub = hmi.onMenuItem.listen(events.add);

      hmi.setTempo(70);
      expect(await wire.next(),
          '${HMIProtocol.CMD_MENU_ITEM_CHANGE} ${HMIProtocol.MENU_ID_TEMPO} 70');
      await Future<void>.delayed(Duration.zero);

      // mod-ui does not echo it (sendHMI=False), so the app must tell its own
      // screens or the BPM display keeps the old value.
      expect(events, hasLength(1));
      expect(events.single.menuId, HMIProtocol.MENU_ID_TEMPO);
      expect(events.single.value, 70);

      await sub.cancel();
    });

    test('beats per bar and play status are announced too', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final events = <MenuItemEvent>[];
      final sub = hmi.onMenuItem.listen(events.add);

      hmi.setBeatsPerBar(3);
      expect(await wire.next(),
          '${HMIProtocol.CMD_MENU_ITEM_CHANGE} ${HMIProtocol.MENU_ID_BEATS_PER_BAR} 3');
      hmi.setPlayStatus(true);
      expect(await wire.next(),
          '${HMIProtocol.CMD_MENU_ITEM_CHANGE} ${HMIProtocol.MENU_ID_PLAY_STATUS} 1');
      await Future<void>.delayed(Duration.zero);

      expect(events.map((e) => e.menuId), [
        HMIProtocol.MENU_ID_BEATS_PER_BAR,
        HMIProtocol.MENU_ID_PLAY_STATUS,
      ]);
      expect(events.last.value, 1);

      await sub.cancel();
    });

    test('no announcement when disconnected', () async {
      final events = <MenuItemEvent>[];
      final sub = hmi.onMenuItem.listen(events.add);

      hmi.setTempo(70);
      await Future<void>.delayed(Duration.zero);
      expect(events, isEmpty);

      await sub.cancel();
    });
  });

  group('menu settings', () {
    test('program change channels are cached and announced', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final events = <MenuItemEvent>[];
      final sub = hmi.onMenuItem.listen(events.add);

      hmi.setPedalboardPrgCh(3);
      expect(
          await wire.next(),
          '${HMIProtocol.CMD_MENU_ITEM_CHANGE} '
          '${HMIProtocol.MENU_ID_PB_PRGCHNGE} 3');
      hmi.setSnapshotPrgCh(4);
      expect(
          await wire.next(),
          '${HMIProtocol.CMD_MENU_ITEM_CHANGE} '
          '${HMIProtocol.MENU_ID_SNAPSHOT_PRGCHGE} 4');
      await Future<void>.delayed(Duration.zero);

      // The page is rebuilt when it is opened again, so the value has to be
      // cached as well as announced.
      expect(hmi.menuItemValue(HMIProtocol.MENU_ID_PB_PRGCHNGE), 3);
      expect(hmi.menuItemValue(HMIProtocol.MENU_ID_SNAPSHOT_PRGCHGE), 4);
      expect(events.map((event) => event.value), [3, 4]);

      await sub.cancel();
    });
  });

  group('parameter setting', () {
    test('setParameter sends cps, including the virtual :bypass port',
        () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      hmi.setParameter('ratatouille', 'gain', 3.5);
      expect(await wire.next(),
          '${HMIProtocol.CMD_CONTROL_PARAM_SET} ratatouille gain 3.5');

      // 1 = bypassed; mod-ui turns this into its bypass command.
      hmi.setParameter('ratatouille', ':bypass', 1);
      expect(await wire.next(),
          '${HMIProtocol.CMD_CONTROL_PARAM_SET} ratatouille :bypass 1.0');
    });
  });

  group('pedalboard listing', () {
    test('listPedalboards pages and reports positions', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final result = hmi.listPedalboards(4);

      expect(await wire.next(), '${HMIProtocol.CMD_PEDALBOARDS} 4 0 4');
      final first = StringBuffer('r 1 12 0 9');
      for (var i = 0; i < 9; i++) {
        first.write(' "PB $i" ${i + 1}');
      }
      wire.send(first.toString());

      expect(await wire.next(), '${HMIProtocol.CMD_PEDALBOARDS} 1 8 4');
      final second = StringBuffer('r 1 12 5 12');
      for (var i = 5; i < 12; i++) {
        second.write(' "PB $i" ${i + 1}');
      }
      wire.send(second.toString());

      final entries = await result;
      expect(entries, hasLength(12));
      expect(entries.first.title, 'PB 0');
      expect(entries.first.index, 1, reason: 'printed index is 1-based');
      expect(entries.first.position, 0, reason: 'position is 0-based');
      expect(entries.last.title, 'PB 11');
      expect(entries.last.position, 11);
    });

    test('listPedalboards stops on a failed reply', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final result = hmi.listPedalboards(9);
      expect(await wire.next(), '${HMIProtocol.CMD_PEDALBOARDS} 4 0 9');
      wire.reply(-1);
      expect(await result, isEmpty);
    });
  });

  group('host command handling', () {
    test('ping is answered', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      wire.send(HMIProtocol.CMD_PING);
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
    });

    test('dwarf-only commands are acknowledged, not rejected', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      for (final command in [
        HMIProtocol.CMD_RESTORE,
        HMIProtocol.CMD_RESET_EEPROM,
        '${HMIProtocol.CMD_SCREENSHOT} 1 ignored',
        '${HMIProtocol.CMD_CONTROL_SET} 3 0.500000',
      ]) {
        wire.send(command);
        expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0',
            reason: command);
      }
    });

    test('pchng emits the pedalboard index', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final events = <PedalboardChangeEvent>[];
      final sub = hmi.onPedalboardChange.listen(events.add);

      wire.send('${HMIProtocol.CMD_PEDALBOARD_CHANGE} 2');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(events, hasLength(1));
      expect(events.single.index, 2);

      await sub.cancel();
    });

    test('sn tracks the current snapshot and emits', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final events = <SnapshotsEvent>[];
      final sub = hmi.onSnapshots.listen(events.add);

      wire.send('${HMIProtocol.CMD_SNAPSHOT_NAME_SET} 1 "VERSE"');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      // The handler then refreshes the list (the load has finished at this point).
      expect(await wire.next(), '${HMIProtocol.CMD_SNAPSHOTS} 4 0');
      wire.reply(1, '0 0 0');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(events, isNotEmpty);
      expect(events.last.currentIndex, 1);

      await sub.cancel();
    });

    test('an unknown command gets the firmware error text', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      wire.send('definitely_not_a_command');
      expect(await wire.next(), 'not found');
    });

    test('fpc paths are decoded as UTF-8', () async {
      final wire = await connect();
      expect(await wire.next(), HMIProtocol.CMD_TUNER_OFF);
      wire.reply();

      final events = <FileParamEvent>[];
      final sub = hmi.onFileParam.listen(events.add);

      wire.send('${HMIProtocol.CMD_FILE_PARAM_CURRENT} bass '
          'urn:param /var/lib/stom-pi/user-files/NAM Models/Bäss.nam');
      expect(await wire.next(), '${HMIProtocol.CMD_RESPONSE} 0');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(events, hasLength(1));
      expect(events.single.instance, 'bass');
      expect(events.single.paramUri, 'urn:param');
      expect(events.single.path,
          '/var/lib/stom-pi/user-files/NAM Models/Bäss.nam');

      await sub.cancel();
    });
  });
}

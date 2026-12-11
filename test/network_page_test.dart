import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/access_point.dart';
import 'package:stom_pi_hmi/network.dart';

ProcessResult _reply(String output, {int exitCode = 0}) =>
    ProcessResult(1, exitCode, output, '');

void main() {
  Future<void> pumpPage(
    WidgetTester tester, {
    required AccessPointClient client,
    String? wifiIp = '192.168.1.71',
  }) async {
    // Tall enough that both columns fit without scrolling (the page switches
    // to two columns at 640 px).
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: NetworkPage(
            accessPoint: client,
            wifiIp: () async => wifiIp,
            webPort: () => 80,
          ),
        ),
      ),
    );
    // initState -> wifiIp + status futures
    await tester.pump();
    await tester.pump();
  }

  testWidgets('shows the web URL and starts the access point', (tester) async {
    var active = false;
    final client = AccessPointClient(run: (executable, arguments) async {
      final action = arguments[2];
      if (action == 'start') active = true;
      if (action == 'stop') active = false;
      return _reply([
        'supported=yes',
        'active=${active ? 'yes' : 'no'}',
        'device=wlan0',
        'ssid=Stom-Pi',
        if (active) 'password=0123456789abcdef',
        if (active) 'ip=10.42.0.1',
        if (active) 'url=http://10.42.0.1:80',
        '',
      ].join('\n'));
    });

    await pumpPage(tester, client: client);

    expect(find.text('http://192.168.1.71:80'), findsOneWidget);
    expect(find.text('Start access point'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);

    await tester.tap(find.text('Start access point'));
    await tester.pump(); // busy
    await tester.pump(const Duration(milliseconds: 900)); // settle delay
    await tester.pump(); // status + wifi IP futures
    await tester.pump();

    expect(find.text('Stop access point'), findsOneWidget);
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('0123456789abcdef'), findsOneWidget);
    expect(find.text('http://10.42.0.1:80'), findsOneWidget);
    expect(find.textContaining('Scan to join'), findsOneWidget);
  });

  testWidgets('stops the access point', (tester) async {
    var active = true;
    final client = AccessPointClient(run: (executable, arguments) async {
      if (arguments[2] == 'stop') active = false;
      return _reply([
        'supported=yes',
        'active=${active ? 'yes' : 'no'}',
        'ssid=Stom-Pi',
        if (active) 'password=0123456789abcdef',
        if (active) 'ip=10.42.0.1',
        if (active) 'url=http://10.42.0.1:80',
        '',
      ].join('\n'));
    });

    await pumpPage(tester, client: client);
    expect(find.text('Stop access point'), findsOneWidget);

    await tester.tap(find.text('Stop access point'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();
    await tester.pump();

    expect(find.text('Start access point'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
  });

  testWidgets('reports an unsupported device without a start button',
      (tester) async {
    final client = AccessPointClient(
      run: (executable, arguments) async =>
          _reply('supported=no\nactive=no\nssid=Stom-Pi\n'),
    );

    await pumpPage(tester, client: client);

    expect(find.text('Not available on this device.'), findsOneWidget);
    expect(find.text('Start access point'), findsNothing);
  });

  testWidgets('shows a helper error and stays idle', (tester) async {
    var active = false;
    final client = AccessPointClient(run: (executable, arguments) async {
      final action = arguments[2];
      if (action == 'start') {
        return _reply('error=wlan0 does not support access point mode\n',
            exitCode: 1);
      }
      return _reply([
        'supported=yes',
        'active=${active ? 'yes' : 'no'}',
        'ssid=Stom-Pi',
        '',
      ].join('\n'));
    });

    await pumpPage(tester, client: client);
    await tester.tap(find.text('Start access point'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();
    await tester.pump();

    expect(
        find.text('wlan0 does not support access point mode'), findsOneWidget);
    expect(find.text('Start access point'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
  });
}

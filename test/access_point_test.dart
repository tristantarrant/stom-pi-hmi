import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/access_point.dart';
import 'package:stom_pi_hmi/network.dart';

void main() {
  group('parseAccessPointStatus', () {
    test('parses an active access point', () {
      final status = parseAccessPointStatus('''
supported=yes
active=yes
device=wlan0
ssid=Stom-Pi
password=0123456789abcdef
ip=10.42.0.1
url=http://10.42.0.1:80
''');

      expect(status, isNotNull);
      expect(status!.supported, isTrue);
      expect(status.active, isTrue);
      expect(status.ssid, 'Stom-Pi');
      expect(status.password, '0123456789abcdef');
      expect(status.ip, '10.42.0.1');
      expect(status.url, 'http://10.42.0.1:80');
      expect(status.error, isNull);
      expect(status.joinQr, 'WIFI:T:WPA;S:Stom-Pi;P:0123456789abcdef;;');
    });

    test('parses idle and error states', () {
      final idle =
          parseAccessPointStatus('supported=yes\nactive=no\nssid=Stom-Pi\n');
      expect(idle!.active, isFalse);
      expect(idle.password, isNull);
      expect(idle.joinQr, isNull);

      final error = parseAccessPointStatus('error=wlan0 not found');
      expect(error!.error, 'wlan0 not found');
      expect(error.supported, isFalse);
    });

    test('returns null without key=value lines', () {
      expect(parseAccessPointStatus(''), isNull);
      expect(parseAccessPointStatus('garbage'), isNull);
    });
  });

  group('wifiQrPayload', () {
    test('escapes the Wi-Fi QR special characters', () {
      expect(
        wifiQrPayload(ssid: 'a;b,c:d"e\\f', password: 'p;w'),
        r'WIFI:T:WPA;S:a\;b\,c\:d\"e\\f;P:p\;w;;',
      );
    });
  });

  group('AccessPointClient', () {
    test('runs the helper through sudo -n', () async {
      final calls = <List<String>>[];
      final client = AccessPointClient(run: (executable, arguments) async {
        calls.add([executable, ...arguments]);
        return ProcessResult(
            1, 0, 'supported=yes\nactive=yes\nssid=Stom-Pi\n', '');
      });

      final status = await client.start();

      expect(calls.single,
          ['sudo', '-n', AccessPointClient.defaultHelper, 'start']);
      expect(status.active, isTrue);
      expect(status.error, isNull);
    });

    test('reports the helper error line', () async {
      final client = AccessPointClient(
        run: (executable, arguments) async => ProcessResult(
          1,
          1,
          'error=wlan0 does not support access point mode\n',
          '',
        ),
      );

      final status = await client.status();

      expect(status.error, 'wlan0 does not support access point mode');
      expect(status.supported, isFalse);
    });

    test('turns a non-zero exit without an error line into an error', () async {
      final client = AccessPointClient(
        run: (executable, arguments) async =>
            ProcessResult(1, 3, 'supported=yes\nactive=no\n', ''),
      );

      final status = await client.status();

      expect(status.error, contains('exited with code 3'));
      expect(status.supported, isTrue);
    });

    test('turns an exception into an error status', () async {
      final client = AccessPointClient(
        run: (executable, arguments) async => throw Exception('no sudo'),
      );

      final status = await client.status();

      expect(status.error, contains('no sudo'));
    });
  });

  group('web UI port', () {
    test('reads the conffile and defaults to 80', () {
      expect(parseWebUiPort('MOD_DEVICE_WEBSERVER_PORT=8080\n'), 8080);
      expect(parseWebUiPort('  MOD_DEVICE_WEBSERVER_PORT="8081"\n'), 8081);
      expect(parseWebUiPort('#MOD_DEVICE_WEBSERVER_PORT=8080\n'), 80);
      expect(parseWebUiPort('MOD_DEVICE_WEBSERVER_PORT=nope\n'), 80);
      expect(parseWebUiPort(''), 80);
    });
  });
}

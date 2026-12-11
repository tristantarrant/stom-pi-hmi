import 'dart:async';
import 'dart:io';

/// State reported by `/usr/libexec/stom-pi-ap` (the root helper driven by the
/// Network page over sudo).
class AccessPointStatus {
  const AccessPointStatus({
    this.supported = false,
    this.active = false,
    this.ssid,
    this.password,
    this.ip,
    this.url,
    this.error,
  });

  /// True when NetworkManager and the Wi-Fi device both support AP mode.
  final bool supported;

  /// True while the `stom-pi-ap` connection is up.
  final bool active;

  final String? ssid;
  final String? password;
  final String? ip;

  /// Web UI address to use from a client of the access point.
  final String? url;

  final String? error;

  /// A `WIFI:` QR payload for joining the access point, once it has both an
  /// SSID and a passphrase (the passphrase is generated on the first start).
  String? get joinQr {
    final ssidValue = ssid;
    final passwordValue = password;
    if (ssidValue == null || ssidValue.isEmpty) return null;
    if (passwordValue == null || passwordValue.isEmpty) return null;
    return wifiQrPayload(ssid: ssidValue, password: passwordValue);
  }
}

/// Parses the helper's `key=value` output; null when there is no such line.
AccessPointStatus? parseAccessPointStatus(String output) {
  final values = <String, String>{};
  for (final raw in output.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final separator = line.indexOf('=');
    if (separator <= 0) continue;
    values[line.substring(0, separator)] = line.substring(separator + 1);
  }
  if (values.isEmpty) return null;

  final error = values['error'];
  return AccessPointStatus(
    supported: values['supported'] == 'yes',
    active: values['active'] == 'yes',
    ssid: values['ssid'],
    password: values['password'],
    ip: values['ip'],
    url: values['url'],
    error: error == null || error.isEmpty ? null : error,
  );
}

/// The `WIFI:T:WPA;S:<ssid>;P:<password>;;` payload scanned by phones to join a
/// WPA2 network. The special characters of the format are backslash-escaped.
String wifiQrPayload({required String ssid, required String password}) {
  String escape(String value) => value.replaceAllMapped(
        RegExp(r'([\\;,":])'),
        (match) => '\\${match[1]}',
      );
  return 'WIFI:T:WPA;S:${escape(ssid)};P:${escape(password)};;';
}

typedef ProcessRunner = Future<ProcessResult> Function(
    String executable, List<String> arguments);

/// Runs the root helper through `sudo -n` and parses its key=value reply.
class AccessPointClient {
  AccessPointClient({ProcessRunner? run, this.helper = defaultHelper})
      : _run = run ?? Process.run;

  static const String defaultHelper = '/usr/libexec/stom-pi-ap';

  final String helper;
  final ProcessRunner _run;

  Future<AccessPointStatus> status() => _call('status');

  Future<AccessPointStatus> start() => _call('start');

  Future<AccessPointStatus> stop() => _call('stop');

  Future<AccessPointStatus> _call(String action) async {
    try {
      final result = await _run('sudo', ['-n', helper, action])
          .timeout(const Duration(seconds: 45));
      final parsed = parseAccessPointStatus(result.stdout.toString());
      if (parsed == null) {
        return AccessPointStatus(error: _message(result));
      }
      if (result.exitCode != 0 && parsed.error == null) {
        return AccessPointStatus(
          supported: parsed.supported,
          active: parsed.active,
          ssid: parsed.ssid,
          password: parsed.password,
          ip: parsed.ip,
          url: parsed.url,
          error: _message(result),
        );
      }
      return parsed;
    } on TimeoutException {
      return const AccessPointStatus(
          error: 'Timed out waiting for the access point helper');
    } catch (e) {
      return AccessPointStatus(error: '$e');
    }
  }

  static String _message(ProcessResult result) {
    final stderr = result.stderr.toString().trim();
    if (stderr.isNotEmpty) return stderr;
    return 'stom-pi-ap exited with code ${result.exitCode}';
  }
}

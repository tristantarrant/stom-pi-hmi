import 'dart:io';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:network_info_plus/network_info_plus.dart';

import 'access_point.dart';
import 'qr.dart';

final _log = Logger('Network');

/// Port of the mod-ui webserver: `MOD_DEVICE_WEBSERVER_PORT` from
/// `/etc/default/stom-pi`, otherwise the launcher's default (80).
int parseWebUiPort(String conffile) {
  final match = RegExp(
    r'''^[ \t]*MOD_DEVICE_WEBSERVER_PORT=["']?([0-9]+)''',
    multiLine: true,
  ).firstMatch(conffile);
  final port = match == null ? null : int.tryParse(match.group(1)!);
  if (port == null || port < 1 || port > 65535) return 80;
  return port;
}

int webUiPort() {
  try {
    final file = File('/etc/default/stom-pi');
    if (!file.existsSync()) return 80;
    return parseWebUiPort(file.readAsStringSync());
  } catch (_) {
    return 80;
  }
}

/// Network page: the web UI address (QR) and the Wi-Fi access point.
///
/// The access point is driven by the root helper `/usr/libexec/stom-pi-ap`
/// through the package's sudoers drop-in. Starting it takes `wlan0` over
/// (NetworkManager shared mode: DHCP/DNS for the clients, NAT through Ethernet
/// when present); stopping it returns to the normal Wi-Fi connection.
class NetworkPage extends StatefulWidget {
  const NetworkPage({
    super.key,
    this.accessPoint,
    this.wifiIp,
    this.webPort,
  });

  /// Access-point helper client; tests inject one with a fake runner.
  final AccessPointClient? accessPoint;

  /// Wi-Fi address source; defaults to [NetworkInfo.getWifiIP].
  final Future<String?> Function()? wifiIp;

  /// Web UI port source; defaults to [webUiPort].
  final int Function()? webPort;

  @override
  State<NetworkPage> createState() => _NetworkPageState();
}

class _NetworkPageState extends State<NetworkPage> {
  late final AccessPointClient _ap = widget.accessPoint ?? AccessPointClient();
  late final Future<String?> Function() _wifiIp =
      widget.wifiIp ?? () => NetworkInfo().getWifiIP();
  late final int _port = (widget.webPort ?? webUiPort)();

  String? _stationIp;
  AccessPointStatus? _status;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    String? ip;
    try {
      ip = await _wifiIp();
    } catch (e) {
      _log.fine('Could not read the Wi-Fi address: $e');
    }
    final status = await _ap.status();
    if (!mounted) return;
    setState(() {
      _stationIp = ip;
      if (status.error == null) _status = status;
      _error = status.error;
      _loading = false;
    });
  }

  Future<void> _toggle() async {
    final status = _status;
    if (status == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final result = status.active ? await _ap.stop() : await _ap.start();
    final failure = result.error;
    // Give NetworkManager a moment to settle (drop the AP / reassociate)
    // before reading the address and the new state back.
    await Future<void>.delayed(const Duration(milliseconds: 800));
    final latest = await _ap.status();
    String? ip;
    try {
      ip = await _wifiIp();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (latest.error == null) _status = latest;
      _error = failure ?? latest.error;
      _stationIp = ip;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final station = _buildStationSection();
    final accessPoint = _buildAccessPointSection();
    return LayoutBuilder(
      builder: (context, constraints) {
        // Landscape appliance screen: two columns avoid scrolling.
        if (constraints.maxWidth >= 640) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 2,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: station,
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                flex: 3,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: accessPoint,
                ),
              ),
            ],
          );
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            station,
            const Divider(height: 32),
            accessPoint,
          ],
        );
      },
    );
  }

  Widget _title(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(text, style: Theme.of(context).textTheme.titleMedium),
    );
  }

  Widget _buildStationSection() {
    final ip = _stationIp;
    final hasIp = ip != null && ip.isNotEmpty;
    final url = hasIp ? 'http://$ip:$_port' : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('Web interface'),
        if (!hasIp) ...[
          const Text('Not connected to a network'),
          const SizedBox(height: 4),
          Text(
            'Start the access point below; after joining it, open the '
            'address shown there.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ] else ...[
          Center(child: WifiQrCard(data: url!, size: 180)),
          const SizedBox(height: 8),
          Center(
            child: SelectableText(url, style: const TextStyle(fontSize: 16)),
          ),
        ],
        const SizedBox(height: 12),
        Center(
          child: OutlinedButton.icon(
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh),
            label: const Text('Refresh'),
          ),
        ),
      ],
    );
  }

  Widget _field(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(label,
                style: const TextStyle(color: Colors.white54, fontSize: 13)),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAccessPointSection() {
    final status = _status;
    if (status == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('Access point'),
          Text(_error ?? 'Access point state unavailable'),
        ],
      );
    }
    if (!status.supported) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _title('Access point'),
          const Text('Not available on this device.'),
          const SizedBox(height: 4),
          Text(
            'It needs NetworkManager and a Wi-Fi interface that supports '
            'access point mode.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            _errorText(_error!),
          ],
        ],
      );
    }

    final active = status.active;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('Access point'),
        Row(
          children: [
            Icon(
              active ? Icons.wifi_tethering : Icons.wifi_tethering_off,
              size: 18,
              color: active ? Colors.green : Colors.white54,
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(active ? 'Active' : 'Off')),
          ],
        ),
        const SizedBox(height: 8),
        if (status.ssid != null) _field('SSID', status.ssid!),
        if (status.password != null && status.password!.isNotEmpty)
          _field('Password', status.password!),
        if (active && status.joinQr != null) ...[
          const SizedBox(height: 12),
          Center(child: WifiQrCard(data: status.joinQr!, size: 150)),
          const SizedBox(height: 4),
          Center(
            child: Text(
              'Scan to join the Pi’s network',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
        if (active && status.url != null) ...[
          const SizedBox(height: 10),
          Center(
            child: SelectableText(
              status.url!,
              style: const TextStyle(fontSize: 16),
            ),
          ),
        ],
        const SizedBox(height: 12),
        Text(
          active
              ? 'Clients that joined this network can open the address above. '
                  'The Pi stays off its normal Wi-Fi until the access point is '
                  'stopped.'
              : 'The access point takes over Wi-Fi, so the current network is '
                  'disconnected while it runs. With Ethernet plugged in its '
                  'clients also get internet access.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        if (_busy)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(8),
              child: CircularProgressIndicator(),
            ),
          )
        else
          FilledButton.icon(
            onPressed: _toggle,
            icon: Icon(active ? Icons.stop : Icons.wifi_tethering),
            label: Text(active ? 'Stop access point' : 'Start access point'),
          ),
        if (_error != null) ...[
          const SizedBox(height: 8),
          _errorText(_error!),
        ],
      ],
    );
  }

  Widget _errorText(String message) {
    return Text(
      message,
      style: const TextStyle(color: Colors.orange, fontSize: 12),
    );
  }
}

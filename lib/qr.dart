import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:qr_flutter/qr_flutter.dart';

final _log = Logger('QR');

/// The web UI's address as a QR code, on a light card.
///
/// A QR code must be dark modules on a light background with a quiet zone
/// around it: the app is dark, so rendering the symbol straight onto the
/// scaffold produced black-on-dark and no scanners could read it.
class WifiQrCard extends StatelessWidget {
  const WifiQrCard({super.key, required this.data, this.size = 220});

  final String data;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('wifi-qr-card'),
      padding: const EdgeInsets.all(20), // quiet zone (≈5 modules at this size)
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
      ),
      child: QrImageView(
        data: data,
        version: QrVersions.auto,
        size: size,
        padding: EdgeInsets.zero,
        backgroundColor: Colors.white,
        eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: Colors.black,
        ),
      ),
    );
  }
}

class LocalAddressQRWidget extends StatefulWidget {
  const LocalAddressQRWidget({super.key});

  @override
  State<LocalAddressQRWidget> createState() => _LocalAddressQRWidgetState();
}

class _LocalAddressQRWidgetState extends State<LocalAddressQRWidget> {
  static const _port = 8888;

  /// Empty while loading, and when the appliance has no Wi-Fi address (the
  /// code would then point at nothing useful, so none is drawn).
  String _qrData = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    String? wifiIP;
    try {
      wifiIP = await NetworkInfo().getWifiIP();
    } catch (e) {
      _log.warning('Could not read the Wi-Fi address: $e');
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _qrData = (wifiIP == null || wifiIP.isEmpty) ? '' : 'http://$wifiIP:$_port';
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_qrData.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Wi-Fi address not available'),
              const SizedBox(height: 8),
              Text(
                'Connect the appliance to Wi-Fi to show the web UI address.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: () {
                  setState(() {
                    _loading = true;
                  });
                  load();
                },
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        WifiQrCard(data: _qrData),
        const SizedBox(height: 12),
        SelectableText(
          _qrData,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 16),
        ),
      ],
    );
  }

  @override
  String toStringShort() {
    return 'Wi-Fi address';
  }
}

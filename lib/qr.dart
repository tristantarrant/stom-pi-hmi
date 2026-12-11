import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// A QR code on a light card.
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
        eyeStyle:
            const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
        dataModuleStyle: const QrDataModuleStyle(
          dataModuleShape: QrDataModuleShape.square,
          color: Colors.black,
        ),
      ),
    );
  }
}

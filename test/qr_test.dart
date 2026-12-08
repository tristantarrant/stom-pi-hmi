import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:stom_pi_hmi/qr.dart';

void main() {
  testWidgets('the QR code is dark on a light card with a quiet zone', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.black, // the app's dark theme
          body: Center(child: WifiQrCard(data: 'http://192.168.1.71:8888')),
        ),
      ),
    );

    final card = tester.widget<Container>(find.byKey(const ValueKey('wifi-qr-card')));
    final decoration = card.decoration! as BoxDecoration;
    expect(decoration.color, Colors.white);

    final padding = card.padding! as EdgeInsets;
    expect(padding.left, greaterThanOrEqualTo(16), reason: 'quiet zone');

    final qr = tester.widget<QrImageView>(find.byType(QrImageView));
    expect(qr.backgroundColor, Colors.white);
    expect(qr.dataModuleStyle.color, Colors.black);
    expect(qr.eyeStyle.color, Colors.black);
    expect(qr.padding, EdgeInsets.zero, reason: 'the card provides the quiet zone');
  });
}

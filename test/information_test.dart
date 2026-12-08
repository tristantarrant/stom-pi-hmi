import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/information.dart';

SystemInfo _info() => SystemInfo(
      version: '1.0.0-12',
      commit: '8113e85',
      buildDate: DateTime(2026, 12, 8, 18, 30),
      soundcard: 'UMC204HD 192k (hw:U192k)',
      cpu: 'Raspberry Pi 4 Model B Rev 1.5 · 4 cores',
      memory: '7.7 GB · 6.9 GB free',
    );

void main() {
  testWidgets('the panel lists version, build, soundcard, CPU and memory',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(body: InformationPanel(info: _info())),
      ),
    );

    expect(find.text('Information'), findsOneWidget);
    expect(find.text('1.0.0-12  ·  8113e85'), findsOneWidget);
    expect(find.text('2026-12-08 18:30'), findsOneWidget);
    expect(find.text('UMC204HD 192k (hw:U192k)'), findsOneWidget);
    expect(find.text('Raspberry Pi 4 Model B Rev 1.5 · 4 cores'), findsOneWidget);
    expect(find.text('7.7 GB · 6.9 GB free'), findsOneWidget);

    // one monochrome icon per row, drawn in a single muted colour
    for (final icon in const [
      Icons.tag,
      Icons.event_outlined,
      Icons.graphic_eq,
      Icons.memory,
      Icons.storage,
    ]) {
      final widget = tester.widget<Icon>(find.byIcon(icon));
      expect(widget.color, Colors.white60);
    }
  });

  testWidgets('an unknown build date is shown as unknown', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: InformationPanel(
            info: SystemInfo(
              version: '0.0.0-test',
              commit: '',
              buildDate: null,
              soundcard: 'not detected',
              cpu: '4 cores',
              memory: 'unknown',
            ),
          ),
        ),
      ),
    );

    expect(find.text('0.0.0-test'), findsOneWidget);
    expect(find.text('unknown'), findsNWidgets(2)); // build date + memory
  });
}

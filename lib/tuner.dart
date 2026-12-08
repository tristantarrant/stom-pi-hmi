import 'dart:async';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/hmi_protocol.dart';
import 'package:stom_pi_hmi/hmi_server.dart';

final _log = Logger('Tuner');

class TunerWidget extends StatefulWidget {
  final HMIServer? hmiServer;

  const TunerWidget({super.key, this.hmiServer});

  @override
  State<TunerWidget> createState() => _TunerWidgetState();
}

class _TunerWidgetState extends State<TunerWidget> {
  String _note = '-';
  double _frequency = 0;
  int _cents = 0;

  /// Set once any `ts` has arrived; false means the host is not streaming.
  bool _gotTunerData = false;

  /// Shown after a grace period when no `ts` has arrived yet.
  bool _noData = false;

  /// True when mod-ui refused to add its tuner plugin (usually missing gxtuner).
  bool _unavailable = false;
  Timer? _dataTimer;

  /// INPUT / REF FREQ / MUTE, the three settings the Dwarf exposes in its
  /// tuner menu. They start from the last value announced by the host.
  late int _input;
  late int _refFreq;
  late bool _mute;

  StreamSubscription<TunerEvent>? _tunerSubscription;
  StreamSubscription<TunerSettingsEvent>? _settingsSubscription;
  StreamSubscription<MenuItemEvent>? _menuSubscription;
  StreamSubscription<BootEvent>? _bootSubscription;
  StreamSubscription<void>? _connectSubscription;

  @override
  void initState() {
    super.initState();
    final hmi = widget.hmiServer;
    _input = hmi?.tunerInput ?? 1;
    _refFreq = hmi?.tunerRefFreq ?? 440;
    _mute = hmi?.tunerMute ?? false;
    _subscribeToTuner();
    _subscribeToSettings();
    _subscribeToConnection();
    _start();
  }

  void _start() {
    final hmi = widget.hmiServer;
    if (hmi == null) return;

    _armDataTimer();

    // HMIServer remembers that the tuner is wanted and re-sends `tn` after a
    // reconnect (mod-ui's tuner plugin is host state and does not survive a
    // mod-ui restart). Here we only surface an immediate host refusal.
    hmi.tunerOn().then((ok) {
      if (!mounted || ok || !hmi.connected) return;
      setState(() {
        _unavailable = true;
      });
    });
    _log.info('Tuner turned on');
  }

  void _armDataTimer() {
    _dataTimer?.cancel();
    _noData = false;
    _dataTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || _gotTunerData) return;
      setState(() {
        _noData = true;
      });
    });
  }

  void _subscribeToTuner() {
    final hmi = widget.hmiServer;
    if (hmi == null) return;

    _tunerSubscription = hmi.onTuner.listen((event) {
      setState(() {
        _gotTunerData = true;
        _noData = false;
        _frequency = event.frequency;
        _note = event.note;
        _cents = event.cents;
      });
    });
  }

  void _subscribeToSettings() {
    final hmi = widget.hmiServer;
    if (hmi == null) return;

    // `ti`/`tr` pushed by the host at (re)boot.
    _settingsSubscription = hmi.onTunerSettings.listen((event) {
      if (!mounted) return;
      setState(() {
        _input = event.input;
        _refFreq = event.refFreq;
      });
    });

    // The host can also announce the mute pref as a menu item, and `boot`
    // carries it; follow both so the chip never lies.
    _menuSubscription = hmi.onMenuItem.listen((event) {
      if (!mounted || event.menuId != HMIProtocol.MENU_ID_TUNER_MUTE) return;
      setState(() {
        _mute = event.value != 0;
      });
    });

    _bootSubscription = hmi.onBoot.listen((event) {
      if (!mounted) return;
      setState(() {
        _mute = event.tunerMute;
      });
    });
  }

  void _subscribeToConnection() {
    final hmi = widget.hmiServer;
    if (hmi == null) return;

    _connectSubscription = hmi.onConnected.listen((_) {
      // readings from the previous host session are stale; the server resends
      // `tn` for us, so wait for fresh data again.
      if (!mounted) return;
      setState(() {
        _frequency = 0;
        _note = '-';
        _cents = 0;
        _gotTunerData = false;
        _unavailable = false;
      });
      _armDataTimer();
    });
  }

  void _setInput(int input) {
    setState(() {
      _input = input;
    });
    _log.info('Tuner input: $input');
    widget.hmiServer?.setTunerInput(input);
  }

  void _setRefFreq(int freq) {
    final clamped =
        freq.clamp(HMIServer.tunerRefFreqMin, HMIServer.tunerRefFreqMax).toInt();
    setState(() {
      _refFreq = clamped;
    });
    _log.info('Tuner reference frequency: $clamped Hz');
    widget.hmiServer?.setTunerRefFreq(clamped);
  }

  void _setMute(bool mute) {
    setState(() {
      _mute = mute;
    });
    _log.info('Tuner mute: $mute');
    widget.hmiServer?.setTunerMute(mute);
  }

  @override
  void dispose() {
    _dataTimer?.cancel();
    _tunerSubscription?.cancel();
    _settingsSubscription?.cancel();
    _menuSubscription?.cancel();
    _bootSubscription?.cancel();
    _connectSubscription?.cancel();
    widget.hmiServer?.tunerOff();
    _log.info('Tuner turned off');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: _buildTunerDisplay(),
            ),
          ),
        ),
        _buildSettingsBar(),
      ],
    );
  }

  /// INPUT / REF FREQ / MUTE, mirroring the Dwarf's tuner tool menu.
  Widget _buildSettingsBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      decoration: const BoxDecoration(
        color: Colors.black26,
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceEvenly,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 24,
        runSpacing: 8,
        children: [
          _settingsGroup(
            'INPUT',
            OutlinedButton(
              onPressed: () => _setInput(_input == 1 ? 2 : 1),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                minimumSize: const Size(84, 36),
              ),
              child: Text('IN $_input'),
            ),
          ),
          _settingsGroup(
            'REFERENCE',
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  onPressed: _refFreq > HMIServer.tunerRefFreqMin
                      ? () => _setRefFreq(_refFreq - 1)
                      : null,
                  icon: const Icon(Icons.remove),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Lower reference frequency',
                ),
                SizedBox(
                  width: 78,
                  child: Text(
                    '$_refFreq Hz',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 18,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                IconButton(
                  onPressed: _refFreq < HMIServer.tunerRefFreqMax
                      ? () => _setRefFreq(_refFreq + 1)
                      : null,
                  icon: const Icon(Icons.add),
                  visualDensity: VisualDensity.compact,
                  tooltip: 'Raise reference frequency',
                ),
              ],
            ),
          ),
          _settingsGroup(
            'OUTPUT',
            FilterChip(
              label: Text(_mute ? 'Muted' : 'Audible'),
              selected: _mute,
              onSelected: _setMute,
              showCheckmark: false,
              avatar: Icon(_mute ? Icons.volume_off : Icons.volume_up, size: 18),
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }

  Widget _settingsGroup(String label, Widget child) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            letterSpacing: 1.2,
            color: Colors.grey,
          ),
        ),
        const SizedBox(height: 4),
        child,
      ],
    );
  }

  Widget _buildTunerDisplay() {
    final isInTune = _cents.abs() < 5;
    final noteColor = _note == '?' || _note == '-'
        ? Colors.grey
        : isInTune
            ? Colors.green
            : Colors.white;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Cents indicator
        _buildCentsIndicator(),
        const SizedBox(height: 24),
        // Note display
        Text(
          _note,
          style: TextStyle(
            fontSize: 120,
            fontWeight: FontWeight.bold,
            color: noteColor,
          ),
        ),
        const SizedBox(height: 8),
        // Frequency display
        Text(
          _frequency > 0 ? '${_frequency.toStringAsFixed(1)} Hz' : '',
          style: TextStyle(
            fontSize: 24,
            color: Colors.grey.shade400,
          ),
        ),
        if (_unavailable || (_noData && _note == '-')) ...[
          const SizedBox(height: 10),
          Text(
            _unavailable
                ? 'Tuner unavailable on the host'
                : 'Waiting for tuner data from the host',
            style: TextStyle(
              fontSize: 16,
              color: _unavailable ? Colors.orange : Colors.grey,
            ),
          ),
          if (_unavailable)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'check that the gxtuner plugin is installed (lv2ls | grep gxtuner)',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ),
        ],
        const SizedBox(height: 8),
        // Cents display
        Text(
          _note != '?' && _note != '-'
              ? '${_cents > 0 ? '+' : ''}$_cents cents'
              : '',
          style: TextStyle(
            fontSize: 20,
            color: isInTune ? Colors.green : Colors.orange,
          ),
        ),
      ],
    );
  }

  Widget _buildCentsIndicator() {
    return SizedBox(
      width: 300,
      height: 60,
      child: CustomPaint(
        painter: _CentsIndicatorPainter(
          cents: _cents,
          isActive: _note != '?' && _note != '-',
        ),
      ),
    );
  }
}

class _CentsIndicatorPainter extends CustomPainter {
  final int cents;
  final bool isActive;

  _CentsIndicatorPainter({required this.cents, required this.isActive});

  @override
  void paint(Canvas canvas, Size size) {
    final centerX = size.width / 2;
    final centerY = size.height / 2;

    // Draw background track
    final trackPaint = Paint()
      ..color = Colors.grey.shade800
      ..style = PaintingStyle.fill;

    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, centerY - 10, size.width, 20),
        const Radius.circular(10),
      ),
      trackPaint,
    );

    // Draw center marker
    final centerPaint = Paint()
      ..color = Colors.green
      ..style = PaintingStyle.fill;

    canvas.drawRect(
      Rect.fromLTWH(centerX - 2, centerY - 20, 4, 40),
      centerPaint,
    );

    // Draw tick marks
    final tickPaint = Paint()
      ..color = Colors.grey.shade600
      ..style = PaintingStyle.fill;

    for (int i = -4; i <= 4; i++) {
      if (i == 0) continue;
      final x = centerX + (i * size.width / 10);
      canvas.drawRect(
        Rect.fromLTWH(x - 1, centerY - 8, 2, 16),
        tickPaint,
      );
    }

    // Draw indicator needle
    if (isActive) {
      // Clamp cents to visible range (-50 to +50)
      final clampedCents = cents.clamp(-50, 50);
      final needleX = centerX + (clampedCents / 50 * size.width / 2);

      final isInTune = cents.abs() < 5;
      final needlePaint = Paint()
        ..color = isInTune ? Colors.green : Colors.orange
        ..style = PaintingStyle.fill;

      // Draw needle as triangle
      final path = Path()
        ..moveTo(needleX, centerY - 25)
        ..lineTo(needleX - 8, centerY + 15)
        ..lineTo(needleX + 8, centerY + 15)
        ..close();

      canvas.drawPath(path, needlePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _CentsIndicatorPainter oldDelegate) {
    return oldDelegate.cents != cents || oldDelegate.isActive != isActive;
  }
}

import 'dart:async';

import 'package:flutter/material.dart';

import 'system_stats.dart';

const _weekdays = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

String _two(int value) => value.toString().padLeft(2, '0');

/// 24-hour wall clock, `HH:mm`.
String formatClock(DateTime time) => '${_two(time.hour)}:${_two(time.minute)}';

/// Weekday and date, e.g. `Thursday, 10 December 2026`.
String formatDate(DateTime time) =>
    '${_weekdays[time.weekday - 1]}, ${time.day} '
    '${_months[time.month - 1]} ${time.year}';

/// What the clock pane shows; tapping the pane walks these in order.
enum ClockFace { clockAndDate, clock, system }

/// Clock/system pane for the split Home screen.
///
/// Tapping cycles clock+date → clock only → CPU/memory → clock+date. The CPU
/// and memory meters used to live in the pedalboard view's corner; they moved
/// here so the main pane stays clean. Time comes from the local system clock,
/// so the Pi needs a configured timezone and NTP.
class ClockPane extends StatefulWidget {
  const ClockPane({super.key, this.now, this.stats});

  /// Time source; tests inject a fixed clock. Defaults to [DateTime.now].
  final DateTime Function()? now;

  /// System stats source; tests inject fixed values. Defaults to reading
  /// `/proc/stat` and `/proc/meminfo`.
  final SystemStats? Function()? stats;

  @override
  State<ClockPane> createState() => _ClockPaneState();
}

class _ClockPaneState extends State<ClockPane> {
  late DateTime _now;
  Timer? _timer;
  ClockFace _face = ClockFace.clockAndDate;
  SystemStats? _stats;
  final SystemStatsSampler _sampler = SystemStatsSampler();

  DateTime _read() => (widget.now ?? DateTime.now)();

  SystemStats? _readStats() {
    final injected = widget.stats;
    return injected != null ? injected() : _sampler.sample();
  }

  @override
  void initState() {
    super.initState();
    _now = _read();
    // One timer for both faces: the clock only needs a rebuild when the minute
    // (or the day) changes; the meters want a fresh sample every second.
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = _read();
      if (_face == ClockFace.system) {
        setState(() {
          _now = next;
          _stats = _readStats();
        });
        return;
      }
      if (next.hour == _now.hour &&
          next.minute == _now.minute &&
          next.day == _now.day) {
        return;
      }
      setState(() => _now = next);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _cycleFace() {
    setState(() {
      _face = ClockFace.values[(_face.index + 1) % ClockFace.values.length];
      if (_face == ClockFace.system) _stats = _readStats();
    });
  }

  @override
  Widget build(BuildContext context) {
    final Widget child;
    switch (_face) {
      case ClockFace.clockAndDate:
        child = _buildClock(showDate: true);
      case ClockFace.clock:
        child = _buildClock(showDate: false);
      case ClockFace.system:
        child = _buildSystem();
    }
    return Semantics(
      button: true,
      label: _semanticsLabel(),
      child: InkWell(
        onTap: _cycleFace,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: child,
          ),
        ),
      ),
    );
  }

  String _semanticsLabel() => switch (_face) {
        ClockFace.clockAndDate => 'Clock. Tap to hide the date',
        ClockFace.clock => 'Clock. Tap to show CPU and memory',
        ClockFace.system => 'CPU and memory. Tap to show the clock',
      };

  Widget _buildClock({required bool showDate}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            formatClock(_now),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 76,
              fontWeight: FontWeight.w300,
              fontFamily: 'monospace',
              letterSpacing: 2,
              height: 1.0,
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeInOut,
          child: showDate
              ? Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      formatDate(_now),
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 18,
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildSystem() {
    final stats = _stats;
    if (stats == null || stats.isEmpty) {
      return const Text(
        'System stats unavailable',
        style: TextStyle(color: Colors.white54, fontSize: 14),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 220),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SystemMeter(label: 'CPU', value: stats.cpu),
          const SizedBox(height: 12),
          _SystemMeter(label: 'MEM', value: stats.memory),
        ],
      ),
    );
  }
}

/// Label + percentage over a colour-coded bar (green / orange / red).
class _SystemMeter extends StatelessWidget {
  const _SystemMeter({required this.label, required this.value});

  final String label;
  final double? value;

  @override
  Widget build(BuildContext context) {
    final v = value;
    final color = v == null
        ? Colors.white38
        : (v > 0.85 ? Colors.red : (v > 0.65 ? Colors.orange : Colors.green));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              label,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 14,
                fontWeight: FontWeight.bold,
                fontFamily: 'monospace',
              ),
            ),
            const Spacer(),
            Text(
              v == null ? '--' : '${(v * 100).round()}%',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: v ?? 0,
            minHeight: 10,
            backgroundColor: Colors.white12,
            valueColor: AlwaysStoppedAnimation(color),
          ),
        ),
      ],
    );
  }
}

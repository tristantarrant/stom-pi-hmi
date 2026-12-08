import 'dart:io';

import 'package:flutter/material.dart';

import 'version.dart';

/// Everything the Information panel shows, read from the system.
class SystemInfo {
  const SystemInfo({
    required this.version,
    required this.commit,
    required this.buildDate,
    required this.soundcard,
    required this.cpu,
    required this.memory,
  });

  final String version;
  final String commit;
  final DateTime? buildDate;
  final String soundcard;
  final String cpu;
  final String memory;
}

/// Reads the appliance's build and hardware details.
///
/// Everything comes from files (no platform plugins): the build stamp the
/// package installs next to the binary, jackd's configuration, and procfs.
Future<SystemInfo> readSystemInfo() async {
  final stamp = await _readBuildInfo();
  return SystemInfo(
    version: stamp['version'] ?? 'unknown',
    commit: stamp['commit'] ?? gitCommit,
    buildDate: DateTime.tryParse(stamp['date'] ?? '')?.toLocal(),
    soundcard: await _readSoundcard(),
    cpu: await _readCpu(),
    memory: await _readMemory(),
  );
}

Future<Map<String, String>> _readBuildInfo() async {
  final candidates = <String>{
    '${File(Platform.resolvedExecutable).parent.path}/build-info',
    '/usr/lib/stom-pi-hmi/build-info',
  };
  for (final path in candidates) {
    try {
      final file = File(path);
      if (!await file.exists()) continue;
      final values = <String, String>{};
      for (final line in (await file.readAsString()).split('\n')) {
        final eq = line.indexOf('=');
        if (eq > 0) values[line.substring(0, eq).trim()] = line.substring(eq + 1).trim();
      }
      if (values.isNotEmpty) return values;
    } catch (_) {
      // try the next location
    }
  }
  return const {};
}

/// jackd's card (`ALSA_DEVICE` in `/etc/jackd/jackd.conf`) with its channel
/// counts, e.g. `UMC204HD 192k · 2 in / 4 out`.
Future<String> _readSoundcard() async {
  String? device;
  try {
    final conf = await File('/etc/jackd/jackd.conf').readAsString();
    final match = RegExp(r'^\s*ALSA_DEVICE="?([^"\s]+)"?', multiLine: true).firstMatch(conf);
    device = match?.group(1);
  } catch (_) {}

  String? name;
  int? card;
  try {
    final cards = await File('/proc/asound/cards').readAsString();
    final re = RegExp(r'^\s*(\d+)\s+\[(\S+)\s*\]:\s*(\S+)\s*-\s*(.+)$', multiLine: true);
    for (final match in re.allMatches(cards)) {
      final index = int.parse(match.group(1)!);
      final short = match.group(2)!;
      final title = match.group(4)!.trim();
      if (device != null && short == device) {
        card = index;
        name = title;
        break;
      }
      // first USB card as a fallback when jackd's device is not present
      if (name == null && match.group(3)!.contains('USB')) {
        card = index;
        name = title;
      }
    }
  } catch (_) {}

  if (name == null) return device == null ? 'not detected' : '$device (not present)';

  final counts = await _channelCounts(card!);
  return counts == null ? name : '$name · $counts';
}

/// "2 in / 4 out" from the card's opened streams (falling back to the
/// interface capabilities in `stream0` when nothing has it open).
Future<String?> _channelCounts(int card) async {
  final playback = await _hwParamsChannels('/proc/asound/card$card/pcm0p/sub0/hw_params') ??
      await _streamChannels(card, 'Playback');
  final capture = await _hwParamsChannels('/proc/asound/card$card/pcm0c/sub0/hw_params') ??
      await _streamChannels(card, 'Capture');

  if (playback == null && capture == null) return null;
  final parts = <String>[];
  if (capture != null) parts.add('$capture in');
  if (playback != null) parts.add('$playback out');
  return parts.join(' / ');
}

Future<int?> _hwParamsChannels(String path) async {
  try {
    return parseHwParamsChannels(await File(path).readAsString());
  } catch (_) {
    return null;
  }
}

Future<int?> _streamChannels(int card, String section) async {
  try {
    return parseStreamChannels(await File('/proc/asound/card$card/stream0').readAsString(), section);
  } catch (_) {
    return null;
  }
}

/// `channels: 4` from an ALSA `hw_params` file; null while the PCM is closed.
int? parseHwParamsChannels(String hwParams) {
  final match = RegExp(r'^channels:\s*(\d+)', multiLine: true).firstMatch(hwParams);
  return match == null ? null : int.parse(match.group(1)!);
}

/// The first `Channels: N` inside the `Playback:` or `Capture:` block of an
/// ALSA `stream0` file (the interface capabilities).
int? parseStreamChannels(String stream, String section) {
  final start = stream.indexOf('$section:');
  if (start < 0) return null;
  final rest = stream.substring(start + section.length + 1);
  final next = RegExp(r'^\S', multiLine: true).firstMatch(rest);
  final block = next == null ? rest : rest.substring(0, next.start);
  final match = RegExp(r'Channels:\s*(\d+)').firstMatch(block);
  return match == null ? null : int.parse(match.group(1)!);
}

Future<String> _readCpu() async {
  var model = '';
  try {
    model = (await File('/sys/firmware/devicetree/base/model').readAsString())
        .replaceAll('\u0000', '')
        .trim();
  } catch (_) {}
  if (model.isEmpty) {
    try {
      final info = await File('/proc/cpuinfo').readAsString();
      final match = RegExp(r'^(?:model name|Model|Hardware)\s*:\s*(.+)$', multiLine: true)
          .firstMatch(info);
      model = match?.group(1)?.trim() ?? '';
    } catch (_) {}
  }
  final cores = Platform.numberOfProcessors;
  if (model.isEmpty) return '$cores cores';
  return '$model · $cores cores';
}

Future<String> _readMemory() async {
  try {
    final info = await File('/proc/meminfo').readAsString();
    final total = RegExp(r'^MemTotal:\s*(\d+) kB', multiLine: true).firstMatch(info);
    final free = RegExp(r'^MemAvailable:\s*(\d+) kB', multiLine: true).firstMatch(info);
    if (total == null) return 'unknown';
    final totalKb = int.parse(total.group(1)!);
    final freeKb = free == null ? null : int.parse(free.group(1)!);
    final totalGb = (totalKb / 1024 / 1024).toStringAsFixed(1);
    if (freeKb == null) return '$totalGb GB';
    final freeGb = (freeKb / 1024 / 1024).toStringAsFixed(1);
    return '$totalGb GB · $freeGb GB free';
  } catch (_) {
    return 'unknown';
  }
}

/// Opens the Information panel.
Future<void> showInformation(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (context) => const InformationPanel(),
  );
}

/// The panel itself, kept data-driven so it can be tested without a device.
class InformationPanel extends StatefulWidget {
  const InformationPanel({super.key, this.info});

  /// Pre-loaded info; when null the panel reads the system itself.
  final SystemInfo? info;

  @override
  State<InformationPanel> createState() => _InformationPanelState();
}

class _InformationPanelState extends State<InformationPanel> {
  SystemInfo? _info;

  @override
  void initState() {
    super.initState();
    _info = widget.info;
    if (_info == null) {
      readSystemInfo().then((info) {
        if (mounted) setState(() => _info = info);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    return Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.info_outline, size: 22, color: Colors.white70),
                  const SizedBox(width: 10),
                  Text('Information', style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                    tooltip: 'Close',
                  ),
                ],
              ),
              const Divider(height: 16),
              if (info == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else ...[
                _row(Icons.tag, 'Version',
                    info.commit.isEmpty ? info.version : '${info.version}  ·  ${info.commit}'),
                _row(Icons.event_outlined, 'Build', _formatDate(info.buildDate)),
                _row(Icons.graphic_eq, 'Soundcard', info.soundcard),
                _row(Icons.memory, 'CPU', info.cpu),
                _row(Icons.storage, 'Memory', info.memory),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: Colors.white60),
          const SizedBox(width: 12),
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: const TextStyle(fontSize: 13, color: Colors.white60),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }

  static String _formatDate(DateTime? date) {
    if (date == null) return 'unknown';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
  }
}

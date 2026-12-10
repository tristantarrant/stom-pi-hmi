import 'dart:io';

/// One CPU/memory sample. Values are fractions 0..1; a null value means the
/// corresponding `/proc` file could not be read (non-Linux, tests).
class SystemStats {
  const SystemStats({this.cpu, this.memory});

  final double? cpu;
  final double? memory;

  bool get isEmpty => cpu == null && memory == null;
}

/// Parses the aggregate `cpu` line of `/proc/stat` into `(total, idle)`
/// jiffies, where idle includes iowait. Returns null when the line is missing.
(int, int)? parseProcStat(String content) {
  for (final line in content.split('\n')) {
    if (!line.startsWith('cpu ')) continue;
    final values = <int>[];
    for (final field in line.split(RegExp(r'\s+')).skip(1)) {
      final value = int.tryParse(field);
      if (value == null) break;
      values.add(value);
    }
    // user nice system idle [iowait irq softirq steal ...]
    if (values.length < 4) return null;
    final total = values.reduce((a, b) => a + b);
    final idle = values[3] + (values.length > 4 ? values[4] : 0);
    return (total, idle);
  }
  return null;
}

/// Used share of RAM (0..1) from `/proc/meminfo`.
///
/// Prefers `MemAvailable` (what the kernel considers reclaimable) and falls
/// back to `MemFree` on old kernels.
double? parseProcMeminfo(String content) {
  int? total;
  int? available;
  int? free;
  for (final line in content.split('\n')) {
    final match =
        RegExp(r'^(MemTotal|MemAvailable|MemFree):\s*(\d+)').firstMatch(line);
    if (match == null) continue;
    final value = int.parse(match.group(2)!);
    if (match.group(1) == 'MemTotal') {
      total = value;
    } else if (match.group(1) == 'MemAvailable') {
      available = value;
    } else {
      free = value;
    }
  }
  final avail = available ?? free;
  if (total == null || total <= 0 || avail == null) return null;
  return ((total - avail) / total).clamp(0.0, 1.0);
}

/// Samples `/proc/stat` and `/proc/meminfo`.
///
/// CPU load is the busy share of the tick delta since the previous call, so the
/// sampler should be polled about once a second; the first call (no previous
/// sample) reports the average since boot. The reader is injectable for tests.
class SystemStatsSampler {
  SystemStatsSampler({String Function(String path)? readFile})
      : _readFile = readFile ?? _readSystemFile;

  final String Function(String path) _readFile;
  int? _lastTotal;
  int? _lastIdle;

  static String _readSystemFile(String path) => File(path).readAsStringSync();

  SystemStats sample() {
    double? cpu;
    try {
      final parsed = parseProcStat(_readFile('/proc/stat'));
      if (parsed != null) {
        final (total, idle) = parsed;
        final lastTotal = _lastTotal;
        final lastIdle = _lastIdle;
        if (lastTotal != null && lastIdle != null && total > lastTotal) {
          final delta = total - lastTotal;
          cpu = ((delta - (idle - lastIdle)) / delta).clamp(0.0, 1.0);
        } else if (total > 0) {
          cpu = ((total - idle) / total).clamp(0.0, 1.0);
        }
        _lastTotal = total;
        _lastIdle = idle;
      }
    } catch (_) {}
    double? memory;
    try {
      memory = parseProcMeminfo(_readFile('/proc/meminfo'));
    } catch (_) {}
    return SystemStats(cpu: cpu, memory: memory);
  }
}

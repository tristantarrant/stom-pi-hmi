import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/system_stats.dart';

void main() {
  group('parseProcStat', () {
    test('sums the fields and treats idle + iowait as idle', () {
      const content = '''
cpu  100 20 30 400 50 0 0 0 0 0
cpu0 50 10 15 200 25 0 0 0 0 0
''';
      expect(parseProcStat(content), (600, 450));
    });

    test('tolerates the short (pre-steal) field list', () {
      expect(parseProcStat('cpu 10 20 30 40'), (100, 40));
    });

    test('returns null without an aggregate line', () {
      expect(parseProcStat('cpu0 1 2 3 4\nintr 5'), isNull);
    });
  });

  group('parseProcMeminfo', () {
    test('uses MemAvailable', () {
      const content = '''
MemTotal:       1000000 kB
MemFree:         500000 kB
MemAvailable:    250000 kB
''';
      expect(parseProcMeminfo(content), 0.75);
    });

    test('falls back to MemFree on old kernels', () {
      expect(
        parseProcMeminfo('MemTotal: 1000 kB\nMemFree: 500 kB\n'),
        0.5,
      );
    });

    test('returns null without a usable total', () {
      expect(parseProcMeminfo('MemFree: 500 kB'), isNull);
      expect(parseProcMeminfo('MemTotal: 0 kB\nMemAvailable: 0 kB'), isNull);
    });

    test('clamps to 0..1', () {
      expect(
        parseProcMeminfo('MemTotal: 1000 kB\nMemAvailable: 2000 kB'),
        0.0,
      );
    });
  });

  group('SystemStatsSampler', () {
    String? stat;
    String? meminfo;

    SystemStatsSampler sampler() => SystemStatsSampler(
          readFile: (path) => switch (path) {
            '/proc/stat' => stat ?? (throw const FileSystemExceptionStub()),
            '/proc/meminfo' => meminfo ?? '',
            _ => '',
          },
        );

    test('first sample reports the average since boot', () {
      stat = 'cpu 100 0 100 200 50 0 0 0 0 0';
      meminfo = 'MemTotal: 1000 kB\nMemAvailable: 250 kB';
      final stats = sampler().sample();
      expect(stats.cpu, moreOrLessEquals(0.4444, epsilon: 0.001));
      expect(stats.memory, 0.75);
    });

    test('later samples use the tick delta', () {
      stat = 'cpu 100 0 100 200 50 0 0 0 0 0'; // total 450, idle 250
      meminfo = 'MemTotal: 1000 kB\nMemAvailable: 250 kB';
      final s = sampler();

      final first = s.sample();
      expect(first.cpu, moreOrLessEquals((450 - 250) / 450));

      stat = 'cpu 120 0 120 280 50 0 0 0 0 0'; // total 570, idle 330
      final second = s.sample();
      // delta total 120, delta idle 80 → 40/120 busy
      expect(second.cpu, moreOrLessEquals(40 / 120));
    });

    test('missing files leave the values null', () {
      stat = null;
      meminfo = null;
      final stats = sampler().sample();
      expect(stats.cpu, isNull);
      expect(stats.memory, isNull);
      expect(stats.isEmpty, isTrue);
    });
  });
}

/// Minimal stand-in so the fake reader can signal "file missing" without
/// importing dart:io in the assertions above.
class FileSystemExceptionStub implements Exception {
  const FileSystemExceptionStub();
}

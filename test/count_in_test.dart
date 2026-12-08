import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/count_in.dart';

void main() {
  ByteData bytes(Uint8List wav) => ByteData.sublistView(wav);

  test('count-in is exactly four beats at the given BPM', () {
    for (final bpm in [60, 90, 120, 174]) {
      final wav = buildCountInWav(bpm);
      final data = bytes(wav);
      final frames = (48000 * 4 * 60 / bpm).round();
      expect(wav.length, 44 + frames * 2 * 2, reason: '$bpm BPM');
      expect(data.getUint32(24, Endian.little), 48000, reason: 'sample rate');
      expect(data.getUint16(22, Endian.little), 2, reason: 'channels');
      expect(data.getUint16(34, Endian.little), 16, reason: 'bit depth');
      expect(data.getUint32(40, Endian.little), frames * 2 * 2, reason: 'data size');
    }
  });

  test('clicks land on the beats and the bar ends in silence', () {
    const bpm = 120; // beat = 500 ms
    final wav = buildCountInWav(bpm);
    final data = bytes(wav);
    final frames = (48000 * 4 * 60 / bpm).round();

    double peakAt(int frame) {
      var peak = 0;
      for (var i = 0; i < 480; i++) {
        final at = (frame + i) * 2;
        if (at + 1 >= frames * 2) break;
        peak = peak < data.getInt16(44 + at * 2, Endian.little).abs()
            ? data.getInt16(44 + at * 2, Endian.little).abs()
            : peak;
      }
      return peak.toDouble();
    }

    for (var beat = 0; beat < 4; beat++) {
      expect(peakAt((beat * 0.5 * 48000).round()), greaterThan(3000), reason: 'click $beat');
    }
    // between clicks and at the end of the bar there is silence
    expect(peakAt((0.30 * 48000).round()), 0);
    expect(peakAt((3.90 * 48000).round()), 0);
  });
}

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/count_in.dart';
import 'package:stom_pi_hmi/gst.dart';

/// End-to-end check of the FFI layer and the count-in pipeline, using a
/// `fakesink` so no audio device is needed. Skipped where libgstreamer (or its
/// base plugins) is not installed.
void main() {
  test('concat pipeline plays the count-in into the track', () async {
    if (!Gst.available) {
      markTestSkipped('libgstreamer is not available');
      return;
    }

    final dir = await Directory.systemTemp.createTemp('stom-pi-gst');
    final click = File('${dir.path}/count-in.wav');
    final track = File('${dir.path}/track.wav');
    // 4 beats at 120 BPM = 2 s each
    await click.writeAsBytes(buildCountInWav(120));
    await track.writeAsBytes(buildCountInWav(120));

    final description = 'concat name=c ! audioconvert ! audioresample ! '
        'audio/x-raw,channels=2 ! volume name=vol ! fakesink sync=true '
        'filesrc location="${click.path}" ! wavparse ! audioconvert ! audioresample ! c. '
        'filesrc location="${track.path}" ! decodebin ! audioconvert ! audioresample ! c.';

    final pipeline = Gst.i.parseLaunch(description);
    expect(pipeline, isNotNull, reason: 'pipeline failed to parse');

    pipeline!.setElementArg('vol', 'volume', '0.5');
    pipeline.setState(Gst.statePlaying);

    var position = 0;
    var finished = false;
    final deadline = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      position = pipeline.position() ?? position;
      if (pipeline.popMessageType(Gst.messageEos | Gst.messageError) != null) {
        finished = true;
        break;
      }
    }

    pipeline.dispose();
    await dir.delete(recursive: true);

    expect(finished, isTrue, reason: 'pipeline did not finish');
    // concat reports the position of the current segment only (that is why the
    // player keeps its own clock), so only the end-to-end run is asserted here.
    expect(position, greaterThan(0));
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('track-only pipeline reports the whole track duration', () async {
    if (!Gst.available) {
      markTestSkipped('libgstreamer is not available');
      return;
    }

    final dir = await Directory.systemTemp.createTemp('stom-pi-gst');
    final track = File('${dir.path}/track.wav');
    await track.writeAsBytes(buildCountInWav(120)); // 2 s

    // what TrackPlayer._probeDuration does before starting playback
    final pipeline = Gst.i.parseLaunch(
        'filesrc location="${track.path}" ! decodebin ! fakesink sync=false');
    expect(pipeline, isNotNull);
    pipeline!.setState(Gst.statePaused);
    Duration? duration;
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final us = pipeline.duration();
      if (us != null && us > 0) {
        duration = Duration(microseconds: us);
        break;
      }
    }
    pipeline.dispose();
    await dir.delete(recursive: true);

    expect(duration, isNotNull);
    expect(duration!.inMilliseconds, closeTo(2000, 100));
  }, timeout: const Timeout(Duration(seconds: 30)));
}

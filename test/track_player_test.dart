import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/track.dart';
import 'package:stom_pi_hmi/track_player.dart';

void main() {
  group('output pairs', () {
    test('pairs consecutive playback ports', () {
      const ports = '''
system:playback_1
system:playback_2
system:playback_3
system:playback_4
''';
      expect(parseOutputPairs(ports), [1, 3]);
    });

    test('ignores a trailing odd port and other clients', () {
      const ports = '''
system:playback_1
system:playback_2
system:playback_3
effect_9994:out
system:capture_1
system:playback_5
''';
      expect(parseOutputPairs(ports), [1]);
    });

    test('no ports', () {
      expect(parseOutputPairs('effect_1:in\neffect_1:out\n'), isEmpty);
    });
  });

  group('routing', () {
    test('selected pairs map to stereo destinations', () {
      expect(
        outputConnections([1, 3], clientName: 'stom-pi-player', sinkElement: 'jacksink'),
        [
          ('stom-pi-player:out_jacksink_1', 'system:playback_1'),
          ('stom-pi-player:out_jacksink_2', 'system:playback_2'),
          ('stom-pi-player:out_jacksink_1', 'system:playback_3'),
          ('stom-pi-player:out_jacksink_2', 'system:playback_4'),
        ],
      );
    });

    test('playerConnections reads our client out of jack_lsp -c', () {
      const lsp = '''
system:playback_1
   stom-pi-player:out_jacksink_1
effect_9994:in
   system:capture_1
stom-pi-player:out_jacksink_1
   system:playback_1
stom-pi-player:out_jacksink_2
   system:playback_3
''';
      expect(playerConnections(lsp, 'stom-pi-player'), [
        ('stom-pi-player:out_jacksink_1', 'system:playback_1'),
        ('stom-pi-player:out_jacksink_2', 'system:playback_3'),
      ]);
      expect(playerConnections(lsp, 'other-client'), isEmpty);
    });
  });

  group('pipeline description', () {
    test('plain track: decode -> stereo -> volume -> unconnected jack sink', () {
      final d = playerPipelineDescription(trackPath: '/music/song.mp3');
      expect(d, contains('filesrc location="/music/song.mp3" ! decodebin'));
      expect(d, contains('audio/x-raw,channels=2'));
      expect(d, contains('volume name=vol'));
      expect(d, contains('jackaudiosink name=jacksink client-name="stom-pi-player" connect=none'));
      expect(d, isNot(contains('concat')));
    });

    test('count-in: click and track joined by concat in one stream', () {
      final d = playerPipelineDescription(
        trackPath: '/music/song.flac',
        clickPath: '/tmp/count-in-120.wav',
      );
      expect(d, startsWith('concat name=c !'));
      expect(d, contains('filesrc location="/tmp/count-in-120.wav" ! wavparse'));
      expect(d, contains('filesrc location="/music/song.flac" ! decodebin'));
      expect(d, contains('! c.'));
      expect(d, contains('connect=none'));
    });

    test('paths with spaces and quotes are escaped', () {
      expect(escapeLocation('/music/my song "live".wav'), r'/music/my song \"live\".wav');
      final d = playerPipelineDescription(trackPath: '/a b/c"d.wav');
      expect(d, contains(r'location="/a b/c\"d.wav"'));
    });
  });

  group('host BPM', () {
    TrackInfo track(int? bpm) => TrackInfo(path: '/x/t.flac', title: 't', bpm: bpm, duration: null);

    test('starting a track hands its BPM to the host', () {
      final player = TrackPlayer();
      final seen = <int>[];
      player.onBpm = seen.add;

      player.applyTrackBpm(track(128));
      expect(seen, [128]);
      expect(player.followBpm, isTrue);
    });

    test('unknown BPM leaves the host tempo alone', () {
      final player = TrackPlayer();
      final seen = <int>[];
      player.onBpm = seen.add;

      player.applyTrackBpm(track(null));
      expect(seen, isEmpty);
    });

    test('the switch is honoured and persisted', () async {
      final dir = await Directory.systemTemp.createTemp('player-settings');
      addTearDown(() => dir.delete(recursive: true));
      final player = TrackPlayer(settingsDirectory: dir.path);
      final seen = <int>[];
      player.onBpm = seen.add;

      await player.setFollowBpm(false);
      player.applyTrackBpm(track(90));
      expect(seen, isEmpty);

      final reloaded = TrackPlayer(settingsDirectory: dir.path);
      final settings = File('${dir.path}/player.json');
      expect(await settings.exists(), isTrue);
      await reloaded.initialise();
      expect(reloaded.followBpm, isFalse);
    });
  });
}

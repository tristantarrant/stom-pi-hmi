import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/count_in.dart';
import 'package:stom_pi_hmi/track.dart';

/// ID3v2.3 tag with a single TBPM frame.
Uint8List id3WithBpm(int bpm) {
  final text = '\x00120'.replaceFirst('120', '$bpm');
  final frame = BytesBuilder()
    ..add('TBPM'.codeUnits)
    ..add([0, 0, 0, text.length]) // size, big endian
    ..add([0, 0]) // flags
    ..add(text.codeUnits);
  final body = frame.toBytes();
  final size = body.length;
  final syncsafe = [(size >> 21) & 0x7F, (size >> 14) & 0x7F, (size >> 7) & 0x7F, size & 0x7F];
  return Uint8List.fromList(['ID3'.codeUnits, [3, 0, 0]].expand((e) => e).toList()
    ..addAll(syncsafe)
    ..addAll(body));
}

/// Ogg page with an `OpusTags` packet, the way ffmpeg writes it.
Uint8List oggOpusWithBpm(String bpm) {
  final comments = BytesBuilder()
    ..add([13, 0, 0, 0]) // vendor length
    ..add('Lavf62.12.102'.codeUnits)
    ..add([3, 0, 0, 0]); // three comments
  for (final entry in ['language=eng', 'encoder=Lavf62.12.102', 'BPM=$bpm']) {
    final bytes = entry.codeUnits;
    comments
      ..add([bytes.length, 0, 0, 0])
      ..add(bytes);
  }
  final packet = BytesBuilder()
    ..add('OpusTags'.codeUnits)
    ..add(comments.toBytes());
  final payload = packet.toBytes();

  final pageHeader = Uint8List(27);
  pageHeader.setRange(0, 4, 'OggS'.codeUnits);
  pageHeader[4] = 0; // version
  pageHeader[5] = 4; // header type: beginning of stream
  pageHeader[26] = 1; // one segment
  return Uint8List.fromList([...pageHeader, payload.length, ...payload]);
}

/// Minimal FLAC file: STREAMINFO + VORBIS_COMMENT (`BPM=...`).
Uint8List flacWithBpm(int bpm, {int rate = 44100, int seconds = 10}) {
  final total = rate * seconds;
  final info = Uint8List(34);
  info[10] = rate >> 12;
  info[11] = (rate >> 4) & 0xFF;
  info[12] = ((rate & 0x0F) << 4) | (1 << 1) | ((16 - 1) >> 4);
  info[13] = ((16 - 1) & 0x0F) << 4 | (total >> 32);
  info[14] = (total >> 24) & 0xFF;
  info[15] = (total >> 16) & 0xFF;
  info[16] = (total >> 8) & 0xFF;
  info[17] = total & 0xFF;

  final entry = 'BPM=$bpm'.codeUnits;
  final comment = BytesBuilder()
    ..add([4, 0, 0, 0]) // vendor length
    ..add('test'.codeUnits)
    ..add([1, 0, 0, 0]) // one entry
    ..add([entry.length, 0, 0, 0])
    ..add(entry);
  final commentBytes = comment.toBytes();

  final out = BytesBuilder()..add('fLaC'.codeUnits);
  out
    ..add([0x00]) // STREAMINFO, not last
    ..add([0, 0, info.length])
    ..add(info);
  out
    ..add([0x84]) // VORBIS_COMMENT, last
    ..add([(commentBytes.length >> 16) & 0xFF, (commentBytes.length >> 8) & 0xFF, commentBytes.length & 0xFF])
    ..add(commentBytes);
  return out.toBytes();
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('stom-pi-track-test');
  });
  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  group('BPM from tags', () {
    test('ID3v2 TBPM', () async {
      final file = File('${dir.path}/backing.mp3');
      await file.writeAsBytes(id3WithBpm(128));
      expect(await readBpm(file.path), 128);
    });

    test('FLAC Vorbis comment', () async {
      final file = File('${dir.path}/backing.flac');
      await file.writeAsBytes(flacWithBpm(96));
      expect(await readBpm(file.path), 96);
    });

    test('Ogg Opus OpusTags (float value)', () async {
      final file = File('${dir.path}/Everlong.opus');
      await file.writeAsBytes(oggOpusWithBpm('158'));
      expect(await readBpm(file.path), 158);

      final float = File('${dir.path}/float.opus');
      await float.writeAsBytes(oggOpusWithBpm('87.50'));
      expect(await readBpm(float.path), 88);
    });

    test('Ogg Vorbis comment header', () {
      final entry = 'BPM=133'.codeUnits;
      final block = BytesBuilder()
        ..add([0x03, ...'vorbis'.codeUnits])
        ..add([4, 0, 0, 0])
        ..add('test'.codeUnits)
        ..add([1, 0, 0, 0])
        ..add([entry.length, 0, 0, 0])
        ..add(entry);
      expect(bpmFromOggTags(block.toBytes()), 133);
    });

    test('sidecar wins over the file name', () async {
      final file = File('${dir.path}/tune [120].wav');
      await file.writeAsBytes(buildCountInWav(120));
      await File('${file.path}.bpm').writeAsString('84');
      expect(await readBpm(file.path), 84);
    });

    test('no BPM anywhere', () async {
      final file = File('${dir.path}/untitled.wav');
      await file.writeAsBytes(buildCountInWav(120));
      expect(await readBpm(file.path), isNull);
    });
  });

  group('BPM from the file name', () {
    test('bracket and bpm suffix forms', () {
      expect(bpmFromFilename('/x/Song [120].flac'), 120);
      expect(bpmFromFilename('/x/Song_96_bpm.wav'), 96);
      expect(bpmFromFilename('/x/Song (140).mp3'), 140);
      expect(bpmFromFilename('/x/Song.flac'), isNull);
      expect(bpmFromFilename('/x/Year 2020 take.wav'), isNull); // out of range
    });
  });

  test('vorbis comment parser tolerates extra entries', () {
    final entry = 'TITLE=Test'.codeUnits;
    final bpm = 'BPM=133'.codeUnits;
    final comment = BytesBuilder()
      ..add([0, 0, 0, 0])
      ..add([2, 0, 0, 0])
      ..add([entry.length, 0, 0, 0])
      ..add(entry)
      ..add([bpm.length, 0, 0, 0])
      ..add(bpm);
    expect(bpmFromVorbisComment(comment.toBytes()), 133);
  });

  group('scanTracks', () {
    test('finds playable files recursively and reads BPM + duration', () async {
      final sub = await Directory('${dir.path}/Set A').create();
      final wav = File('${sub.path}/Groove [100].wav');
      await wav.writeAsBytes(buildCountInWav(100)); // exactly 4 beats
      await File('${dir.path}/note.txt').writeAsString('not a track');

      final tracks = await scanTracks(dir);
      expect(tracks, hasLength(1));
      expect(tracks.single.title, 'Set A/Groove [100]');
      expect(tracks.single.bpm, 100);
      expect(tracks.single.hasCountIn, isTrue);
      // 4 beats at 100 BPM = 2.4 s
      expect(tracks.single.duration!.inMilliseconds, closeTo(2400, 2));
    });
  });
}

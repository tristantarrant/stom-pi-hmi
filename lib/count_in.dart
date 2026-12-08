import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

const _rate = 48000;
const _channels = 2;

/// One bar of 4/4 clicks at [bpm], stereo 48 kHz 16-bit WAV.
///
/// The buffer is exactly four beats long, so the track that follows starts on
/// the next downbeat. The first click is higher and louder (an accent).
Uint8List buildCountInWav(int bpm) {
  final beat = 60.0 / bpm;
  final clickLength = <double>[0.055, 0.040, 0.040, 0.040];
  final clickFreq = <double>[1500, 1000, 1000, 1000];
  final clickAmp = <double>[0.60, 0.42, 0.42, 0.42];

  final total = (beat * 4 * _rate).round();
  final pcm = Int16List(total * _channels);

  for (var k = 0; k < 4; k++) {
    final start = (beat * k * _rate).round();
    final length = (clickLength[k] * _rate).round();
    final freq = clickFreq[k];
    final amp = clickAmp[k];
    final attack = (0.002 * _rate).round().clamp(1, length);

    for (var i = 0; i < length; i++) {
      final t = i / _rate;
      // short attack, exponential decay: a click, no thump
      final env = (i < attack ? i / attack : math.exp(-6.0 * (t - attack / _rate) / clickLength[k]));
      final s = math.sin(2 * math.pi * freq * t) * amp * env;
      final v = (s * 32767).round().clamp(-32768, 32767);
      final at = (start + i) * _channels;
      if (at + 1 >= pcm.length) break;
      pcm[at] = v;
      pcm[at + 1] = v;
    }
  }

  return _wavBytes(pcm);
}

Uint8List _wavBytes(Int16List pcm) {
  final dataBytes = pcm.lengthInBytes;
  final out = ByteData(44 + dataBytes);
  void ascii(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      out.setUint8(off + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  out.setUint32(4, 36 + dataBytes, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  out.setUint32(16, 16, Endian.little);
  out.setUint16(20, 1, Endian.little); // PCM
  out.setUint16(22, _channels, Endian.little);
  out.setUint32(24, _rate, Endian.little);
  out.setUint32(28, _rate * _channels * 2, Endian.little);
  out.setUint16(32, _channels * 2, Endian.little);
  out.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  out.setUint32(40, dataBytes, Endian.little);
  for (var i = 0; i < pcm.length; i++) {
    out.setInt16(44 + i * 2, pcm[i], Endian.little);
  }
  return out.buffer.asUint8List();
}

/// Writes (or reuses) the count-in WAV for [bpm] and returns its path.
Future<File> countInFile(int bpm) async {
  final dir = Directory('${Directory.systemTemp.path}/stom-pi-player');
  if (!await dir.exists()) await dir.create(recursive: true);
  final file = File('${dir.path}/count-in-$bpm.wav');
  if (!await file.exists() || (await file.length()) == 0) {
    await file.writeAsBytes(buildCountInWav(bpm));
  }
  return file;
}

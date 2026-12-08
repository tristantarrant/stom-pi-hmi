import 'dart:io';
import 'dart:typed_data';

/// Extensions the GStreamer plugins we depend on can decode.
const trackExtensions = {'.mp3', '.flac', '.wav', '.aif', '.aiff', '.ogg', '.opus', '.m4a'};

/// One backing track found on disk.
class TrackInfo {
  const TrackInfo({
    required this.path,
    required this.title,
    required this.bpm,
    required this.duration,
  });

  final String path;

  /// File name without extension, relative to the tracks folder.
  final String title;

  /// BPM from the tags / sidecar / file name, `null` when unknown.
  final int? bpm;

  /// Duration from the container (WAV/FLAC only); the player prefers the
  /// value GStreamer reports.
  final Duration? duration;

  bool get hasCountIn => bpm != null;
}

/// Directory the player browses: the shared MOD user-file folder that the web
/// UI's file pickers already expose.
Directory tracksDirectory() {
  final env = Platform.environment['MOD_USER_FILES_DIR'];
  final base = (env != null && env.isNotEmpty) ? env : '/var/lib/stom-pi/user-files';
  return Directory('$base/Audio Tracks');
}

/// Recursively lists the playable files in [dir], sorted by name.
Future<List<TrackInfo>> scanTracks(Directory dir) async {
  final out = <TrackInfo>[];
  if (!await dir.exists()) return out;

  final root = dir.path.endsWith('/') ? dir.path : '${dir.path}/';
  await for (final entity in dir.list(recursive: true, followLinks: true)) {
    if (entity is! File) continue;
    final ext = _extension(entity.path);
    if (!trackExtensions.contains(ext)) continue;
    final rel = entity.path.substring(root.length);
    out.add(TrackInfo(
      path: entity.path,
      title: rel.substring(0, rel.length - ext.length),
      bpm: await readBpm(entity.path),
      duration: await _containerDuration(entity.path),
    ));
  }

  out.sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  return out;
}

String _extension(String path) {
  final slash = path.lastIndexOf('/');
  final dot = path.lastIndexOf('.');
  if (dot <= slash) return '';
  return path.substring(dot).toLowerCase();
}

/// BPM for [path]: sidecar `.bpm`, then container tags, then the file name.
Future<int?> readBpm(String path) async {
  final sidecar = File('$path.bpm');
  if (await sidecar.exists()) {
    final value = int.tryParse((await sidecar.readAsString()).trim());
    if (value != null && value >= 20 && value <= 400) return value;
  }

  try {
    final file = File(path);
    final raf = await file.open();
    try {
      final head = await raf.read(16);
      int? tagged;
      if (head.length >= 10 && head[0] == 0x49 && head[1] == 0x44 && head[2] == 0x33) {
        tagged = await _bpmFromId3v2(raf);
      } else if (head.length >= 4 && head[0] == 0x66 && head[1] == 0x4C && head[2] == 0x61 && head[3] == 0x43) {
        tagged = await _bpmFromFlac(raf);
      } else if (head.length >= 4 && head[0] == 0x4F && head[1] == 0x67 && head[2] == 0x67 && head[3] == 0x53) {
        // Ogg (Opus / Vorbis): the comment packet sits in the first pages
        await raf.setPosition(0);
        tagged = bpmFromOggTags(await raf.read(1 << 20));
      }
      if (tagged != null && tagged >= 20 && tagged <= 400) return tagged;
    } finally {
      await raf.close();
    }
  } catch (_) {
    // unreadable/corrupt: fall through to the file name
  }

  return bpmFromFilename(path);
}

/// `... [120].flac`, `... 120bpm.mp3`, `..._96_bpm.wav`.
int? bpmFromFilename(String path) {
  final name = path.split('/').last;
  final patterns = [
    RegExp(r'[\[\(]\s*(\d{2,3})\s*[\]\)]'),
    RegExp(r'(\d{2,3})\s*bpm', caseSensitive: false),
    RegExp(r'[_\- ](\d{2,3})[_\- ]'),
  ];
  for (final re in patterns) {
    final m = re.firstMatch(name);
    if (m == null) continue;
    final value = int.tryParse(m.group(1)!);
    if (value != null && value >= 20 && value <= 400) return value;
  }
  return null;
}

/// Locates the `TBPM` frame of an ID3v2 tag (v2.2 `TBP`).
Future<int?> _bpmFromId3v2(RandomAccessFile raf) async {
  await raf.setPosition(0);
  final header = await raf.read(10);
  if (header.length < 10) return null;

  final major = header[3];
  final flags = header[5];
  final size = _syncsafe(header, 6);

  var pos = 10;
  if (flags & 0x40 != 0 && major >= 3) {
    // extended header
    await raf.setPosition(pos);
    final ext = await raf.read(4);
    if (ext.length < 4) return null;
    pos += (major == 4 ? _syncsafe(ext, 0) : _be32(ext, 0)) + 4;
  }

  final idLength = major == 2 ? 3 : 4;
  final frameHeader = idLength + (major == 2 ? 3 : 6);
  final end = 10 + size;

  while (pos + frameHeader <= end) {
    await raf.setPosition(pos);
    final h = await raf.read(frameHeader);
    if (h.length < frameHeader) return null;

    final id = String.fromCharCodes(h.sublist(0, idLength));
    if (id.codeUnitAt(0) == 0) return null; // padding

    final frameSize = major == 2
        ? _be24(h, 3)
        : (major == 3 ? _be32(h, 4) : _syncsafe(h, 4));
    if (frameSize <= 0 || frameSize > size) return null;

    if (id == 'TBPM' || id == 'TBP') {
      final data = await raf.read(frameSize);
      return _parseTagText(data);
    }
    pos += frameHeader + frameSize;
  }
  return null;
}

/// Locates the `BPM` entry of a FLAC Vorbis comment block.
Future<int?> _bpmFromFlac(RandomAccessFile raf) async {
  var pos = 4;
  while (true) {
    await raf.setPosition(pos);
    final head = await raf.read(4);
    if (head.length < 4) return null;
    final last = head[0] & 0x80 != 0;
    final type = head[0] & 0x7F;
    final length = _be24(head, 1);
    pos += 4;

    if (type == 4) {
      await raf.setPosition(pos);
      final block = await raf.read(length);
      return bpmFromVorbisComment(block);
    }
    if (last) return null;
    pos += length;
  }
}

/// Parses `BPM=` / `TBPM=` out of a Vorbis comment block (FLAC / Ogg).
int? bpmFromVorbisComment(List<int> block) => _bpmFromComments(block, 0);

/// Parses the comment packet of an Ogg stream (Opus `OpusTags` or the Vorbis
/// `\x03vorbis` header). Ogg pages are stored in order, so the packet can be
/// found by scanning the first pages of the file.
int? bpmFromOggTags(List<int> bytes) {
  final opus = 'OpusTags'.codeUnits;
  var index = _indexOf(bytes, opus);
  if (index >= 0) return _bpmFromComments(bytes, index + opus.length);

  final vorbis = <int>[0x03, ...'vorbis'.codeUnits];
  index = _indexOf(bytes, vorbis);
  if (index >= 0) return _bpmFromComments(bytes, index + vorbis.length);

  return null;
}

int _indexOf(List<int> haystack, List<int> needle) {
  final last = haystack.length - needle.length;
  for (var i = 0; i <= last; i++) {
    var match = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        match = false;
        break;
      }
    }
    if (match) return i;
  }
  return -1;
}

int? _bpmFromComments(List<int> block, int start) {
  try {
    var pos = start;
    if (pos + 4 > block.length) return null;
    final vendorLength = _le32(block, pos);
    pos += 4 + vendorLength;
    if (pos + 4 > block.length) return null;
    final count = _le32(block, pos);
    pos += 4;
    for (var i = 0; i < count && pos + 4 <= block.length; i++) {
      final length = _le32(block, pos);
      pos += 4;
      if (length < 0 || pos + length > block.length) return null;
      final entry = String.fromCharCodes(block.sublist(pos, pos + length));
      pos += length;
      final eq = entry.indexOf('=');
      if (eq <= 0) continue;
      final key = entry.substring(0, eq).toUpperCase();
      if (key == 'BPM' || key == 'TBPM') {
        final value = _bpmNumber(entry.substring(eq + 1));
        if (value != null) return value;
      }
    }
  } catch (_) {
    // malformed comment block
  }
  return null;
}

/// Taggers write BPM as an integer or as a float ("87.50").
int? _bpmNumber(String text) {
  final value = double.tryParse(text.trim());
  if (value == null) return null;
  final rounded = value.round();
  return (rounded >= 20 && rounded <= 400) ? rounded : null;
}

/// First text value of an ID3 frame, honouring its encoding byte.
int? _parseTagText(Uint8List data) {
  if (data.isEmpty) return null;
  final encoding = data[0];
  final body = data.sublist(1);
  String text;
  if (encoding == 1 || encoding == 2) {
    final units = <int>[];
    var i = (encoding == 1 && body.length >= 2 && body[0] == 0xFF && body[1] == 0xFE) ? 2 : 0;
    if (encoding == 1 && body.length >= 2 && body[0] == 0xFE && body[1] == 0xFF) i = 2;
    final little = encoding == 1 && !(body.length >= 2 && body[0] == 0xFE && body[1] == 0xFF);
    for (; i + 1 < body.length; i += 2) {
      final unit = little ? body[i] | (body[i + 1] << 8) : (body[i] << 8) | body[i + 1];
      if (unit == 0) break;
      units.add(unit);
    }
    text = String.fromCharCodes(units);
  } else {
    final end = body.indexOf(0);
    text = String.fromCharCodes(end < 0 ? body : body.sublist(0, end));
  }
  return _bpmNumber(text);
}

int _syncsafe(List<int> b, int off) =>
    (b[off] & 0x7F) << 21 | (b[off + 1] & 0x7F) << 14 | (b[off + 2] & 0x7F) << 7 | (b[off + 3] & 0x7F);

int _be32(List<int> b, int off) => b[off] << 24 | b[off + 1] << 16 | b[off + 2] << 8 | b[off + 3];

int _be24(List<int> b, int off) => b[off] << 16 | b[off + 1] << 8 | b[off + 2];

int _le32(List<int> b, int off) => b[off] | b[off + 1] << 8 | b[off + 2] << 16 | b[off + 3] << 24;

/// Duration of a WAV or FLAC file without decoding it (used when GStreamer
/// cannot report one).
Future<Duration?> _containerDuration(String path) async {
  try {
    final raf = await File(path).open();
    try {
      final head = await raf.read(12);
      if (head.length >= 12 && head[0] == 0x52 && head[1] == 0x49 && head[2] == 0x46 && head[3] == 0x46) {
        return await _wavDuration(raf);
      }
      if (head.length >= 4 && head[0] == 0x66 && head[1] == 0x4C && head[2] == 0x61 && head[3] == 0x43) {
        return await _flacDuration(raf);
      }
    } finally {
      await raf.close();
    }
  } catch (_) {}
  return null;
}

Future<Duration?> _wavDuration(RandomAccessFile raf) async {
  var pos = 12;
  var byteRate = 0;
  var dataSize = -1;
  while (true) {
    await raf.setPosition(pos);
    final chunk = await raf.read(8);
    if (chunk.length < 8) break;
    final id = String.fromCharCodes(chunk.sublist(0, 4));
    final size = _le32(chunk, 4);
    pos += 8;
    if (id == 'fmt ') {
      final fmt = await raf.read(12);
      if (fmt.length >= 12) byteRate = _le32(fmt, 8);
      pos += size + (size.isOdd ? 1 : 0);
    } else if (id == 'data') {
      dataSize = size;
      break;
    } else {
      pos += size + (size.isOdd ? 1 : 0);
    }
  }
  if (byteRate <= 0 || dataSize < 0) return null;
  return Duration(microseconds: (dataSize * 1000000 / byteRate).round());
}

Future<Duration?> _flacDuration(RandomAccessFile raf) async {
  await raf.setPosition(4);
  final head = await raf.read(4);
  if (head.length < 4 || (head[0] & 0x7F) != 0) return null;
  final info = await raf.read(_be24(head, 1));
  if (info.length < 18) return null;
  final rate = (info[10] << 12) | (info[11] << 4) | (info[12] >> 4);
  final total = ((info[13] & 0x0F) << 32) | (info[14] << 24) | (info[15] << 16) | (info[16] << 8) | info[17];
  if (rate <= 0 || total <= 0) return null;
  return Duration(microseconds: (total * 1000000 / rate).round());
}

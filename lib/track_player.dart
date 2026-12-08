import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import 'count_in.dart';
import 'gst.dart';
import 'track.dart';

final _log = Logger('Player');

enum PlayerState { stopped, playing, paused, unavailable }

/// Backing-track player that lives outside the pedalboard.
///
/// It drives a GStreamer pipeline that plays into JACK directly: own client,
/// own ports, no mod-host involved. Switching pedalboards, editing parameters
/// or reloading a board cannot touch it.
///
/// The count-in is a 4/4 bar of clicks generated at the track's BPM and joined
/// to the track with GStreamer's `concat`, so the first beat of the track lands
/// exactly on the next downbeat (no gap, no temporary file of the whole track).
class TrackPlayer extends ChangeNotifier {
  TrackPlayer({String? settingsDirectory}) : _settingsDirectory = settingsDirectory;

  /// Overrides the settings location (tests); defaults to
  /// `$HOME/.config/stom-pi-hmi`.
  final String? _settingsDirectory;

  /// The app-wide instance (the AppBar strip and the player page share it).
  static final TrackPlayer instance = TrackPlayer();

  static const _clientName = 'stom-pi-player';
  static const _sinkElement = 'jacksink';

  PlayerState _state = PlayerState.stopped;
  TrackInfo? _track;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _countIn = Duration.zero;
  Duration _countInLeft = Duration.zero;
  double _volume = 0.8;
  bool _followBpm = true;
  List<int> _outputs = const [1];
  List<int> _availableOutputs = const [1];
  String? _error;

  GstPipeline? _pipeline;
  Timer? _ticker;
  final Map<String, Duration> _durationCache = {};

  // Position comes from our own clock, not from the pipeline: with `concat` a
  // position/duration query reports the *current* segment (the count-in bar,
  // then the track, each restarting at zero).
  final Stopwatch _clock = Stopwatch();
  int _seekBaseUs = 0;

  bool _disposed = false;

  PlayerState get state => _state;
  TrackInfo? get track => _track;
  Duration get position => _position;
  Duration get duration => _duration;
  double get volume => _volume;

  /// When the track carries a BPM, tell the host about it before playback
  /// starts (tempo-synced effects then follow the track). The actual HMI call
  /// is injected through [onBpm]; the player stays transport-agnostic.
  bool get followBpm => _followBpm;

  /// Called with the track BPM when playback starts and [followBpm] is on.
  void Function(int bpm)? onBpm;

  /// Hands the track's BPM to [onBpm] when enabled; no-op without a BPM.
  void applyTrackBpm(TrackInfo item) {
    final bpm = item.bpm;
    if (!_followBpm || bpm == null) return;
    onBpm?.call(bpm);
  }

  /// Output pairs selected for the player, by first port (1 = 1+2, 3 = 3+4).
  List<int> get outputs => List.unmodifiable(_outputs);

  /// Pairs the JACK interface exposes right now (empty when JACK is absent).
  List<int> get availableOutputs => List.unmodifiable(_availableOutputs);

  /// Remaining count-in time, zero once the track started.
  Duration get countInRemaining => _countInLeft;

  bool get isPlaying => _state == PlayerState.playing;
  String? get error => _error;
  bool get available => Gst.available;

  /// Reads the saved selection and the interface's playback ports.
  Future<void> initialise() async {
    await _loadSettings();
    await refreshOutputs();
  }

  /// Re-reads the JACK graph: pairs are (1,2), (3,4), … of `system:playback_*`.
  Future<void> refreshOutputs() async {
    final pairs = await _detectOutputPairs();
    _availableOutputs = pairs.isEmpty ? const [1] : pairs;
    final filtered = _outputs.where(_availableOutputs.contains).toList();
    _outputs = filtered.isEmpty ? [_availableOutputs.first] : filtered;
    _notify();
  }

  static Future<List<int>> _detectOutputPairs() async {
    try {
      final result = await Process.run('jack_lsp', const []);
      if (result.exitCode != 0) return const [];
      return parseOutputPairs(result.stdout as String);
    } catch (e) {
      _log.warning('Could not list JACK ports: $e');
      return const [];
    }
  }

  /// Selects the outputs the player feeds; several pairs fan out.
  Future<void> setOutputs(List<int> pairs) async {
    final wanted = pairs.where(_availableOutputs.contains).toSet().toList()..sort();
    _outputs = wanted.isEmpty ? [_availableOutputs.first] : wanted;
    await _saveSettings();
    if (_state == PlayerState.playing || _state == PlayerState.paused) {
      await _connectOutputs();
    }
    _notify();
  }

  Future<void> setFollowBpm(bool value) async {
    if (_followBpm == value) return;
    _followBpm = value;
    await _saveSettings();
    _notify();
  }

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0.0, 1.5);
    _pipeline?.setElementArg('vol', 'volume', _volume.toStringAsFixed(3));
    await _saveSettings();
    _notify();
  }

  /// Starts [item], with a count-in when its BPM is known.
  Future<bool> play(TrackInfo item) async {
    _error = null;
    if (!Gst.available) {
      _error = 'GStreamer is not available';
      _state = PlayerState.unavailable;
      _notify();
      return false;
    }

    final countIn = item.bpm == null ? Duration.zero : Duration(microseconds: (4 * 60 * 1000000 / item.bpm!).round());

    applyTrackBpm(item);

    final ok = await _start(item, startAt: Duration.zero, countIn: countIn);
    if (!ok) return false;
    _state = PlayerState.playing;
    _notify();
    return true;
  }

  Future<void> pause() async {
    if (_state != PlayerState.playing) return;
    _pipeline?.setState(Gst.statePaused);
    _clock.stop();
    _state = PlayerState.paused;
    _notify();
  }

  Future<void> resume() async {
    if (_state != PlayerState.paused) return;
    _pipeline?.setState(Gst.statePlaying);
    _clock.start();
    _state = PlayerState.playing;
    _notify();
  }

  Future<void> stop() async {
    _ticker?.cancel();
    _ticker = null;
    _clock.stop();
    _stopPipeline();
    _state = PlayerState.stopped;
    _position = Duration.zero;
    _countInLeft = Duration.zero;
    _notify();
  }

  /// Jumps within the track. A seek drops the count-in (it would land
  /// elsewhere anyway).
  Future<void> seek(Duration target) async {
    final item = _track;
    if (item == null) return;
    final wasPlaying = _state == PlayerState.playing;
    final clamped = Duration(
      microseconds: target.inMicroseconds.clamp(0, _duration.inMicroseconds == 0 ? target.inMicroseconds : _duration.inMicroseconds),
    );
    final ok = await _start(item, startAt: clamped, countIn: Duration.zero, play: wasPlaying);
    if (!ok) return;
    _state = wasPlaying ? PlayerState.playing : PlayerState.paused;
    _notify();
  }

  Future<bool> _start(
    TrackInfo item, {
    required Duration startAt,
    required Duration countIn,
    bool play = true,
  }) async {
    _ticker?.cancel();
    _ticker = null;
    _stopPipeline();
    // Give JACK a moment to release the previous client name.
    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (_disposed) return false;

    _countIn = countIn;
    _countInLeft = countIn;
    _seekBaseUs = startAt.inMicroseconds;
    _track = item;
    _clock.reset();

    String? clickPath;
    if (countIn > Duration.zero && item.bpm != null) {
      clickPath = (await countInFile(item.bpm!)).path;
    }

    final description = _pipelineDescription(item.path, clickPath);
    final pipeline = Gst.i.parseLaunch(description);
    if (pipeline == null) {
      _error = 'Could not build the audio pipeline';
      _log.severe(_error!);
      _state = PlayerState.stopped;
      _notify();
      return false;
    }
    _pipeline = pipeline;

    pipeline.setElementArg('vol', 'volume', _volume.toStringAsFixed(3));
    pipeline.setState(Gst.statePaused);
    await _awaitState(pipeline, const Duration(seconds: 3));

    if (startAt > Duration.zero) {
      pipeline.seek(startAt.inMicroseconds);
    }

    await _connectOutputs();

    _duration = await _probeDuration(item.path) ?? item.duration ?? Duration.zero;
    pipeline.setState(play ? Gst.statePlaying : Gst.statePaused);
    _position = startAt;
    if (play) {
      _clock.start();
      _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) => _tick());
    }
    return true;
  }

  String _pipelineDescription(String trackPath, String? clickPath) => playerPipelineDescription(
        trackPath: trackPath,
        clickPath: clickPath,
        clientName: _clientName,
        sinkElement: _sinkElement,
      );

  Future<void> _awaitState(GstPipeline pipeline, Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final result = pipeline.stateChangeResult();
      if (result == Gst.stateChangeSuccess ||
          result == Gst.stateChangeFailure ||
          result == Gst.stateChangeNoPreroll) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (_disposed) return;
    }
    _log.warning('Pipeline did not reach the expected state within $timeout');
  }

  /// Track duration from a short `fakesink` preroll of the file itself.
  ///
  /// The playing pipeline cannot be used for this: with a count-in it contains
  /// `concat`, whose duration query reports the *current* segment (the click
  /// bar, then the track), not the whole thing.
  Future<Duration?> _probeDuration(String path) async {
    final cached = _durationCache[path];
    if (cached != null) return cached;

    final pipeline = Gst.i.parseLaunch(
        'filesrc location="${escapeLocation(path)}" ! decodebin ! fakesink sync=false');
    if (pipeline == null) return null;
    try {
      pipeline.setState(Gst.statePaused);
      await _awaitState(pipeline, const Duration(seconds: 3));
      final us = pipeline.duration();
      if (us != null && us > 0) {
        final duration = Duration(microseconds: us);
        _durationCache[path] = duration;
        return duration;
      }
    } finally {
      pipeline.dispose();
    }
    return null;
  }

  /// Rewires the sink's stereo ports to exactly the selected playback pairs.
  ///
  /// Old connections are dropped first so toggling a pair is idempotent (and
  /// `jack_connect` does not fail with "already connected"); the result is
  /// logged so the routing can be checked in the journal.
  Future<void> _connectOutputs() async {
    final pairs = _outputs.isEmpty ? [_availableOutputs.first] : _outputs;

    for (final (source, destination) in playerConnections(await _jackLsp(), _clientName)) {
      await _jackRun('jack_disconnect', [source, destination]);
    }

    for (final (source, destination)
        in outputConnections(pairs, clientName: _clientName, sinkElement: _sinkElement)) {
      await _jackConnect(source, destination);
    }

    _log.info('Player outputs: ${pairs.map((p) => '$p+${p + 1}').join(', ')}');
    final actual = playerConnections(await _jackLsp(), _clientName)
        .map((pair) => '${pair.$1} -> ${pair.$2}')
        .toList();
    _log.info('Player JACK connections: ${actual.isEmpty ? '(none)' : actual.join(', ')}');
  }

  static Future<String> _jackLsp() async {
    try {
      final result = await Process.run('jack_lsp', ['-c']);
      return result.exitCode == 0 ? result.stdout as String : '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> _jackConnect(String source, String destination) async {
    final result = await _jackRun('jack_connect', [source, destination]);
    if (result != null && result.exitCode != 0) {
      _log.warning('jack_connect $source $destination failed: ${(result.stderr as String).trim()}');
    }
  }

  static Future<ProcessResult?> _jackRun(String tool, List<String> args) async {
    try {
      return await Process.run(tool, args);
    } catch (e) {
      _log.warning('$tool ${args.join(' ')}: $e');
      return null;
    }
  }

  void _tick() {
    final pipeline = _pipeline;
    if (pipeline == null || _disposed) return;

    final message = pipeline.popMessageType(Gst.messageEos | Gst.messageError);
    if (message == Gst.messageError) {
      _error = 'Playback failed';
      _log.severe(_error!);
      stop();
      return;
    }
    if (message == Gst.messageEos) {
      _log.info('Track finished');
      final finished = _duration;
      stop();
      if (finished > Duration.zero) {
        _position = finished;
        _notify();
      }
      return;
    }

    final elapsed = _clock.elapsedMicroseconds;
    final countInUs = _countIn.inMicroseconds;
    _countInLeft = elapsed < countInUs
        ? Duration(microseconds: countInUs - elapsed)
        : Duration.zero;
    var trackUs = math.max(0, _seekBaseUs + elapsed - countInUs);
    if (_duration > Duration.zero && trackUs > _duration.inMicroseconds) {
      trackUs = _duration.inMicroseconds;
    }
    _position = Duration(microseconds: trackUs);
    _notify();
  }

  void _stopPipeline() {
    final pipeline = _pipeline;
    _pipeline = null;
    try {
      pipeline?.dispose();
    } catch (e) {
      _log.warning('Disposing the pipeline failed: $e');
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  // --- persistence (best effort) -------------------------------------------

  File? get _settingsFile {
    final override = _settingsDirectory;
    if (override != null) return File('$override/player.json');
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return File('$home/.config/stom-pi-hmi/player.json');
  }

  Future<void> _loadSettings() async {
    try {
      final file = _settingsFile;
      if (file == null || !await file.exists()) return;
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final volume = json['volume'];
      if (volume is num) _volume = volume.toDouble().clamp(0.0, 1.5);
      final followBpm = json['followBpm'];
      if (followBpm is bool) _followBpm = followBpm;
      final outputs = json['outputs'];
      if (outputs is List) {
        _outputs = outputs.whereType<int>().toList();
      }
      _notify();
    } catch (e) {
      _log.fine('Could not read player settings: $e');
    }
  }

  Future<void> _saveSettings() async {
    try {
      final file = _settingsFile;
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode({
        'volume': _volume,
        'outputs': _outputs,
        'followBpm': _followBpm,
      }));
    } catch (e) {
      _log.fine('Could not save player settings: $e');
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _ticker = null;
    _stopPipeline();
    super.dispose();
  }
}


/// Output pairs (`1` = 1+2, `3` = 3+4) from the text `jack_lsp` prints.
List<int> parseOutputPairs(String jackLspOutput) {
  final ports = <int>{};
  for (final line in jackLspOutput.split('\n')) {
    final m = RegExp(r'^system:playback_(\d+)$').firstMatch(line.trim());
    if (m != null) ports.add(int.parse(m.group(1)!));
  }
  // Stereo pairs are (1,2), (3,4), …: only an odd first port starts one.
  final pairs = <int>[];
  for (final p in ports.toList()..sort()) {
    if (p.isOdd && ports.contains(p + 1)) pairs.add(p);
  }
  return pairs;
}

/// The gst-launch description used to play [trackPath].
///
/// The sink keeps its ports (`connect=none`) so the player can wire them to the
/// selected `system:playback_*` pairs itself, and the count-in is joined to the
/// track with `concat` inside one stream — no gap and no need to re-render the
/// track.
String playerPipelineDescription({
  required String trackPath,
  String? clickPath,
  String clientName = 'stom-pi-player',
  String sinkElement = 'jacksink',
}) {
  final sink = 'jackaudiosink name=$sinkElement client-name="$clientName" connect=none';
  const post = 'audioconvert ! audioresample ! audio/x-raw,channels=2 ! volume name=vol !';
  final track = 'filesrc location="${escapeLocation(trackPath)}" ! decodebin ! audioconvert ! audioresample';

  if (clickPath == null) {
    return '$track ! $post $sink';
  }
  final click = 'filesrc location="${escapeLocation(clickPath)}" ! wavparse ! audioconvert ! audioresample';
  return 'concat name=c ! $post $sink $click ! c. $track ! c.';
}

/// Escapes a path for a gst-launch property value.
String escapeLocation(String path) => path.replaceAll('\\', '\\\\').replaceAll('"', '\\"');


/// Connections of [clientName] from the text `jack_lsp -c` prints: the port
/// name at column 0, its connections indented below it.
List<(String, String)> playerConnections(String jackLspC, String clientName) {
  final result = <(String, String)>[];
  String? current;
  for (final line in jackLspC.split('\n')) {
    if (line.trim().isEmpty) continue;
    if (!line.startsWith(' ')) {
      current = line.trim();
    } else if (current != null && current.startsWith('$clientName:')) {
      result.add((current, line.trim()));
    }
  }
  return result;
}

/// The `jack_connect` pairs for the selected output pairs (1 -> 1+2, …).
List<(String, String)> outputConnections(
  List<int> pairs, {
  required String clientName,
  required String sinkElement,
}) {
  final result = <(String, String)>[];
  for (final first in pairs) {
    result.add(('$clientName:out_${sinkElement}_1', 'system:playback_$first'));
    result.add(('$clientName:out_${sinkElement}_2', 'system:playback_${first + 1}'));
  }
  return result;
}

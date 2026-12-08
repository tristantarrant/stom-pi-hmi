import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

import 'track.dart';
import 'track_player.dart';

final _log = Logger('PlayerPage');

/// Backing-track player page: browse the shared Audio Tracks folder, start a
/// track (with a 4-beat count-in when its BPM is known) and route it to the
/// outputs you choose.
class PlayerWidget extends StatefulWidget {
  const PlayerWidget({super.key});

  @override
  State<PlayerWidget> createState() => _PlayerWidgetState();
}

class _PlayerWidgetState extends State<PlayerWidget> {
  final TrackPlayer _player = TrackPlayer.instance;

  List<TrackInfo> _tracks = const [];
  bool _scanning = true;
  String? _scanError;

  double? _dragPosition; // ms while dragging the seek bar

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() {
      _scanning = true;
      _scanError = null;
    });
    try {
      await _player.initialise();
      final tracks = await scanTracks(tracksDirectory());
      if (!mounted) return;
      setState(() {
        _tracks = tracks;
        _scanning = false;
      });
    } catch (e) {
      _log.warning('Could not scan tracks: $e');
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _scanError = 'Could not read ${tracksDirectory().path}';
      });
    }
  }

  Future<void> _toggle(TrackInfo item) async {
    final current = _player.track;
    if (current?.path == item.path) {
      if (_player.isPlaying) {
        await _player.pause();
      } else if (_player.state == PlayerState.paused) {
        await _player.resume();
      } else {
        await _player.play(item);
      }
      return;
    }
    final ok = await _player.play(item);
    if (!ok && mounted) {
      final message = _player.error ?? 'Playback failed';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _player,
      builder: (context, _) {
        return Column(
          children: [
            if (!_player.available)
              Container(
                width: double.infinity,
                color: Colors.orange.shade100,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: const Text('GStreamer is not available on this system'),
              ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 3, child: _buildTrackList()),
                  const VerticalDivider(width: 1),
                  Expanded(flex: 2, child: _buildControls()),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTrackList() {
    if (_scanning) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_scanError != null) {
      return Center(child: Text(_scanError!));
    }
    if (_tracks.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('No tracks'),
              const SizedBox(height: 8),
              Text(
                tracksDirectory().path,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _reload,
                icon: const Icon(Icons.refresh),
                label: const Text('Rescan'),
              ),
            ],
          ),
        ),
      );
    }

    final currentPath = _player.track?.path;
    return Scrollbar(
      child: ListView.builder(
        itemCount: _tracks.length,
        itemBuilder: (context, index) {
          final item = _tracks[index];
          final isCurrent = item.path == currentPath;
          final playing = isCurrent && _player.isPlaying;
          return ListTile(
            dense: true,
            selected: isCurrent,
            leading: Icon(
              playing ? Icons.graphic_eq : (isCurrent ? Icons.pause : Icons.play_arrow),
              color: playing ? Colors.green : null,
            ),
            title: Text(item.title, overflow: TextOverflow.ellipsis),
            subtitle: Text(item.bpm == null ? 'no BPM' : '${item.bpm} BPM'),
            onTap: () => _toggle(item),
          );
        },
      ),
    );
  }

  Widget _buildControls() {
    final track = _player.track;
    final durationMs = _player.duration.inMilliseconds;
    final positionMs = _dragPosition ?? _player.position.inMilliseconds.toDouble();
    final maxMs = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final countIn = _player.countInRemaining;

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
      children: [
        Text(
          track?.title ?? 'Nothing playing',
          style: Theme.of(context).textTheme.titleSmall,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          countIn > Duration.zero
              ? 'Count-in: ${(countIn.inMilliseconds / 1000).toStringAsFixed(1)} s'
              : (track?.bpm != null ? '${track!.bpm} BPM count-in' : 'no count-in (no BPM)'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        SizedBox(
          height: 30,
          child: Slider(
            value: positionMs.clamp(0.0, maxMs),
            max: maxMs,
            onChanged: track == null || _player.duration == Duration.zero
                ? null
                : (v) => setState(() => _dragPosition = v),
            onChangeEnd: (v) {
              setState(() => _dragPosition = null);
              _player.seek(Duration(milliseconds: v.round()));
            },
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(_format(_player.position), style: const TextStyle(fontSize: 11)),
            Text(_format(_player.duration), style: const TextStyle(fontSize: 11)),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              iconSize: 26,
              visualDensity: VisualDensity.compact,
              onPressed: _player.state == PlayerState.stopped ? null : _player.stop,
              icon: const Icon(Icons.stop),
              tooltip: 'Stop',
            ),
            const SizedBox(width: 12),
            IconButton.filled(
              iconSize: 30,
              visualDensity: VisualDensity.compact,
              onPressed: track == null
                  ? null
                  : () => _player.isPlaying ? _player.pause() : _player.resume(),
              icon: Icon(_player.isPlaying ? Icons.pause : Icons.play_arrow),
              tooltip: _player.isPlaying ? 'Pause' : 'Play',
            ),
          ],
        ),
        Row(
          children: [
            const Icon(Icons.volume_up, size: 18),
            Expanded(
              child: SizedBox(
                height: 30,
                child: Slider(
                  value: _player.volume,
                  max: 1.5,
                  divisions: 30,
                  label: '${(_player.volume * 100).round()}%',
                  onChanged: _player.setVolume,
                ),
              ),
            ),
          ],
        ),
        SwitchListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          contentPadding: EdgeInsets.zero,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          title: const Text('Sync host BPM'),
          value: _player.followBpm,
          onChanged: _player.setFollowBpm,
        ),
        const Divider(height: 10),
        Row(
          children: [
            Text('Outputs', style: Theme.of(context).textTheme.labelMedium),
            const Spacer(),
            IconButton(
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              icon: const Icon(Icons.refresh, size: 18),
              onPressed: _player.refreshOutputs,
              tooltip: 'Rescan JACK outputs',
            ),
          ],
        ),
        Wrap(
          spacing: 6,
          runSpacing: 2,
          children: [
            for (final pair in _player.availableOutputs)
              FilterChip(
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                label: Text('$pair+${pair + 1}'),
                selected: _player.outputs.contains(pair),
                onSelected: (selected) {
                  final next = List<int>.from(_player.outputs);
                  if (selected) {
                    next.add(pair);
                  } else {
                    next.remove(pair);
                  }
                  if (next.isNotEmpty) _player.setOutputs(next);
                },
              ),
          ],
        ),
        if (_player.error != null) ...[
          const SizedBox(height: 6),
          Text(_player.error!, style: const TextStyle(color: Colors.orange, fontSize: 12)),
        ],
      ],
    );
  }

  static String _format(Duration d) {
    final total = d.inSeconds;
    final m = total ~/ 60;
    final s = total % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

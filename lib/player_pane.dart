import 'package:flutter/material.dart';

import 'track_player.dart';

/// Compact backing-track controls for the split Home screen.
///
/// Binds to the same [TrackPlayer] singleton as the AppBar strip and the full
/// player page, so playing/pausing here is the same playback. Tapping the pane
/// opens the full page (track list, outputs, count-in settings).
class PlayerPane extends StatelessWidget {
  const PlayerPane({super.key, required this.onOpen, this.player});

  final VoidCallback onOpen;

  /// Player instance; tests may pass a throwaway one.
  final TrackPlayer? player;

  @override
  Widget build(BuildContext context) {
    final p = player ?? TrackPlayer.instance;
    return AnimatedBuilder(
      animation: p,
      builder: (context, _) {
        final track = p.track;
        final durationMs = p.duration.inMilliseconds;
        final positionMs = p.position.inMilliseconds;
        final progress =
            durationMs > 0 ? (positionMs / durationMs).clamp(0.0, 1.0) : 0.0;
        final countIn = p.countInRemaining;

        return InkWell(
          onTap: onOpen,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Below ~300 px the volume slider costs more room than it earns;
              // the full player page always has it. At the split layouts' 320 px
              // right column it is shown.
              final wide = constraints.maxWidth >= 300;
              return Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.library_music,
                            size: 16, color: Colors.white54),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            track?.title ?? 'Nothing playing',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _subtitle(track?.bpm, countIn),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: progress,
                        minHeight: 4,
                        backgroundColor: Colors.white12,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(_format(p.position),
                            style: const TextStyle(
                                fontSize: 10, color: Colors.white54)),
                        Text(_format(p.duration),
                            style: const TextStyle(
                                fontSize: 10, color: Colors.white54)),
                      ],
                    ),
                    // Centre the transport in the tall pane: title and progress
                    // stay at the top, the hint at the bottom.
                    const Spacer(),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          iconSize: 22,
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Stop',
                          onPressed:
                              p.state == PlayerState.stopped ? null : p.stop,
                          icon: const Icon(Icons.stop),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filled(
                          iconSize: 24,
                          visualDensity: VisualDensity.compact,
                          tooltip: p.isPlaying ? 'Pause' : 'Play',
                          onPressed: track == null ? null : () => _toggle(p),
                          icon: Icon(
                              p.isPlaying ? Icons.pause : Icons.play_arrow),
                        ),
                      ],
                    ),
                    if (wide)
                      Row(
                        children: [
                          const Icon(Icons.volume_up,
                              size: 16, color: Colors.white70),
                          Expanded(
                            child: SizedBox(
                              height: 30,
                              child: Slider(
                                value: p.volume,
                                max: 1.5,
                                divisions: 30,
                                label: '${(p.volume * 100).round()}%',
                                onChanged: p.setVolume,
                              ),
                            ),
                          ),
                        ],
                      ),
                    if (p.error != null)
                      Text(
                        p.error!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            const TextStyle(color: Colors.orange, fontSize: 10),
                      ),
                    const Spacer(),
                    const Center(
                      child: Text(
                        'Tap for the player',
                        style: TextStyle(fontSize: 10, color: Colors.white38),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        );
      },
    );
  }

  static void _toggle(TrackPlayer p) {
    if (p.isPlaying) {
      p.pause();
    } else if (p.state == PlayerState.paused) {
      p.resume();
    } else {
      final track = p.track;
      if (track != null) p.play(track);
    }
  }

  static String _subtitle(int? bpm, Duration countIn) {
    if (countIn > Duration.zero) {
      return 'Count-in: ${(countIn.inMilliseconds / 1000).toStringAsFixed(1)} s';
    }
    return bpm == null ? 'no BPM' : '$bpm BPM';
  }

  static String _format(Duration d) {
    final total = d.inSeconds;
    final m = total ~/ 60;
    final s = total % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}

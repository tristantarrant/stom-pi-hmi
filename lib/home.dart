import 'package:flutter/material.dart';

import 'clock_pane.dart';
import 'hmi_server.dart';
import 'pane_layout.dart';
import 'pedalboards.dart';
import 'player_pane.dart';
import 'track_player.dart';

/// Home screen with 1–3 panes, Android-Auto style.
///
/// The pane count is owned by the parent (the AppBar icon cycles it) and
/// persisted by [PaneLayoutStore]. The pedalboard pane is always the first one
/// and keeps the full pedalboard behaviour when it is alone; in the split
/// layouts it is compact and tapping it opens the full pedalboard page.
///
/// Geometry: one pane fills the screen; two panes are side by side; three panes
/// give the pedalboard the left half and stack the player (top) and the clock
/// (bottom) in the right half, so the main pane keeps a usable width instead of
/// everything shrinking to a third.
class HomeWidget extends StatelessWidget {
  const HomeWidget({
    super.key,
    required this.mode,
    this.hmiServer,
    this.bankId = 1,
    this.activePedalboardIndex = 0,
    this.pedalboardChangeSerial = 0,
    this.liveBpm,
    this.liveBpb,
    this.onPedalboardChanged,
    this.onPedalboardInfo,
    this.onTransportChanged,
    this.onOpenPedalboards,
    this.onOpenPlayer,
    this.player,
    this.clockNow,
    this.backgroundAsset = 'assets/rust.jpg',
  });

  final PaneMode mode;
  final HMIServer? hmiServer;
  final int bankId;
  final int activePedalboardIndex;
  final int pedalboardChangeSerial;
  final double? liveBpm;
  final int? liveBpb;
  final ValueChanged<int>? onPedalboardChanged;
  final PedalboardInfoCallback? onPedalboardInfo;
  final TransportChangeCallback? onTransportChanged;

  /// Opens the full-screen pedalboard page (tapping the compact pane).
  final VoidCallback? onOpenPedalboards;

  /// Opens the full-screen player page.
  final VoidCallback? onOpenPlayer;

  /// Player instance for tests; defaults to [TrackPlayer.instance].
  final TrackPlayer? player;

  /// Clock source for tests; defaults to [DateTime.now].
  final DateTime Function()? clockNow;

  /// JPEG asset drawn behind the pedalboards (see `backgrounds.dart`).
  final String backgroundAsset;

  @override
  Widget build(BuildContext context) {
    switch (mode) {
      case PaneMode.one:
        return _buildPane(HomePane.pedalboard);
      case PaneMode.two:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 3, child: _buildPane(HomePane.pedalboard)),
            const VerticalDivider(width: 1, thickness: 1),
            Expanded(flex: 2, child: _buildPane(HomePane.player)),
          ],
        );
      case PaneMode.three:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 3, child: _buildPane(HomePane.pedalboard)),
            const VerticalDivider(width: 1, thickness: 1),
            Expanded(
              flex: 2,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: _buildPane(HomePane.player)),
                  const Divider(height: 1, thickness: 1),
                  Expanded(child: _buildPane(HomePane.clock)),
                ],
              ),
            ),
          ],
        );
    }
  }

  Widget _buildPane(HomePane pane) {
    switch (pane) {
      case HomePane.pedalboard:
        return PedalboardsWidget(
          hmiServer: hmiServer,
          bankId: bankId,
          activePedalboardIndex: activePedalboardIndex,
          pedalboardChangeSerial: pedalboardChangeSerial,
          liveBpm: liveBpm,
          liveBpb: liveBpb,
          onPedalboardChanged: onPedalboardChanged,
          onPedalboardInfo: onPedalboardInfo,
          onTransportChanged: onTransportChanged,
          // Alone, the pedalboard pane is the old full-screen page; in a
          // split it drops the stats overlay, edit FAB and transport editor.
          compact: mode != PaneMode.one,
          onOpenFull: onOpenPedalboards,
          backgroundAsset: backgroundAsset,
        );
      case HomePane.player:
        return PlayerPane(
          onOpen: onOpenPlayer ?? () {},
          player: player,
        );
      case HomePane.clock:
        return ClockPane(now: clockNow);
    }
  }
}

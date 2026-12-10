import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';

final _log = Logger('PaneLayout');

/// The content of a Home pane.
enum HomePane { pedalboard, player, clock }

/// Number of panes on the Home screen, Android-Auto style.
///
/// The mapping is fixed priority: the pedalboard pane is always there, the
/// player joins it in two-pane mode and the clock only appears in three-pane
/// mode (so it is the first thing dropped as the screen gets narrower).
enum PaneMode {
  one,
  two,
  three;

  int get number => index + 1;

  /// The next mode in the cycle the toolbar icon walks through.
  PaneMode get next => PaneMode.values[(index + 1) % PaneMode.values.length];

  List<HomePane> get panes => [
        HomePane.pedalboard,
        if (this != PaneMode.one) HomePane.player,
        if (this == PaneMode.three) HomePane.clock,
      ];

  IconData get icon => switch (this) {
        PaneMode.one => Icons.crop_square,
        PaneMode.two => Icons.splitscreen,
        PaneMode.three => Icons.view_column,
      };

  String get tooltip => 'Layout: $number ${number == 1 ? 'pane' : 'panes'}';

  static PaneMode fromCount(int? count) {
    for (final mode in PaneMode.values) {
      if (mode.number == count) return mode;
    }
    return PaneMode.one;
  }
}

/// Persists the pane count in `~/.config/stom-pi-hmi/ui.json`.
///
/// The Pi's HMI keeps its small UI preferences in that directory next to the
/// player's `player.json`. Loading is synchronous because it happens in the
/// first frame (an async load would flash the one-pane layout before the saved
/// one appears), and saving is best-effort.
class PaneLayoutStore {
  PaneLayoutStore({String? settingsDirectory})
      : _settingsDirectory = settingsDirectory;

  /// Overrides the settings location (tests); defaults to
  /// `$HOME/.config/stom-pi-hmi`.
  final String? _settingsDirectory;

  File? get _file {
    final override = _settingsDirectory;
    if (override != null) return File('$override/ui.json');
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return File('$home/.config/stom-pi-hmi/ui.json');
  }

  PaneMode loadSync() {
    try {
      final file = _file;
      if (file == null || !file.existsSync()) return PaneMode.one;
      final json = jsonDecode(file.readAsStringSync());
      if (json is Map<String, dynamic>) {
        final panes = json['panes'];
        if (panes is num) return PaneMode.fromCount(panes.toInt());
      }
    } catch (e) {
      _log.fine('Could not read the UI layout: $e');
    }
    return PaneMode.one;
  }

  Future<void> save(PaneMode mode) async {
    try {
      final file = _file;
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode({'panes': mode.number}));
    } catch (e) {
      _log.warning('Could not save the UI layout: $e');
    }
  }
}

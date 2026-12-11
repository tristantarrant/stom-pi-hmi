import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';

final _log = Logger('Backgrounds');

/// A selectable pedalboard background (all assets are resized JPEGs).
class AppBackground {
  const AppBackground({
    required this.id,
    required this.asset,
    required this.label,
  });

  final String id;
  final String asset;
  final String label;
}

/// The built-in backgrounds, in picker order. The assets are the 1200 px-wide
/// JPEGs in `assets/` (resized from the source photos); `rust` is the old
/// `pedalboard.jpg` and `wood` the old `pedalboard.png`.
const List<AppBackground> appBackgrounds = [
  AppBackground(id: 'rust', asset: 'assets/rust.jpg', label: 'Rusted metal'),
  AppBackground(id: 'wood', asset: 'assets/wood.jpg', label: 'Wood planks'),
  AppBackground(
      id: 'black-diamond',
      asset: 'assets/black-diamond.jpg',
      label: 'Black diamond'),
  AppBackground(id: 'tweed', asset: 'assets/tweed.jpg', label: 'Tweed'),
];

/// The background used when nothing is stored (the old default).
const String defaultBackgroundId = 'rust';

/// Looks an id up; unknown/null ids fall back to [defaultBackgroundId].
AppBackground backgroundForId(String? id) {
  for (final background in appBackgrounds) {
    if (background.id == id) return background;
  }
  return appBackgrounds.first;
}

/// Persists the chosen background in `~/.config/stom-pi-hmi/background.json`.
///
/// A separate file from the pane layout keeps the two settings independent.
class BackgroundStore {
  BackgroundStore({String? settingsDirectory})
      : _settingsDirectory = settingsDirectory;

  /// Overrides the settings location (tests); defaults to
  /// `$HOME/.config/stom-pi-hmi`.
  final String? _settingsDirectory;

  File? get _file {
    final override = _settingsDirectory;
    if (override != null) return File('$override/background.json');
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return File('$home/.config/stom-pi-hmi/background.json');
  }

  String loadSync() {
    try {
      final file = _file;
      if (file == null || !file.existsSync()) return defaultBackgroundId;
      final json = jsonDecode(file.readAsStringSync());
      if (json is Map<String, dynamic> && json['id'] is String) {
        final id = json['id'] as String;
        if (appBackgrounds.any((background) => background.id == id)) {
          return id;
        }
      }
    } catch (e) {
      _log.fine('Could not read the background setting: $e');
    }
    return defaultBackgroundId;
  }

  Future<void> save(String id) async {
    try {
      final file = _file;
      if (file == null) return;
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode({'id': id}));
    } catch (e) {
      _log.warning('Could not save the background setting: $e');
    }
  }
}

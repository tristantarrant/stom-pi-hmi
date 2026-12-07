import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';

final _log = Logger('Appliance');

String get _dataDir =>
    Platform.environment['MOD_DATA_DIR'] ??
    '${Platform.environment['HOME'] ?? ''}/data';

String get _descriptorPath =>
    Platform.environment['MOD_HARDWARE_DESC_FILE'] ??
    '/etc/mod-hardware-descriptor.json';

/// Log the appliance settings that decide whether HMI updates arrive:
/// the hardware descriptor's HMI flags and the configured MIDI program-change
/// channels.
///
/// Without `hmi_set_ss_name` mod-ui sends nothing at all on a snapshot program
/// change, so there is no protocol event to react to. This turns that silent
/// setup failure into a journal warning.
void logApplianceDiagnostics({int? profileIndex}) {
  var ssName = false;
  var pbName = false;

  try {
    final file = File(_descriptorPath);
    if (!file.existsSync()) {
      _log.warning('No hardware descriptor at $_descriptorPath: mod-ui will not '
          'push pedalboard/snapshot names (snapshot program changes stay '
          'invisible to the HMI)');
    } else {
      final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      ssName = data['hmi_set_ss_name'] == true;
      pbName = data['hmi_set_pb_name'] == true;
      _log.info('Hardware descriptor $_descriptorPath: '
          'hmi_set_pb_name=$pbName hmi_set_ss_name=$ssName');
    }
  } catch (e) {
    _log.warning('Could not read the hardware descriptor $_descriptorPath: $e');
  }

  final indexes = (profileIndex != null && profileIndex >= 1 && profileIndex <= 4)
      ? [profileIndex]
      : [1, 2, 3, 4];

  for (final index in indexes) {
    final file = File('$_dataDir/profile$index.json');
    if (!file.existsSync()) continue;

    try {
      final data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final snapshots = data['midiChannelForSnapshotsNavigation'] ?? 0;
      final pedalboards = data['midiChannelForPedalboardsNavigation'] ?? 0;
      if (snapshots == 0 && pedalboards == 0) continue;

      _log.info('profile$index.json: MIDI program change -- '
          'snapshots=$snapshots pedalboards=$pedalboards');

      if (snapshots != 0 && !ssName) {
        _log.warning(
            'Snapshot program changes are enabled on channel $snapshots but '
            'the hardware descriptor has hmi_set_ss_name off: mod-ui sends '
            'nothing to the HMI for a snapshot change. Install the descriptor '
            'shipped by stom-pi-ui (or copy it to $_descriptorPath with '
            'hmi_set_ss_name=true) and restart stom-pi.');
      }
    } catch (e) {
      _log.fine('Could not read profile$index.json: $e');
    }
  }
}

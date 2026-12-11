import 'dart:async';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/hmi_protocol.dart';
import 'package:stom_pi_hmi/hmi_server.dart';

final _log = Logger('MIDISettings');

class MIDISettingsWidget extends StatefulWidget {
  final HMIServer? hmiServer;

  const MIDISettingsWidget({super.key, this.hmiServer});

  @override
  State<MIDISettingsWidget> createState() => _MIDISettingsWidgetState();
}

class _MIDISettingsWidgetState extends State<MIDISettingsWidget> {
  int _clockSource = 0; // 0=Internal, 1=MIDI, 2=Ableton Link
  bool _clockSend = false;
  int _snapshotPrgCh = 0; // 0=off, 1-16 = MIDI channel
  int _pedalboardPrgCh = 0; // 0=off, 1-16 = MIDI channel
  StreamSubscription<MenuItemEvent>? _subscription;

  static const _clockSourceLabels = ['Internal', 'MIDI', 'Ableton Link'];

  @override
  void initState() {
    super.initState();
    _seedFromHost();
    _subscribe();
  }

  /// Seeds the controls from the host's last known menu-item values: the page
  /// is rebuilt every time it is opened, and the host only pushes these on a
  /// profile change or (with the mod-ui fix) after a (re)connect.
  void _seedFromHost() {
    final hmi = widget.hmiServer;
    if (hmi == null) return;
    final clockSource = hmi.menuItemValue(HMIProtocol.MENU_ID_MIDI_CLK_SOURCE);
    if (clockSource is num) _clockSource = clockSource.toInt();
    final clockSend = hmi.menuItemValue(HMIProtocol.MENU_ID_MIDI_CLK_SEND);
    if (clockSend is num) _clockSend = clockSend != 0;
    final snapshot = hmi.menuItemValue(HMIProtocol.MENU_ID_SNAPSHOT_PRGCHGE);
    if (snapshot is num) _snapshotPrgCh = snapshot.toInt();
    final pedalboard = hmi.menuItemValue(HMIProtocol.MENU_ID_PB_PRGCHNGE);
    if (pedalboard is num) _pedalboardPrgCh = pedalboard.toInt();
  }

  void _subscribe() {
    final hmi = widget.hmiServer;
    if (hmi == null) return;

    _subscription = hmi.onMenuItem.listen((event) {
      setState(() {
        switch (event.menuId) {
          case HMIProtocol.MENU_ID_MIDI_CLK_SOURCE:
            _clockSource = (event.value as num).toInt();
            break;
          case HMIProtocol.MENU_ID_MIDI_CLK_SEND:
            _clockSend = event.value == 1;
            break;
          case HMIProtocol.MENU_ID_SNAPSHOT_PRGCHGE:
            _snapshotPrgCh = (event.value as num).toInt();
            break;
          case HMIProtocol.MENU_ID_PB_PRGCHNGE:
            _pedalboardPrgCh = (event.value as num).toInt();
            break;
        }
      });
    });
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  void _setClockSource(int value) {
    setState(() {
      _clockSource = value;
    });
    _log.info('Setting MIDI clock source to $value');
    widget.hmiServer?.setMidiClockSource(value);
  }

  void _setSnapshotPrgCh(int value) {
    setState(() {
      _snapshotPrgCh = value;
    });
    _log.info('Setting snapshot program change channel to $value');
    widget.hmiServer?.setSnapshotPrgCh(value);
  }

  void _setPedalboardPrgCh(int value) {
    setState(() {
      _pedalboardPrgCh = value;
    });
    _log.info('Setting pedalboard program change channel to $value');
    widget.hmiServer?.setPedalboardPrgCh(value);
  }

  void _toggleClockSend() {
    final newState = !_clockSend;
    setState(() {
      _clockSend = newState;
    });
    _log.info('Setting MIDI clock send to $newState');
    widget.hmiServer?.setMidiClockSend(newState);
  }

  Widget _buildChannelSelector({
    required String title,
    required String subtitle,
    required int value,
    required ValueChanged<int> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8.0),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.bodyLarge),
                Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
          DropdownButton<int>(
            value: value,
            items: [
              const DropdownMenuItem(value: 0, child: Text('Off')),
              for (var ch = 1; ch <= 16; ch++)
                DropdownMenuItem(value: ch, child: Text('$ch')),
            ],
            onChanged: (v) {
              if (v != null) onChanged(v);
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16.0),
      children: [
        // Clock source
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Clock Source',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 16),
                SegmentedButton<int>(
                  segments: [
                    for (int i = 0; i < _clockSourceLabels.length; i++)
                      ButtonSegment(
                        value: i,
                        label: Text(_clockSourceLabels[i]),
                        icon: Icon(_getClockSourceIcon(i)),
                      ),
                  ],
                  selected: {_clockSource},
                  onSelectionChanged: (values) {
                    _setClockSource(values.first);
                  },
                ),
                const SizedBox(height: 16),
                Text(
                  _getClockSourceDescription(_clockSource),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // Clock send
        Card(
          child: SwitchListTile(
            title: const Text('Send MIDI Clock'),
            subtitle: const Text('Transmit clock to connected MIDI devices'),
            value: _clockSend,
            onChanged: (value) => _toggleClockSend(),
            secondary: Icon(
              Icons.output,
              color: _clockSend ? Colors.green : null,
            ),
          ),
        ),
        const SizedBox(height: 16),

        // Program change navigation
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Program Change Channels',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                _buildChannelSelector(
                  title: 'Pedalboards',
                  subtitle:
                      'Program changes switch pedalboards on this channel',
                  value: _pedalboardPrgCh,
                  onChanged: _setPedalboardPrgCh,
                ),
                _buildChannelSelector(
                  title: 'Snapshots',
                  subtitle: 'Program changes switch snapshots on this channel',
                  value: _snapshotPrgCh,
                  onChanged: _setSnapshotPrgCh,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  IconData _getClockSourceIcon(int source) {
    switch (source) {
      case 0:
        return Icons.speed;
      case 1:
        return Icons.piano;
      case 2:
        return Icons.link;
      default:
        return Icons.help;
    }
  }

  String _getClockSourceDescription(int source) {
    switch (source) {
      case 0:
        return 'Use internal clock. Tempo is controlled by the device.';
      case 1:
        return 'Sync to external MIDI clock. Connect a MIDI source.';
      case 2:
        return 'Sync via Ableton Link over the network.';
      default:
        return '';
    }
  }
}

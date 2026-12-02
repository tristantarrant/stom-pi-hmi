import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/hmi_server.dart';

final _log = Logger('Profiles');

/// mod-ui stores device profiles as `profile1.json` … `profile4.json` in
/// MOD_DATA_DIR (`Profile.NUM_PROFILES` in mod/profile.py); `profile5.json` is
/// the "intermediate" state and is not a slot.
///
/// The HMI protocol has no "list profiles" command and never sends names: the
/// only thing the host announces is the current index, in the `boot` payload.
const int kNumProfiles = 4;

class ProfilesWidget extends StatefulWidget {
  final HMIServer? hmiServer;

  const ProfilesWidget({super.key, this.hmiServer});

  @override
  State<ProfilesWidget> createState() => _ProfilesWidgetState();
}

class _ProfilesWidgetState extends State<ProfilesWidget> {
  /// 1-based profile index -> whether the slot has been stored yet
  final Map<int, bool> _stored = {};
  int _currentIndex = -1;
  StreamSubscription<BootEvent>? _bootSubscription;

  @override
  void initState() {
    super.initState();
    _loadSlots();
    _subscribe();
  }

  void _subscribe() {
    final hmi = widget.hmiServer;
    if (hmi == null) return;

    _bootSubscription = hmi.onBoot.listen((event) {
      setState(() {
        _currentIndex = event.profileIndex;
      });
    });
  }

  void _loadSlots() {
    final dataDir = Platform.environment['MOD_DATA_DIR'] ??
        '${Platform.environment['HOME']}/data';

    for (var i = 1; i <= kNumProfiles; i++) {
      _stored[i] = File('$dataDir/profile$i.json').existsSync();
    }
  }

  @override
  void dispose() {
    _bootSubscription?.cancel();
    super.dispose();
  }

  void _loadProfile(int index) {
    _log.info('Loading profile $index');
    widget.hmiServer?.loadProfile(index);
    setState(() {
      _currentIndex = index;
    });
  }

  void _storeProfile(int index) {
    showDialog(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Store Profile'),
          content: Text('Store the current device settings into profile $index?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                _log.info('Storing profile $index');
                widget.hmiServer?.storeProfile(index);
                Navigator.pop(context);
                setState(() {
                  _stored[index] = true;
                  _currentIndex = index;
                });
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Profile $index stored'),
                    duration: const Duration(seconds: 1),
                  ),
                );
              },
              child: const Text('Store'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Info card
        Card(
          margin: const EdgeInsets.all(16.0),
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Row(
              children: [
                const Icon(Icons.info_outline, color: Colors.blue),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    'Profiles store device settings like input/output gains, expression pedal modes, and system preferences.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
        ),
        // Profiles list
        Expanded(
          child: ListView.builder(
            itemCount: kNumProfiles,
            itemBuilder: (context, i) {
              final index = i + 1;
              final stored = _stored[index] ?? false;
              final isSelected = index == _currentIndex;

              return ListTile(
                leading: Icon(
                  isSelected ? Icons.check_circle : Icons.person_outline,
                  color: isSelected ? Colors.green : null,
                ),
                title: Text('Profile $index'),
                subtitle: Text(stored ? 'Stored' : 'Empty'),
                selected: isSelected,
                onTap: stored ? () => _loadProfile(index) : null,
                trailing: IconButton(
                  icon: const Icon(Icons.save),
                  onPressed: () => _storeProfile(index),
                  tooltip: 'Store current settings',
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/backgrounds.dart';
import 'package:stom_pi_hmi/bank.dart';
import 'package:stom_pi_hmi/banks.dart';
import 'package:stom_pi_hmi/bypass.dart';
import 'package:stom_pi_hmi/gpio_client.dart';
import 'package:stom_pi_hmi/home.dart';
import 'package:stom_pi_hmi/hmi_protocol.dart';
import 'package:stom_pi_hmi/hmi_server.dart';
import 'package:stom_pi_hmi/information.dart';
import 'package:stom_pi_hmi/appliance.dart';
import 'package:stom_pi_hmi/midi_settings.dart';
import 'package:stom_pi_hmi/pane_layout.dart';
import 'package:stom_pi_hmi/pedalboards.dart';
import 'package:stom_pi_hmi/player.dart';
import 'package:stom_pi_hmi/profiles.dart';
import 'package:stom_pi_hmi/network.dart';
import 'package:stom_pi_hmi/settings.dart';
import 'package:stom_pi_hmi/version.dart';
import 'package:stom_pi_hmi/snapshots.dart';
import 'package:stom_pi_hmi/track_player.dart';
import 'package:stom_pi_hmi/tuner.dart';

const appName = 'Stom-Pi';
const accentColor = Colors.orange;
final log = Logger(appName);

void main() {
  _setupLogging();
  log.info('Stom-Pi HMI starting (build $gitCommit)');
  logApplianceDiagnostics();
  runApp(const UI());
}

void _setupLogging() {
  // Set log level based on build mode
  Logger.root.level = kDebugMode ? Level.ALL : Level.INFO;

  Logger.root.onRecord.listen((record) {
    // Skip noisy loggers
    if (record.loggerName == "term") return;

    final line = '[${record.time.toIso8601String()}] '
        '${record.level.name.padRight(7)} '
        '${record.loggerName}: ${record.message}';

    // journald/systemd captures stdout; without this the logging package only
    // went to dart:developer, which is invisible on flutter-pi.
    stdout.writeln(line);
    if (record.error != null) stdout.writeln('  error: ${record.error}');
    if (record.stackTrace != null) stdout.writeln(record.stackTrace);

    // Map logging levels to severity for dart:developer
    final int level;
    switch (record.level.name) {
      case 'FINEST':
      case 'FINER':
      case 'FINE':
        level = 500; // DiagnosticLevel.debug
        break;
      case 'CONFIG':
      case 'INFO':
        level = 800; // DiagnosticLevel.info
        break;
      case 'WARNING':
        level = 900; // DiagnosticLevel.warning
        break;
      case 'SEVERE':
      case 'SHOUT':
        level = 1000; // DiagnosticLevel.error
        break;
      default:
        level = 800;
    }

    developer.log(
      record.message,
      time: record.time,
      level: level,
      name: record.loggerName,
      error: record.error,
      stackTrace: record.stackTrace,
    );
  });
}

class UI extends StatelessWidget {
  const UI({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: appName,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
                seedColor: accentColor, brightness: Brightness.dark)
            .copyWith(
          primary: accentColor,
          primaryContainer: accentColor,
          onPrimaryContainer: Colors.black,
        ),
        useMaterial3: true,
      ),
      home: const PiEdeUI(title: appName),
    );
  }
}

class PiEdeUI extends StatefulWidget {
  const PiEdeUI({super.key, required this.title});

  final String title;

  @override
  State<PiEdeUI> createState() => _PiEdeUIState();
}

class _PiEdeUIState extends State<PiEdeUI> {
  final HMIServer hmiServer = HMIServer.init();
  final GPIOClient gpioClient = GPIOClient.init();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  /// Drawer index of the split Home screen (the startup page). The other
  /// indexes are the full pages listed in the drawer.
  static const int _homePage = 10;
  static const int _settingsPage = 11;

  final PaneLayoutStore _paneLayoutStore = PaneLayoutStore();
  PaneMode _paneMode = PaneMode.one;
  final BackgroundStore _backgroundStore = BackgroundStore();
  String _backgroundId = defaultBackgroundId;
  int _selectedWidget = _homePage;

  /// AppBar title. The pedalboards view is the home screen and keeps the
  /// product name; every other page shows its own title.
  String _title = appName;

  // Bank state. The id is whatever mod-ui uses in `pb <bank> <index>`; it is
  // learned from the `is`/`b` messages, never guessed (it shifts by one when
  // the host has factory banks enabled).
  int _currentBankId = 0;
  String _currentBankName = '';

  /// True once the user picked a bank in the drawer. From then on the host is
  /// not allowed to move the selection: it falls back to "All Pedalboards" in
  /// `is` when a saved pedalboard is not in the current bank (and its last.json
  /// used to reset to bank 0 on every save), which looked like a random jump.
  bool _bankChosenByUser = false;
  List<Bank> _banks = [];
  bool _banksLoaded = false;

  /// Whether a host bank listing has been seen. The first one is not used to
  /// re-resolve the selected bank: until then the name may come from the disk
  /// fallback, whose indexes do not match the host's.
  bool _bankListSeen = false;

  // Active pedalboard index from HMI events
  int _activePedalboardIndex = 0;

  /// Bumped on every `pchng`, so the pedalboard view reacts even when the
  /// announced index equals its current one (after a local swipe).
  int _pedalboardChangeSerial = 0;

  // Transport state (synced from HMI menu item events)
  double _bpm = 120.0;
  int _bpb = 4;

  @override
  void initState() {
    super.initState();
    // Synchronous so the saved split layout is there on the first frame (an
    // async load would flash the one-pane layout).
    _paneMode = _paneLayoutStore.loadSync();
    _backgroundId = _backgroundStore.loadSync();
    _loadBanks();
    _subscribeToHmiEvents();
    // Load the saved output/volume selection and the JACK port list early, so
    // the AppBar strip and the player page agree from the first frame.
    TrackPlayer.instance.initialise();
    // Starting a track with a known BPM moves the host tempo with it, so
    // tempo-synced effects follow the backing track.
    TrackPlayer.instance.onBpm = (bpm) => hmiServer.setTempo(bpm.toDouble());
  }

  /// Disk fallback so the bank picker is not empty before the host answers.
  Future<void> _loadBanks() async {
    final fromDisk = await Bank.loadAll();
    if (!mounted) return;
    setState(() {
      _banks = fromDisk;
      _banksLoaded = true;
      _updateBankName();
    });
    hmiServer.getBanks();
  }

  void _updateBankName() {
    final bank = _banks.where((b) => b.id == _currentBankId).firstOrNull;
    _currentBankName = bank?.title ?? '';
  }

  void _subscribeToHmiEvents() {
    hmiServer.onConnected.listen((_) {
      // (re)connected: everything asked for earlier was dropped
      hmiServer.getBanks();
    });

    hmiServer.onBankList.listen((event) async {
      final fromDisk = await Bank.loadAll();
      if (!mounted) return;

      final banks = Bank.merge(event.banks, fromDisk);

      // Bank ids are positions, so creating/deleting a bank shifts them. Re-find
      // the selected bank by title; fall back to the first real bank when it is
      // gone (e.g. the user deleted the bank they were on). The first listing
      // just establishes the ids (the disk fallback indexes don't match).
      final currentName = _currentBankName;
      var selectedId = _currentBankId;
      if (_bankListSeen) {
        final byId = banks.where((b) => b.id == selectedId).firstOrNull;
        final sameBank = byId != null &&
            !byId.isDivider &&
            (currentName.isEmpty ||
                hwTitle(byId.title) == hwTitle(currentName));
        if (!sameBank) {
          final byName = banks
              .where((b) =>
                  currentName.isNotEmpty &&
                  hwTitle(b.title) == hwTitle(currentName))
              .firstOrNull;
          final fallback =
              byName ?? banks.where((b) => !b.isDivider).firstOrNull;
          if (fallback != null) selectedId = fallback.id;
        }
      }
      _bankListSeen = true;

      setState(() {
        _banks = banks;
        _currentBankId = selectedId;
        _banksLoaded = true;
        _updateBankName();
      });
      hmiServer.setCurrentBank(selectedId);
    });

    hmiServer.onInitialState.listen((event) {
      if (!mounted) return;
      final hostBank = event.bankId;
      // Before the user picks a bank, the host's saved bank is how the last
      // session is restored. Afterwards our selection wins: the host reports
      // "All Pedalboards" whenever the loaded board is not in the bank it has
      // recorded, which must not move the drawer's selection.
      final keepSelection = _bankChosenByUser && hostBank != _currentBankId;
      log.info(
          "Main: initial state: bank=$hostBank index=${event.pedalboardIndex}"
          "${keepSelection ? ' (keeping $_currentBankId)' : ''}");
      if (!keepSelection) {
        // Let the next `b` listing accept this id instead of re-resolving the
        // previous title.
        _bankListSeen = false;
      }
      setState(() {
        if (!keepSelection) _currentBankId = hostBank;
        _activePedalboardIndex = event.pedalboardIndex;
        _updateBankName();
      });
      hmiServer.setCurrentBank(_currentBankId);
      // (re)initialised: refresh the bank list too
      hmiServer.getBanks();
    });

    hmiServer.onPedalboardChange.listen((event) {
      if (!mounted) return;
      log.info("Main: pedalboard change event: index=${event.index}");
      _closeDrawerIfOpen();
      setState(() {
        _activePedalboardIndex = event.index;
        _pedalboardChangeSerial++;
        // The Home pane follows the host on its own; only leave a full page.
        if (_selectedWidget != _homePage) {
          _selectedWidget = 0;
          _title = appName;
        }
      });
    });

    hmiServer.onPedalboardLoad.listen((event) {
      if (!mounted) return;
      log.info(
          "Main: pedalboard load event: index=${event.index}, uri=${event.uri}");
      _closeDrawerIfOpen();
      setState(() {
        _activePedalboardIndex = event.index;
        if (_selectedWidget != _homePage) {
          _selectedWidget = 0;
          _title = appName;
        }
      });
    });

    hmiServer.onMenuItem.listen((event) {
      if (!mounted) return;
      setState(() {
        switch (event.menuId) {
          case HMIProtocol.MENU_ID_TEMPO:
            _bpm = (event.value as num).toDouble();
            break;
          case HMIProtocol.MENU_ID_BEATS_PER_BAR:
            _bpb = event.value as int;
            break;
          case HMIProtocol.MENU_ID_PLAY_STATUS:
            break;
        }
      });
    });

    hmiServer.onBoot.listen((event) {
      // The boot payload carries the active profile, whose program-change
      // channels decide which MIDI path the user is relying on.
      logApplianceDiagnostics(profileIndex: event.profileIndex);
    });
  }

  void _closeDrawerIfOpen() {
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
      _scaffoldKey.currentState?.closeDrawer();
    }
  }

  void _onBankSelected(Bank bank) {
    _bankChosenByUser = true;
    setState(() {
      _currentBankId = bank.id;
      _currentBankName = bank.title;
      _activePedalboardIndex = 0;
      // Home shows the new bank's boards in its pane; only a full page needs
      // to go back to the pedalboard view.
      if (_selectedWidget != _homePage) {
        _selectedWidget = 0;
        _title = appName;
      }
    });
    hmiServer.setCurrentBank(_currentBankId);
    // Tell the host which bank we are browsing (`b 2 <bank>`): it records it, so
    // `is` after a reconnect reports the same bank and a save keeps it.
    hmiServer.getBanks(bankId: bank.id);
  }

  void _onHome() {
    setState(() {
      _selectedWidget = _homePage;
      _title = appName;
    });
  }

  /// Cycles the Home layout 1 → 2 → 3 panes and remembers it.
  ///
  /// The icon is also shown on the full pedalboard page. In one-pane mode that
  /// page looks exactly like Home, so without this the icon seemed to vanish
  /// when a tab/expand tap (or a program change) moved the app there; tapping
  /// now always lands on Home so the chosen layout is visible.
  void _cyclePaneMode() {
    setState(() {
      _paneMode = _paneMode.next;
      _selectedWidget = _homePage;
      _title = appName;
    });
    _paneLayoutStore.save(_paneMode);
    log.info('Home layout: ${_paneMode.number} pane(s)');
  }

  /// Toolbar layout button.
  ///
  /// On Home it cycles 1 → 2 → 3. The full pedalboard page (index 0) is a
  /// single pane, so there it is drawn as the 1-pane icon; tapping it returns
  /// to Home with the stored split layout instead of cycling (peeking at the
  /// full page must not throw the 2/3-pane choice away).
  Widget _buildLayoutAction() {
    final fullPage = _selectedWidget == 0;
    final mode = fullPage ? PaneMode.one : _paneMode;
    final tooltip = fullPage
        ? (_paneMode == PaneMode.one
            ? 'Layout: 1 pane'
            : 'Layout: 1 pane — tap to return to the split Home')
        : '${_paneMode.tooltip} — tap to cycle';
    return IconButton(
      visualDensity: VisualDensity.compact,
      tooltip: tooltip,
      icon: Icon(mode.icon, size: 20),
      onPressed: fullPage ? _onHome : _cyclePaneMode,
    );
  }

  void _onPedalboard() {
    setState(() {
      _selectedWidget = 0;
      _title = appName;
    });
  }

  void _onBanks() {
    setState(() {
      _selectedWidget = 1;
      _title = 'Banks';
    });
  }

  void _onNetwork() {
    setState(() {
      _selectedWidget = 2;
      _title = 'Network';
    });
  }

  void _onSettings() {
    setState(() {
      _selectedWidget = _settingsPage;
      _title = 'Settings';
    });
  }

  /// Applies a background picked on the Settings page and remembers it.
  void _onBackgroundSelected(AppBackground background) {
    setState(() {
      _backgroundId = background.id;
    });
    _backgroundStore.save(background.id);
    log.info('Background: ${background.id}');
  }

  void _onTuner() {
    setState(() {
      _selectedWidget = 3;
      _title = 'Tuner';
    });
  }

  void _onSnapshots() {
    setState(() {
      _selectedWidget = 4;
      _title = 'Snapshots';
    });
  }

  void _onPlayer() {
    setState(() {
      _selectedWidget = 9;
      _title = 'Player';
    });
  }

  void _onBypass() {
    setState(() {
      _selectedWidget = 6;
      _title = 'Bypass';
    });
  }

  void _onMIDI() {
    setState(() {
      _selectedWidget = 7;
      _title = 'MIDI';
    });
  }

  void _onProfiles() {
    setState(() {
      _selectedWidget = 8;
      _title = 'Profiles';
    });
  }

  Widget _powerButton(
      IconData icon, String label, Color color, VoidCallback onPressed) {
    return Expanded(
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            border: Border.all(color: Colors.white24),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 40, color: color),
              const SizedBox(height: 6),
              Text(label, style: TextStyle(color: color)),
            ],
          ),
        ),
      ),
    );
  }

  void _onPowerOff(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return Dialog(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('Power',
                    style:
                        TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 20),
                Row(
                  children: [
                    _powerButton(Icons.close, 'Cancel', Colors.white70, () {
                      Navigator.of(dialogContext).pop();
                    }),
                    const SizedBox(width: 12),
                    _powerButton(Icons.terminal, 'Shell', Colors.orange, () {
                      Navigator.of(dialogContext).pop();
                      _exitToShell();
                    }),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _powerButton(Icons.restart_alt, 'Restart', Colors.orange,
                        () {
                      Navigator.of(dialogContext).pop();
                      _runPowerCommand('reboot');
                    }),
                    const SizedBox(width: 12),
                    _powerButton(
                        Icons.power_settings_new, 'Shutdown', Colors.red, () {
                      Navigator.of(dialogContext).pop();
                      _runPowerCommand('shutdown');
                    }),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _exitToShell() async {
    log.info('Exiting to shell');
    try {
      await Process.run('sudo', ['systemctl', 'stop', 'stom-pi-hmi.service']);
    } catch (e) {
      log.warning('Failed to exit to shell: $e');
    }
  }

  Future<void> _runPowerCommand(String action) async {
    log.info(action);
    final args = action == 'reboot' ? ['reboot'] : ['shutdown', 'now'];
    try {
      await Process.run('sudo', args);
    } catch (e) {
      log.warning('Failed to $action: $e');
    }
  }

  Widget _buildBody() {
    switch (_selectedWidget) {
      case 0:
        return PedalboardsWidget(
          hmiServer: hmiServer,
          bankId: _currentBankId,
          activePedalboardIndex: _activePedalboardIndex,
          pedalboardChangeSerial: _pedalboardChangeSerial,
          liveBpm: _bpm,
          liveBpb: _bpb,
          onPedalboardChanged: (index) {
            if (index == _activePedalboardIndex) return;
            setState(() {
              _activePedalboardIndex = index;
            });
          },
          onPedalboardInfo: (name, bpm, bpb) {
            setState(() {
              _bpm = bpm;
              _bpb = bpb.toInt();
            });
          },
          onTransportChanged: (bpm, bpb) {
            setState(() {
              _bpm = bpm;
              _bpb = bpb;
            });
          },
          backgroundAsset: backgroundForId(_backgroundId).asset,
        );
      case 1:
        return BanksWidget(
          hmiServer: hmiServer,
          selectedBankId: _currentBankId,
          banks: _banks,
          loading: !_banksLoaded,
          onBankSelected: _onBankSelected,
        );
      case 2:
        return const NetworkPage();
      case 3:
        return TunerWidget(hmiServer: hmiServer);
      case 4:
        return SnapshotsWidget(hmiServer: hmiServer);
      case 5:
        return const Center(child: Text('Transport'));
      case 6:
        return BypassWidget(hmiServer: hmiServer);
      case 7:
        return MIDISettingsWidget(hmiServer: hmiServer);
      case 8:
        return ProfilesWidget(hmiServer: hmiServer);
      case 9:
        return const PlayerWidget();
      case _homePage:
        return HomeWidget(
          mode: _paneMode,
          hmiServer: hmiServer,
          bankId: _currentBankId,
          activePedalboardIndex: _activePedalboardIndex,
          pedalboardChangeSerial: _pedalboardChangeSerial,
          liveBpm: _bpm,
          liveBpb: _bpb,
          onPedalboardChanged: (index) {
            if (index == _activePedalboardIndex) return;
            setState(() {
              _activePedalboardIndex = index;
            });
          },
          onPedalboardInfo: (name, bpm, bpb) {
            setState(() {
              _bpm = bpm;
              _bpb = bpb.toInt();
            });
          },
          onTransportChanged: (bpm, bpb) {
            setState(() {
              _bpm = bpm;
              _bpb = bpb;
            });
          },
          onOpenPedalboards: _onPedalboard,
          onOpenPlayer: _onPlayer,
          backgroundAsset: backgroundForId(_backgroundId).asset,
        );
      case _settingsPage:
        return SettingsPage(
          backgroundId: _backgroundId,
          onBackgroundSelected: _onBackgroundSelected,
        );
      default:
        return const Center(child: Text('Unknown view'));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        toolbarHeight: 34,
        title: GestureDetector(
          onTap: () => _scaffoldKey.currentState?.openDrawer(),
          child: Text(_title),
        ),
        leading: IconButton(
          icon: const Icon(Icons.menu),
          onPressed: () => _scaffoldKey.currentState?.openDrawer(),
        ),
        actions: [
          // The player pane duplicates the now-playing strip in the split
          // layouts (and the 800 px toolbar has no room for both).
          if (!(_selectedWidget == _homePage && _paneMode != PaneMode.one))
            _NowPlayingAction(onOpen: _onPlayer),
          if (_selectedWidget == _homePage || _selectedWidget == 0)
            _buildLayoutAction(),
          Center(
            child: ConstrainedBox(
              // A long bank title must not crowd the toolbar actions out.
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(
                _currentBankName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Information',
            icon: const Icon(Icons.info_outline, size: 20),
            onPressed: () => showInformation(context),
          ),
        ],
      ),
      body: _buildBody(),
      drawer: Drawer(
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            ListTile(
              leading: const Icon(Icons.home),
              title: const Text('Home'),
              // The layout is cycled with the toolbar icon on Home (and on the
              // full pedalboard page); the drawer only reports the current one.
              subtitle: Text(_paneMode.tooltip),
              // The full pedalboard page (0) is Home at full width, so it
              // keeps Home selected in the drawer too.
              selected: _selectedWidget == _homePage || _selectedWidget == 0,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance.addPostFrameCallback((_) => _onHome());
              },
            ),
            ListTile(
              leading: const Icon(Icons.camera),
              title: const Text('Snapshots'),
              selected: _selectedWidget == 4,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance
                    .addPostFrameCallback((_) => _onSnapshots());
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder),
              title: const Text('Banks'),
              selected: _selectedWidget == 1,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance.addPostFrameCallback((_) => _onBanks());
              },
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.tune),
              title: const Text('Tuner'),
              selected: _selectedWidget == 3,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance.addPostFrameCallback((_) => _onTuner());
              },
            ),
            ListTile(
              leading: const Icon(Icons.library_music),
              title: const Text('Player'),
              selected: _selectedWidget == 9,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance
                    .addPostFrameCallback((_) => _onPlayer());
              },
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.piano),
              title: const Text('MIDI'),
              selected: _selectedWidget == 7,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance.addPostFrameCallback((_) => _onMIDI());
              },
            ),
            ListTile(
              leading: const Icon(Icons.volume_off),
              title: const Text('Bypass'),
              selected: _selectedWidget == 6,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance
                    .addPostFrameCallback((_) => _onBypass());
              },
            ),
            ListTile(
              leading: const Icon(Icons.person),
              title: const Text('Profiles'),
              selected: _selectedWidget == 8,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance
                    .addPostFrameCallback((_) => _onProfiles());
              },
            ),
            ListTile(
              leading: const Icon(Icons.wifi),
              title: const Text('Network'),
              selected: _selectedWidget == 2,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance
                    .addPostFrameCallback((_) => _onNetwork());
              },
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.settings),
              title: const Text('Settings'),
              selected: _selectedWidget == _settingsPage,
              onTap: () {
                _closeDrawerIfOpen();
                WidgetsBinding.instance
                    .addPostFrameCallback((_) => _onSettings());
              },
            ),
            ListTile(
              leading: const Icon(Icons.power_settings_new),
              title: const Text('Power'),
              onTap: () {
                _closeDrawerIfOpen();
                _onPowerOff(context);
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact "now playing" strip in the AppBar: play/pause and stop stay
/// reachable from every page, so the track can be handled without leaving the
/// pedalboard you are editing.
class _NowPlayingAction extends StatelessWidget {
  const _NowPlayingAction({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: TrackPlayer.instance,
      builder: (context, _) {
        final player = TrackPlayer.instance;
        final track = player.track;
        if (track == null || player.state == PlayerState.stopped) {
          return const SizedBox.shrink();
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: player.isPlaying ? 'Pause track' : 'Resume track',
              icon: Icon(player.isPlaying ? Icons.pause : Icons.play_arrow,
                  size: 20),
              onPressed: () =>
                  player.isPlaying ? player.pause() : player.resume(),
            ),
            InkWell(
              onTap: onOpen,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 170),
                child: Text(
                  track.title,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Stop track',
              icon: const Icon(Icons.stop, size: 20),
              onPressed: player.stop,
            ),
            const SizedBox(width: 4),
          ],
        );
      },
    );
  }
}

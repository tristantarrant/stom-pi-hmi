import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/bank.dart';
import 'package:stom_pi_hmi/hmi_protocol.dart';
import 'package:stom_pi_hmi/hmi_server.dart';
import 'package:stom_pi_hmi/pedalboard.dart';
import 'package:stom_pi_hmi/pedal.dart';
import 'package:stom_pi_hmi/pedal_editor.dart';
import 'package:stom_pi_hmi/program_slots.dart';

final log = Logger('Pedalboards');

typedef PedalboardInfoCallback = void Function(
    String name, double bpm, int bpb);
typedef TransportChangeCallback = void Function(double bpm, int bpb);

class PedalboardsWidget extends StatefulWidget {
  final HMIServer? hmiServer;
  final int bankId;
  final int activePedalboardIndex;
  final PedalboardInfoCallback? onPedalboardInfo;
  final TransportChangeCallback? onTransportChanged;

  /// Called when the user swipes to another pedalboard, so the parent's
  /// [activePedalboardIndex] stays in sync with the host. Without this a later
  /// `pchng` to that same index would look like "no change" and be swallowed.
  final ValueChanged<int>? onPedalboardChanged;

  /// Incremented by the parent for every `pchng`. The index alone is not
  /// enough: after a local swipe the parent's index may already hold the value
  /// the host announces, so the change would be lost.
  final int pedalboardChangeSerial;
  final double? liveBpm;
  final int? liveBpb;

  /// Narrow Home-pane rendering: the name/snapshot overlay is scaled down, the
  /// transport bar is reduced to BPM/beat dots and the edit FAB is replaced by
  /// an "open full page" button.
  final bool compact;

  /// Opens the full-screen pedalboard page; used by the compact pane.
  final VoidCallback? onOpenFull;

  /// JPEG asset drawn behind the pedalboards (see `backgrounds.dart`).
  final String backgroundAsset;

  const PedalboardsWidget(
      {super.key,
      this.hmiServer,
      this.bankId = 1,
      this.activePedalboardIndex = 0,
      this.onPedalboardInfo,
      this.onTransportChanged,
      this.onPedalboardChanged,
      this.pedalboardChangeSerial = 0,
      this.liveBpm,
      this.liveBpb,
      this.compact = false,
      this.onOpenFull,
      this.backgroundAsset = 'assets/rust.jpg'});

  @override
  State<PedalboardsWidget> createState() => _PedalboardsWidgetState();
}

class _PedalboardsWidgetState extends State<PedalboardsWidget> {
  var pedalboards = <Pedalboard>[];
  var activePedalboard = -1;
  var _editMode = false;
  bool _loadingPedalboards = true;
  List<Pedal>? _pedals;
  bool _loadingPedals = false;
  Pedal? _selectedPedal;
  StreamSubscription<PedalboardLoadEvent>? _loadSubscription;
  StreamSubscription<FileParamEvent>? _fileParamSubscription;
  StreamSubscription<void>? _clearSubscription;
  StreamSubscription<MenuItemEvent>? _transportSubscription;
  StreamSubscription<SnapshotsEvent>? _snapshotSubscription;
  StreamSubscription<PedalboardListEvent>? _listSubscription;
  StreamSubscription<InitialStateEvent>? _initialStateSubscription;
  StreamSubscription<void>? _connectSubscription;
  PageController? _pageController;
  Timer? _listingFallbackTimer;

  // Snapshot state
  List<Snapshot> _snapshots = [];
  int _currentSnapshotIndex = -1;

  // Transport state
  double _bpm = 120.0;
  int _bpb = 4;
  bool _playing = false;
  Timer? _beatTimer;
  int _currentBeat = 0;

  // Transport editor
  bool _transportEditorVisible = false;
  double _savedBpm = 120.0;
  int _savedBpb = 4;
  int? _lastTap;
  final List<double> _tapTempos = [];
  final ScrollController _bpbScrollController = ScrollController();

  bool get _transportModified => _bpm != _savedBpm || _bpb != _savedBpb;

  // Store file param values received from HMI (instance -> paramUri -> path)
  final Map<String, Map<String, String>> _fileParamValues = {};

  /// Normalize instance name by removing brackets and /graph/ prefix
  String _normalizeInstanceName(String name) {
    var result = name;
    if (result.startsWith('<')) {
      result = result.substring(1);
    }
    if (result.endsWith('>')) {
      result = result.substring(0, result.length - 1);
    }
    if (result.startsWith('/graph/')) {
      result = result.substring(7); // Remove '/graph/'
    }
    return result;
  }

  @override
  void initState() {
    super.initState();
    if (widget.liveBpm != null) _bpm = widget.liveBpm!;
    if (widget.liveBpb != null) _bpb = widget.liveBpb!;
    load();
    _subscribeToHmiEvents();
  }

  void _subscribeToHmiEvents() {
    final hmi = widget.hmiServer;
    if (hmi == null) return;

    _loadSubscription = hmi.onPedalboardLoad.listen((event) {
      log.info(
          "HMI pedalboard load event: index=${event.index}, uri=${event.uri}");
      // Find pedalboard by URI if possible, otherwise use index
      final idx = pedalboards.indexWhere((pb) => pb.path.endsWith(event.uri));
      int? targetIndex;
      if (idx >= 0) {
        targetIndex = idx;
      } else if (event.index >= 0 && event.index < pedalboards.length) {
        targetIndex = event.index;
      }
      if (targetIndex != null) {
        setState(() {
          activePedalboard = targetIndex!;
          _editMode = false;
          _pedals = null;
          _selectedPedal = null;
          _snapshots = [];
          _currentSnapshotIndex = -1;
        });
        _pageController?.jumpToPage(targetIndex);
        hmi.getSnapshots();
      }
    });

    _clearSubscription = hmi.onPedalboardClear.listen((_) {
      log.info("HMI pedalboard clear event");
      // The host is (re)loading a board; any parse cached from before the load
      // is stale, and the file parameters belong to the old board.
      if (activePedalboard >= 0 && activePedalboard < pedalboards.length) {
        pedalboards[activePedalboard].invalidate();
      }
      setState(() {
        _editMode = false;
        _pedals = null;
        _selectedPedal = null;
        _snapshots = [];
        _currentSnapshotIndex = -1;
      });
      _fileParamValues.clear();
    });

    _connectSubscription = hmi.onConnected.listen((_) {
      // the app may have started before the host; ask again now
      load();
    });

    _listSubscription = hmi.onPedalboardList.listen((event) {
      if (!mounted || event.bankId != widget.bankId) return;
      log.info(
          "HMI pedalboard list: bank=${event.bankId} count=${event.pedalboards.length}");
      _listingFallbackTimer?.cancel();
      _lastListing = event.pedalboards;
      _applyListing(event.pedalboards);
    });

    _initialStateSubscription = hmi.onInitialState.listen((event) {
      if (!mounted) return;
      if (event.bankId != widget.bankId) {
        // The host is on another bank than the one we are showing; the bank
        // change is propagated by the parent.
        return;
      }
      if (event.pedalboardIndex >= 0 &&
          event.pedalboardIndex != activePedalboard) {
        setState(() {
          activePedalboard = event.pedalboardIndex;
          _editMode = false;
          _pedals = null;
          _selectedPedal = null;
          _snapshots = [];
          _currentSnapshotIndex = -1;
        });
        _pageController?.jumpToPage(event.pedalboardIndex);
        widget.hmiServer?.getSnapshots();
      }
    });

    _transportSubscription = hmi.onMenuItem.listen((event) {
      switch (event.menuId) {
        case HMIProtocol.MENU_ID_TEMPO:
          setState(() {
            _bpm = (event.value as num).toDouble();
          });
          _restartBeatTimer();
          break;
        case HMIProtocol.MENU_ID_BEATS_PER_BAR:
          setState(() {
            _bpb = event.value as int;
            _currentBeat = 0;
          });
          break;
        case HMIProtocol.MENU_ID_PLAY_STATUS:
          setState(() {
            _playing = event.value == 1;
          });
          if (_playing) {
            _startBeatTimer();
          } else {
            _stopBeatTimer();
          }
          break;
      }
    });

    _snapshotSubscription = hmi.onSnapshots.listen((event) {
      if (!mounted) return;
      setState(() {
        _snapshots = event.snapshots;
        _currentSnapshotIndex = event.currentIndex;
      });
    });

    _fileParamSubscription = hmi.onFileParam.listen((event) {
      // Normalize the instance name from HMI (e.g., /graph/ratatouille -> ratatouille)
      final normalizedInstance = _normalizeInstanceName(event.instance);
      log.info(
          "HMI file param event: instance=${event.instance} -> $normalizedInstance, uri=${event.paramUri}, path=${event.path}");

      // Store the value for later (when pedals are loaded)
      _fileParamValues.putIfAbsent(normalizedInstance, () => {});
      _fileParamValues[normalizedInstance]![event.paramUri] = event.path;

      // Also update pedals if they're already loaded
      _applyFileParamToPedals(normalizedInstance, event.paramUri, event.path);
    });
  }

  void _applyFileParamToPedals(
      String normalizedInstance, String paramUri, String path) {
    if (_pedals == null) return;

    for (final pedal in _pedals!) {
      // Check if this event is for this pedal (match instance name)
      final instanceName = _normalizeInstanceName(pedal.instanceName);
      if (instanceName == normalizedInstance) {
        // Update the file parameter
        if (pedal.fileParameters != null) {
          for (final param in pedal.fileParameters!) {
            if (param.uri == paramUri) {
              setState(() {
                param.currentPath = path;
              });
              log.info("Updated file param ${param.label} to $path");
              break;
            }
          }
        }
        break;
      }
    }
  }

  void _applyStoredFileParams() {
    if (_pedals == null) return;

    for (final pedal in _pedals!) {
      final instanceName = _normalizeInstanceName(pedal.instanceName);
      final storedParams = _fileParamValues[instanceName];
      if (storedParams != null && pedal.fileParameters != null) {
        for (final param in pedal.fileParameters!) {
          final storedPath = storedParams[param.uri];
          if (storedPath != null) {
            param.currentPath = storedPath;
            log.fine("Applied file param ${param.label} = $storedPath");
          }
        }
      }
    }
    // Trigger a rebuild to show the applied values
    setState(() {});
  }

  void _startBeatTimer() {
    _stopBeatTimer();
    final interval = Duration(milliseconds: (60000 / _bpm).round());
    _currentBeat = 0;
    _beatTimer = Timer.periodic(interval, (_) {
      if (!mounted) return;
      setState(() {
        _currentBeat = (_currentBeat + 1) % _bpb;
      });
    });
  }

  void _stopBeatTimer() {
    _beatTimer?.cancel();
    _beatTimer = null;
    _currentBeat = 0;
  }

  void _restartBeatTimer() {
    if (_playing) _startBeatTimer();
  }

  void _initTransportFromPedalboard(int index) {
    if (index >= 0 && index < pedalboards.length) {
      final pb = pedalboards[index];
      _bpm = pb.bpm;
      _bpb = pb.bpb;
      _savedBpm = pb.bpm;
      _savedBpb = pb.bpb;
      widget.onPedalboardInfo?.call(pb.name, pb.bpm, pb.bpb);
    }
  }

  @override
  void didUpdateWidget(PedalboardsWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The Home pane keeps this State when the pane count changes (same
    // position in the Row). Entering the split layout must leave edit mode and
    // the transport editor behind.
    if (widget.compact != oldWidget.compact) {
      _editMode = false;
      _selectedPedal = null;
      _transportEditorVisible = false;
    }
    // Sync live transport values from parent
    if (widget.liveBpm != null && widget.liveBpm != _bpm) {
      _bpm = widget.liveBpm!;
    }
    if (widget.liveBpb != null && widget.liveBpb != _bpb) {
      _bpb = widget.liveBpb!;
    }
    if (widget.bankId != oldWidget.bankId) {
      // Bank changed: ask the host for that bank's listing
      load();
    } else {
      final serialChanged =
          widget.pedalboardChangeSerial != oldWidget.pedalboardChangeSerial;
      final indexChanged =
          widget.activePedalboardIndex != oldWidget.activePedalboardIndex;
      // A local swipe updates the parent index and calls back; do not repeat
      // the reset here. A `pchng` always acts, even for the current page.
      if (serialChanged ||
          (indexChanged && widget.activePedalboardIndex != activePedalboard)) {
        final targetIndex = widget.activePedalboardIndex;
        if (targetIndex >= 0 && targetIndex < pedalboards.length) {
          log.info('Pedalboards: applying host index $targetIndex '
              '(current $activePedalboard, ${pedalboards.length} listed)');
          setState(() {
            activePedalboard = targetIndex;
            _editMode = false;
            _pedals = null;
            _selectedPedal = null;
            _snapshots = [];
            _currentSnapshotIndex = -1;
          });
          _pageController?.jumpToPage(targetIndex);
          widget.hmiServer?.getSnapshots();
        } else if (targetIndex >= pedalboards.length) {
          // The host knows about a pedalboard this list does not (yet); ask for
          // the bank again. `_setPedalboards` then opens the requested index.
          log.warning('Pedalboards: host index $targetIndex is beyond the '
              '${pedalboards.length} listed; reloading the bank');
          load();
        }
      }
    }
  }

  @override
  void dispose() {
    _loadSubscription?.cancel();
    _fileParamSubscription?.cancel();
    _clearSubscription?.cancel();
    _transportSubscription?.cancel();
    _snapshotSubscription?.cancel();
    _listSubscription?.cancel();
    _initialStateSubscription?.cancel();
    _connectSubscription?.cancel();
    _listingFallbackTimer?.cancel();
    _stopBeatTimer();
    _bpbScrollController.dispose();
    _pageController?.dispose();
    super.dispose();
  }

  // Cached pedalboard data from disk — only rescanned on explicit reload
  Map<String, Pedalboard> _allPedalboards = {};

  /// Last listing the host sent for the current bank, used to keep the host's
  /// order after a disk rescan (a save rewrites the TTL but not the ordering).
  List<PedalboardEntry>? _lastListing;

  /// Scan the filesystem for pedalboards and cache them.
  Future<void> _scanPedalboards() async {
    var pedalboardsDir = Platform.environment['MOD_USER_PEDALBOARDS_DIR'] ??
        '${Platform.environment['HOME']}/.pedalboards';
    Directory dir = Directory(pedalboardsDir);
    log.info("Scanning pedalboards from $dir");
    if (!dir.existsSync()) {
      log.warning("Pedalboards directory does not exist: $pedalboardsDir");
      _allPedalboards = {};
      return;
    }

    var pDirs = dir.listSync(recursive: false).toList();
    final scanned = <String, Pedalboard>{};
    for (var pDir in pDirs) {
      final pb = Pedalboard.load(pDir);
      if (pb != null) scanned[pb.path] = pb;
    }
    _allPedalboards = scanned;
  }

  /// Build the page list from mod-ui's own ordering for [bankId].
  ///
  /// The index the host expects in `pb <bank> <index>` is the position in *its*
  /// bank listing, which is not necessarily the order we find bundles on disk,
  /// so the listing wins and disk data is only used to fill in the content.
  void _applyListing(List<PedalboardEntry> entries, {int? activeIndex}) {
    if (!mounted) return;

    final byTitle = <String, Pedalboard>{};
    for (final pb in _allPedalboards.values) {
      byTitle[hwTitle(pb.name)] = pb;
    }

    final newPedalboards = <Pedalboard>[];
    for (final entry in entries) {
      final local = byTitle[hwTitle(entry.title)];
      if (local != null) {
        newPedalboards.add(local);
      } else {
        // Factory boards live outside the user pedalboard dir (and boards with
        // missing plugins cannot be parsed): list them by name only.
        log.info(
            "Pedalboard '${entry.title}' is not on disk, showing title only");
        newPedalboards.add(Pedalboard(entry.title, '', ''));
      }
    }

    _setPedalboards(newPedalboards, activeIndex: activeIndex);
  }

  /// Disk-only fallback, used when the host does not answer the listing request.
  Future<List<Pedalboard>> _filterForBank() async {
    final newPedalboards = <Pedalboard>[];

    final banks = await Bank.loadAll();
    if (!mounted) return [];
    final bank = banks.where((b) => b.id == widget.bankId).firstOrNull;

    if (bank != null && bank.pedalboardBundles.isNotEmpty) {
      // User bank: show only its pedalboards, in banks.json order
      for (final bundle in bank.pedalboardBundles) {
        final pb = _allPedalboards[bundle] ??
            _allPedalboards.values.where((p) {
              try {
                return Directory(p.path).resolveSymbolicLinksSync() ==
                    Directory(bundle).resolveSymbolicLinksSync();
              } catch (_) {
                return false;
              }
            }).firstOrNull;
        if (pb != null) {
          newPedalboards.add(pb);
        } else {
          log.warning("Bank pedalboard not found on disk: $bundle");
        }
      }
    } else {
      // "All Pedalboards": show all, sorted alphabetically by path
      final sorted = _allPedalboards.values.toList();
      sorted.sort((a, b) => a.path.compareTo(b.path));
      newPedalboards.addAll(sorted);
    }

    return newPedalboards;
  }

  /// Full reload: rescan the filesystem, then ask the host for its bank listing.
  Future load() async {
    log.info("Loading pedalboards for bank ${widget.bankId}");
    _lastListing = null;
    await _scanPedalboards();
    if (!mounted) return;

    final hmi = widget.hmiServer;
    if (hmi == null) {
      await _applyFilter();
      return;
    }

    setState(() {
      _loadingPedalboards = true;
    });
    hmi.getPedalboards(widget.bankId);

    // If the host is not reachable, fall back to what is on disk.
    _listingFallbackTimer?.cancel();
    _listingFallbackTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || !_loadingPedalboards) return;
      log.warning("No pedalboard listing from the host, falling back to disk");
      _applyFilter();
    });
  }

  /// Apply bank filter on cached data (no filesystem rescan).
  Future _applyFilter({int? activeIndex}) async {
    final newPedalboards = await _filterForBank();
    if (!mounted) return pedalboards;
    _setPedalboards(newPedalboards, activeIndex: activeIndex);
    return pedalboards;
  }

  /// Re-read the pedalboard bundles after the host rewrote them (a save) or
  /// after an edit that the host applied.
  ///
  /// The app reads boards from disk, so once mod-ui has written the TTL the
  /// cached model is stale. This rescans, re-applies the host's ordering, and
  /// reloads the open editor. Set [refreshHostListing] after a save-as (new
  /// title/path, new bank entry) so `b`/`p` are requested again.
  Future<void> resync({bool refreshHostListing = false}) async {
    log.info('Resyncing pedalboards from disk');
    _listingFallbackTimer?.cancel();
    await _scanPedalboards();
    if (!mounted) return;

    final wasEditing = _editMode;
    final current = activePedalboard;
    final listing = _lastListing;
    if (listing != null && !refreshHostListing) {
      _applyListing(listing, activeIndex: current);
    } else {
      await _applyFilter(activeIndex: current);
    }
    if (!mounted) return;

    if (wasEditing) {
      setState(() {
        _editMode = true;
      });
      await _reloadPedals(refresh: true);
    }

    if (refreshHostListing) {
      final hmi = widget.hmiServer;
      hmi?.getBanks();
      hmi?.getPedalboards(widget.bankId);
    }
  }

  /// Load the active pedalboard's plugins, optionally dropping the cached parse
  /// first (a save or an external edit changes the TTL).
  Future<void> _reloadPedals({bool refresh = false}) async {
    if (activePedalboard < 0 || activePedalboard >= pedalboards.length) {
      if (mounted) {
        setState(() {
          _loadingPedals = false;
        });
      }
      return;
    }

    setState(() {
      _loadingPedals = true;
    });

    final board = pedalboards[activePedalboard];
    if (refresh) board.invalidate();
    final pedals = await board.getPedals();
    if (!mounted) return;

    setState(() {
      _pedals = pedals;
      _loadingPedals = false;
    });
    // Stored `fpc` values win over what the TTL says for file parameters.
    _applyStoredFileParams();
  }

  void _setPedalboards(List<Pedalboard> newPedalboards, {int? activeIndex}) {
    if (!mounted) return;

    // Update state atomically — dispose old controller after the frame
    // to avoid disposing it while the PageView still references it.
    //
    // The parent's activePedalboardIndex only tracks host-initiated changes, so
    // a caller that rebuilds the list (resync) passes the locally active page.
    final preferred = activeIndex ?? widget.activePedalboardIndex;
    final initialPage = newPedalboards.isEmpty
        ? 0
        : preferred.clamp(0, newPedalboards.length - 1);
    final oldController = _pageController;
    _pageController = PageController(initialPage: initialPage);
    if (initialPage >= 0 && initialPage < newPedalboards.length) {
      final pb = newPedalboards[initialPage];
      // Only use TTL values if no live values were provided
      if (widget.liveBpm == null) _bpm = pb.bpm;
      if (widget.liveBpb == null) _bpb = pb.bpb;
      widget.onPedalboardInfo?.call(pb.name, _bpm, _bpb);
    }
    setState(() {
      pedalboards = newPedalboards;
      activePedalboard = newPedalboards.isEmpty ? -1 : initialPage;
      _loadingPedalboards = false;
      _editMode = false;
      _pedals = null;
      _selectedPedal = null;
      _snapshots = [];
      _currentSnapshotIndex = -1;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      oldController?.dispose();
    });
    // Request snapshots for the active pedalboard
    widget.hmiServer?.getSnapshots();
  }

  @override
  String toStringShort() {
    return activePedalboard < 0
        ? 'Pedalboard'
        : pedalboards[activePedalboard].name;
  }

  void _toggleEditMode() async {
    if (_editMode) {
      setState(() {
        _editMode = false;
      });
      // Jump to the active pedalboard page after rebuild
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_pageController != null && _pageController!.hasClients) {
          _pageController!.jumpToPage(activePedalboard);
        }
      });
    } else {
      setState(() {
        _editMode = true;
      });

      // Re-parse the bundle: the TTL may have been rewritten by a save or by
      // the web UI since this Pedalboard object was loaded.
      await _reloadPedals(refresh: true);
    }
  }

  void _toggleTransportEditor() {
    setState(() {
      _transportEditorVisible = !_transportEditorVisible;
    });
    if (_transportEditorVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBpb());
    }
  }

  void _scrollToBpb() {
    if (!_bpbScrollController.hasClients) return;
    const segmentWidth = 40.0;
    final targetOffset = (_bpb - 1) * segmentWidth -
        (_bpbScrollController.position.viewportDimension / 2) +
        (segmentWidth / 2);
    _bpbScrollController.animateTo(
      targetOffset.clamp(0.0, _bpbScrollController.position.maxScrollExtent),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
    );
  }

  void _setTempo(double value) {
    setState(() {
      _bpm = value;
    });
  }

  void _commitTempo() {
    log.info('Setting tempo to $_bpm BPM');
    widget.hmiServer?.setTempo(_bpm);
    widget.onTransportChanged?.call(_bpm, _bpb);
  }

  void _setBeatsPerBar(int value) {
    setState(() {
      _bpb = value;
      _currentBeat = 0;
    });
    log.info('Setting beats per bar to $value');
    widget.hmiServer?.setBeatsPerBar(value);
    widget.onTransportChanged?.call(_bpm, _bpb);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBpb());
  }

  void _togglePlay() {
    final newState = !_playing;
    setState(() {
      _playing = newState;
    });
    log.info('Setting play status to $newState');
    widget.hmiServer?.setPlayStatus(newState);
    if (newState) {
      _startBeatTimer();
    } else {
      _stopBeatTimer();
    }
  }

  void _tapTempo() {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_lastTap != null) {
      final diff = now - _lastTap!;
      if (diff > 200 && diff < 2000) {
        final bpm = 60000.0 / diff;
        _tapTempos.add(bpm);
        if (_tapTempos.length > 4) _tapTempos.removeAt(0);
        final avgBpm = _tapTempos.reduce((a, b) => a + b) / _tapTempos.length;
        setState(() {
          _bpm = avgBpm.roundToDouble();
        });
        widget.hmiServer?.setTempo(_bpm);
        widget.onTransportChanged?.call(_bpm, _bpb);
      }
    }
    _lastTap = now;
  }

  Future<void> _saveTransport() async {
    log.info('Saving pedalboard transport');
    final ok =
        await (widget.hmiServer?.savePedalboard() ?? Future.value(false));
    if (!mounted) return;

    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Saving the pedalboard failed')),
      );
      return;
    }

    setState(() {
      _savedBpm = _bpm;
      _savedBpb = _bpb;
    });
    // mod-ui rewrote the bundle; pick up the new TTL.
    await resync();
  }

  Widget _buildTransportBar(bool isActive) {
    if (widget.compact) return _buildCompactTransportBar(isActive);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.7),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // BPM display
          Text(
            '${_bpm.toStringAsFixed(_bpm == _bpm.roundToDouble() ? 0 : 1)} BPM',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.bold,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(width: 24),
          // Time signature
          Text(
            '$_bpb/4',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 22,
              fontFamily: 'monospace',
            ),
          ),
          if (isActive) ...[
            const SizedBox(width: 24),
            // Beat indicators
            _buildBeatDots(size: 14, spacing: 3),
          ],
          const Spacer(),
          Icon(
            _transportEditorVisible
                ? Icons.keyboard_arrow_down
                : Icons.keyboard_arrow_up,
            color: Colors.white54,
            size: 20,
          ),
        ],
      ),
    );
  }

  /// Transport bar for a Home pane: no editor arrow, smaller type and beat
  /// dots that shrink instead of overflowing the narrow column.
  Widget _buildCompactTransportBar(bool isActive) {
    final bpmText =
        '${_bpm.toStringAsFixed(_bpm == _bpm.roundToDouble() ? 0 : 1)} BPM';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.7),
      ),
      child: Row(
        children: [
          Text(
            bpmText,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.bold,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$_bpb/4',
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 13,
              fontFamily: 'monospace',
            ),
          ),
          const Spacer(),
          if (isActive)
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: _buildBeatDots(size: 10, spacing: 2),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBeatDots({required double size, required double spacing}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(_bpb, (i) {
        final isCurrentBeat = _playing && i == _currentBeat;
        final isDownbeat = i == 0;
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: spacing),
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isCurrentBeat
                  ? (isDownbeat ? Colors.orange : Colors.white)
                  : Colors.white24,
              boxShadow: isCurrentBeat
                  ? [
                      BoxShadow(
                        color: isDownbeat
                            ? Colors.orange.withValues(alpha: 0.6)
                            : Colors.white.withValues(alpha: 0.4),
                        blurRadius: isDownbeat ? 8 : 4,
                        spreadRadius: isDownbeat ? 2 : 1,
                      )
                    ]
                  : null,
            ),
          ),
        );
      }),
    );
  }

  Widget _buildTransportEditor() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      decoration: BoxDecoration(
        color: const Color(0xF01E1E1E),
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // BPM slider row
          Row(
            children: [
              SizedBox(
                width: 100,
                child: Text(
                  '${_bpm.toStringAsFixed(1)} BPM',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'monospace'),
                ),
              ),
              Expanded(
                child: SliderTheme(
                  data: SliderThemeData(
                    activeTrackColor: Colors.orange,
                    thumbColor: Colors.orange,
                    inactiveTrackColor: Colors.white24,
                    overlayColor: Colors.orange.withValues(alpha: 0.2),
                  ),
                  child: Slider(
                    value: _bpm.clamp(20, 280),
                    min: 20,
                    max: 280,
                    divisions: 260,
                    onChanged: _setTempo,
                    onChangeEnd: (_) => _commitTempo(),
                  ),
                ),
              ),
            ],
          ),
          // BPB + controls row
          Row(
            children: [
              const Text('BPB',
                  style: TextStyle(color: Colors.white70, fontSize: 14)),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: 32,
                  child: SingleChildScrollView(
                    controller: _bpbScrollController,
                    scrollDirection: Axis.horizontal,
                    child: SegmentedButton<int>(
                      segments: List.generate(16, (i) {
                        final v = i + 1;
                        return ButtonSegment(
                            value: v,
                            label: Text('$v',
                                style: const TextStyle(fontSize: 12)));
                      }),
                      selected: {_bpb.clamp(1, 16)},
                      onSelectionChanged: (values) =>
                          _setBeatsPerBar(values.first),
                      style: ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        foregroundColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? Colors.black
                                : Colors.white70),
                        backgroundColor: WidgetStateProperty.resolveWith(
                            (states) => states.contains(WidgetState.selected)
                                ? Colors.orange
                                : Colors.transparent),
                        side: WidgetStateProperty.all(
                            const BorderSide(color: Colors.white24)),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // Play/Stop
              SizedBox(
                width: 40,
                height: 32,
                child: IconButton.filled(
                  onPressed: _togglePlay,
                  icon:
                      Icon(_playing ? Icons.stop : Icons.play_arrow, size: 18),
                  style: IconButton.styleFrom(
                    backgroundColor: _playing ? Colors.red : Colors.green,
                    foregroundColor: Colors.white,
                    padding: EdgeInsets.zero,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // Tap tempo
              SizedBox(
                width: 40,
                height: 32,
                child: IconButton.outlined(
                  onPressed: _tapTempo,
                  icon: const Icon(Icons.touch_app, size: 18),
                  style: IconButton.styleFrom(
                    foregroundColor: Colors.white70,
                    side: const BorderSide(color: Colors.white24),
                    padding: EdgeInsets.zero,
                  ),
                ),
              ),
              if (_transportModified) ...[
                const SizedBox(width: 8),
                SizedBox(
                  height: 32,
                  child: FilledButton.icon(
                    onPressed: _saveTransport,
                    icon: const Icon(Icons.save, size: 16),
                    label: const Text('Save', style: TextStyle(fontSize: 12)),
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.orange,
                      foregroundColor: Colors.black,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  void _showSnapshotSelector() {
    if (_snapshots.length <= 1) return;

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xF01E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'Snapshots',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const Divider(height: 1, color: Colors.white24),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.4,
                ),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _snapshots.length,
                  itemBuilder: (context, index) {
                    final snapshot = _snapshots[index];
                    final isSelected = index == _currentSnapshotIndex;
                    return ListTile(
                      leading: Icon(
                        isSelected ? Icons.check_circle : Icons.circle_outlined,
                        color: isSelected ? Colors.orange : Colors.white38,
                      ),
                      title: Text(
                        snapshot.name,
                        style: TextStyle(
                          color: isSelected ? Colors.orange : Colors.white,
                          fontWeight:
                              isSelected ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                      onTap: () {
                        Navigator.pop(context);
                        log.info('Loading snapshot $index: ${snapshot.name}');
                        widget.hmiServer?.loadSnapshot(index);
                        setState(() {
                          _currentSnapshotIndex = index;
                        });
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildOutlinedText(String text,
      {required double fontSize, FontWeight fontWeight = FontWeight.bold}) {
    return Stack(
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: fontWeight,
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 6
              ..color = Colors.white,
          ),
        ),
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: fontWeight,
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3
              ..color = Colors.black,
          ),
        ),
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: fontSize,
            fontWeight: fontWeight,
          ),
        ),
      ],
    );
  }

  Widget _buildPedalboardPage(int index) {
    final pedalboard = pedalboards[index];

    final hasSnapshots = _snapshots.isNotEmpty;
    final currentSnapshotName = (_currentSnapshotIndex >= 0 &&
            _currentSnapshotIndex < _snapshots.length)
        ? _snapshots[_currentSnapshotIndex].name
        : null;

    return Stack(children: [
      Image.asset(
        widget.backgroundAsset,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
      ),
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        // The transport bar is overlaid at the bottom of the pane; the name
        // (upper half) and the program boxes (lower half) stop above it.
        bottom: _transportBarHeight,
        child: Column(
          children: [
            // Upper half: the loaded pedalboard and snapshot names.
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: GestureDetector(
                    onTap: _snapshots.length > 1 ? _showSnapshotSelector : null,
                    // In a Home pane the board name can be much wider than
                    // the pane; scale it down instead of clipping it.
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildOutlinedText(pedalboard.name,
                              fontSize: widget.compact ? 40 : 50),
                          if (hasSnapshots && currentSnapshotName != null) ...[
                            const SizedBox(height: 4),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildOutlinedText(currentSnapshotName,
                                    fontSize: 24, fontWeight: FontWeight.w500),
                                if (_snapshots.length > 1) ...[
                                  const SizedBox(width: 6),
                                  const Icon(Icons.unfold_more,
                                      color: Colors.white70, size: 20),
                                ],
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // Lower half: the five MIDI program slots of the current block.
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(6, 2, 6, 8),
                child: _buildProgramSlots(index),
              ),
            ),
          ],
        ),
      ),
    ]);
  }

  /// Height reserved at the bottom of the pane for the transport bar.
  double get _transportBarHeight => widget.compact ? 30 : 44;

  /// The five numbered program boxes: the block of five pedalboard positions
  /// (1-based: 1–5, 6–10, …) that contains the displayed page.
  Widget _buildProgramSlots(int activeIndex) {
    final positions = programBlockPositions(activeIndex);
    final names = <String?>[
      for (final position in positions)
        position >= 0 && position < pedalboards.length
            ? pedalboards[position].name.replaceAll('_', ' ')
            : null,
    ];
    return ProgramSlots(
      names: names,
      selected: activeIndex - programBlockStart(activeIndex),
      onSelect: (slot) => _selectPedalboard(positions[slot]),
    );
  }

  /// Jumps to a pedalboard from its program box; the PageView's
  /// `onPageChanged` then loads it on the host, exactly like a swipe.
  void _selectPedalboard(int index) {
    if (index == activePedalboard) return;
    if (index < 0 || index >= pedalboards.length) return;
    if (_pageController == null || !_pageController!.hasClients) return;
    log.info('Pedalboards: selecting $index from a program box');
    _pageController!.animateToPage(
      index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Widget _buildPedalboardView() {
    if (_loadingPedalboards || pedalboards.isEmpty || _pageController == null) {
      return Stack(
        children: [
          Image.asset(
            widget.backgroundAsset,
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
          ),
          if (_loadingPedalboards)
            const Center(
              child: CircularProgressIndicator(color: Colors.orange),
            ),
        ],
      );
    }

    final isActive =
        activePedalboard >= 0 && activePedalboard < pedalboards.length;

    Widget pageView = PageView.builder(
      controller: _pageController,
      itemCount: pedalboards.length,
      onPageChanged: (index) {
        if (index != activePedalboard) {
          _initTransportFromPedalboard(index);
          setState(() {
            activePedalboard = index;
            _pedals = null;
            _selectedPedal = null;
            _snapshots = [];
            _currentSnapshotIndex = -1;
          });
          widget.hmiServer?.loadPedalboard(index, bankId: widget.bankId);
          // Keep the parent's index current so a later `pchng` for this
          // same board is not mistaken for "no change".
          widget.onPedalboardChanged?.call(index);
          // Fetch the new board's snapshots; the host also pushes `sn` for
          // the (re)loaded snapshot when the descriptor enables it.
          widget.hmiServer?.getSnapshots();
        }
      },
      itemBuilder: (context, index) => _buildPedalboardPage(index),
    );
    if (widget.compact) {
      // Swiping still changes the pedalboard (the PageView wins the gesture
      // arena for a drag); a plain tap opens the full page.
      pageView = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: widget.onOpenFull,
        child: pageView,
      );
    }

    return Stack(
      children: [
        pageView,
        // Bottom panel: transport bar + slide-up editor
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Editor panel (slides up/down); the compact pane has no room
              // for it and opens the full page instead.
              if (!widget.compact)
                AnimatedSize(
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeInOut,
                  alignment: Alignment.bottomCenter,
                  child: _transportEditorVisible
                      ? _buildTransportEditor()
                      : const SizedBox.shrink(),
                ),
              // Transport bar (always visible, tappable)
              GestureDetector(
                onTap:
                    widget.compact ? widget.onOpenFull : _toggleTransportEditor,
                child: _buildTransportBar(isActive),
              ),
            ],
          ),
        ),
        if (widget.compact)
          // Expand button overlay: the compact pane has no edit FAB, this is
          // the visible affordance for the full pedalboard page.
          Positioned(
            top: 4,
            right: 4,
            child: IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Open the pedalboard page',
              onPressed: widget.onOpenFull,
              icon: const Icon(Icons.open_in_full, size: 18),
              style: IconButton.styleFrom(
                backgroundColor: Colors.black54,
                foregroundColor: Colors.white70,
              ),
            ),
          )
        else
          // Edit button overlay (above transport bar)
          Positioned(
            bottom: _transportEditorVisible ? 160 : 52,
            right: 8,
            child: FloatingActionButton.small(
              onPressed: _toggleEditMode,
              child: const Icon(Icons.edit),
            ),
          ),
      ],
    );
  }

  Widget _buildPedalListView() {
    if (_loadingPedals) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_pedals == null || _pedals!.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text('No pedals found'),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: _toggleEditMode,
              icon: const Icon(Icons.arrow_back),
              label: const Text('Back'),
            ),
          ],
        ),
      );
    }

    return Column(
      children: [
        // Header with back button
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: _toggleEditMode,
              ),
              Expanded(
                child: Text(
                  pedalboards[activePedalboard].name,
                  style: Theme.of(context).textTheme.titleMedium,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text('${_pedals!.length} pedals'),
            ],
          ),
        ),
        const Divider(height: 1),
        // Pedal list (horizontal scroll)
        Expanded(
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            itemCount: _pedals!.length,
            itemBuilder: (context, index) {
              final pedal = _pedals![index];
              return _buildPedalTile(pedal);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPedalTile(Pedal pedal) {
    // Prefer screenshot (higher resolution) over thumbnail
    String? imagePath;
    if (pedal.screenshotPath != null &&
        File(pedal.screenshotPath!).existsSync()) {
      imagePath = pedal.screenshotPath;
    } else if (pedal.thumbnailPath != null &&
        File(pedal.thumbnailPath!).existsSync()) {
      imagePath = pedal.thumbnailPath;
    }

    return GestureDetector(
      onTap: () {
        log.info('Opening editor for pedal: ${pedal.label}');
        setState(() {
          _selectedPedal = pedal;
        });
      },
      child: SizedBox(
        width: 180,
        child: Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: imagePath != null
                    ? Image.file(
                        File(imagePath),
                        fit: BoxFit.contain,
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (context, error, stackTrace) {
                          return Container(
                            color: Colors.grey.shade300,
                            child: const Icon(Icons.extension, size: 32),
                          );
                        },
                      )
                    : Container(
                        color: Colors.grey.shade300,
                        child: const Icon(Icons.extension, size: 32),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.all(4.0),
                child: Text(
                  pedal.label ?? pedal.instanceName,
                  style: Theme.of(context).textTheme.bodySmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPedalEditorView() {
    return PedalEditorWidget(
      pedal: _selectedPedal!,
      hmiServer: widget.hmiServer,
      onBack: () {
        setState(() {
          _selectedPedal = null;
        });
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget child;
    if (_selectedPedal != null) {
      child = _buildPedalEditorView();
    } else if (_editMode) {
      child = _buildPedalListView();
    } else {
      child = _buildPedalboardView();
    }

    return SizedBox(
      width: double.infinity,
      height: double.infinity,
      child: child,
    );
  }
}

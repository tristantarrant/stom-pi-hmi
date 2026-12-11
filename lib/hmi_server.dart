import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/hmi_protocol.dart';

final log = Logger('HMIServer');

/// Split an HMI payload into tokens.
///
/// mod-ui frames every free-text field with double quotes and only then puts it
/// on the wire (`normalize_for_hw()` in mod/__init__.py), so a naive `split(' ')`
/// mangles any title or name containing a space. Quoted tokens are unquoted;
/// empty quotes (`""`, a bank divider title) yield an empty token.
List<String> tokenizeHmi(String payload) {
  final tokens = <String>[];
  var i = 0;

  while (i < payload.length) {
    final c = payload[i];

    if (c == ' ') {
      i++;
      continue;
    }

    if (c == '"') {
      final end = payload.indexOf('"', i + 1);
      if (end < 0) {
        tokens.add(payload.substring(i + 1));
        break;
      }
      tokens.add(payload.substring(i + 1, end));
      i = end + 1;
      continue;
    }

    var end = payload.indexOf(' ', i);
    if (end < 0) end = payload.length;
    tokens.add(payload.substring(i, end));
    i = end;
  }

  return tokens;
}

/// A bank as announced by mod-ui's `b` listing.
class BankEntry {
  final int id;
  final String title;
  final int flags;
  BankEntry(this.id, this.title, this.flags);

  bool get isDivider => (flags & HMIProtocol.FLAG_NAVIGATION_DIVIDER) != 0;
  bool get isReadOnly => (flags & HMIProtocol.FLAG_NAVIGATION_READ_ONLY) != 0;
  bool get isFactory => (flags & HMIProtocol.FLAG_NAVIGATION_FACTORY) != 0;
}

/// Event emitted with a window (or the full accumulated list) of banks.
class BankListEvent {
  final List<BankEntry> banks;
  BankListEvent(this.banks);
}

/// One pedalboard slot of a bank, as indexed by mod-ui.
class PedalboardEntry {
  /// The index as announced by the host. With factory banks this is the 0-based
  /// position; without them mod-ui prints `position + pedalboard_index_offset`
  /// (1-based), so do not use this to address `pb`/`br`/`pbd`/`ba`.
  final int index;

  /// 0-based position of the entry inside its bank. This is what mod-ui's
  /// handlers index with (`pb`, `br`, `pbd`, `ba`), regardless of the offset
  /// used in the listing.
  final int position;

  final String title;
  final int flags;

  PedalboardEntry(this.index, this.title, this.flags, {int? position})
      : position = position ?? index;
}

/// Event emitted with a window (or the full accumulated list) of pedalboards.
class PedalboardListEvent {
  final int bankId;
  final List<PedalboardEntry> pedalboards;
  PedalboardListEvent(this.bankId, this.pedalboards);
}

/// The `is` (initial state) message mod-ui pushes on every (re)initialisation.
///
/// Payload: ``numPedals startIndex endIndex bankId [bankFlags] pedalboardIndex``
/// followed by one `title`/`index` pair per visible entry (`index flags title`
/// when mod-ui has factory banks enabled).
class InitialStateEvent {
  final int bankId;
  final int pedalboardIndex;
  final int count;
  final List<PedalboardEntry> pedalboards;
  InitialStateEvent(
      this.bankId, this.pedalboardIndex, this.count, this.pedalboards);
}

/// The `boot` message: display brightness, quick-bypass mode, tuner mute,
/// current profile index and (optionally) master volume state.
class BootEvent {
  final int brightness;
  final int quickBypassMode;
  final bool tunerMute;
  final int profileIndex;
  BootEvent(
      this.brightness, this.quickBypassMode, this.tunerMute, this.profileIndex);
}

/// Event emitted when a pedalboard change command is received
class PedalboardChangeEvent {
  final int index;
  PedalboardChangeEvent(this.index);
}

/// Event emitted when a pedalboard load command is received
class PedalboardLoadEvent {
  final int index;
  final String uri;
  PedalboardLoadEvent(this.index, this.uri);
}

/// Event emitted when tuner data is received
class TunerEvent {
  final double frequency;
  final String note;
  final int cents;

  TunerEvent(this.frequency, this.note, this.cents);

  /// Returns true if the tuner has a valid reading
  bool get isValid => note != '?';
}

/// Event emitted when the host announces the tuner input / reference
/// frequency (`ti` / `tr`, sent at boot when the descriptor asks for it).
class TunerSettingsEvent {
  final int input;
  final int refFreq;

  TunerSettingsEvent(this.input, this.refFreq);
}

/// Snapshot data
class Snapshot {
  final int index;
  final String name;

  Snapshot(this.index, this.name);
}

/// Event emitted when snapshots list is received
class SnapshotsEvent {
  final int currentIndex;
  final List<Snapshot> snapshots;

  SnapshotsEvent(this.currentIndex, this.snapshots);
}

/// Event emitted when a menu item value changes
class MenuItemEvent {
  final int menuId;
  final dynamic value;

  MenuItemEvent(this.menuId, this.value);
}

/// Event emitted when a file parameter current value is received
class FileParamEvent {
  final String instance;
  final String paramUri;
  final String path;

  FileParamEvent(this.instance, this.paramUri, this.path);
}

/// The `r <status> [data]` reply to one command.
class HmiReply {
  final int status;
  final String data;

  const HmiReply(this.status, this.data);

  /// `true` when mod-ui accepted the command (`r 1 [data]`).
  ///
  /// mod-ui formats the command callback's result with `%d`, and its HMI
  /// callbacks are Python booleans: success is `1`, refusal is `0` (error
  /// codes such as `-1` pass through). A missing/unknown command answers
  /// `not found`, which `_handleResponse` maps to -1.
  bool get ok => status > 0;

  /// No host was connected when the command was queued.
  static const notConnected = HmiReply(-100, '');

  /// The connection dropped or the reply timed out.
  static const lost = HmiReply(-101, '');

  @override
  String toString() => 'HmiReply($status${data.isEmpty ? '' : ' $data'})';
}

/// A command mod-ui has to answer with `r <status> [data]`.
class _PendingRequest {
  final String command;
  final int props;
  final int index;
  final int bank;

  /// Completed when the reply arrives; null for fire-and-forget sends.
  final Completer<HmiReply>? reply;

  /// Whether the reply feeds the push listing accumulators (`getBanks`,
  /// `getPedalboards`, `getSnapshots`). Direct calls such as
  /// [HMIServer.listPedalboards] parse the reply themselves and must not also
  /// be treated as a windowed listing.
  bool feedListing = false;

  _PendingRequest(this.command,
      {this.props = 0, this.index = 0, this.bank = 0, this.reply});
}

class HMIServer {
  late ServerSocket serverSocket;
  final List<Socket> _clients = [];
  final Map<Socket, List<int>> _buffers = {};

  /// Commands sent to mod-ui that are still waiting for their `r` reply.
  ///
  /// mod-ui answers every command it accepts, one reply per command, so this is
  /// a FIFO. A reply that has no request to match means we are out of sync; the
  /// queue is dropped rather than shifting every later reply by one.
  final List<_PendingRequest> _pending = [];
  Timer? _pendingTimer;

  /// Current bank ID (as indexed by mod-ui, learned from `is`/`b`)
  int _currentBankId = 0;

  /// Index of the snapshot the host is on; only announced by `sn`.
  int _currentSnapshotIndex = -1;

  /// Whether the tuner screen wants the host's tuner plugin (`tn`).
  ///
  /// `tn` makes mod-ui add a tuner instance to the audio host, wire it to the
  /// selected input and start streaming `ts`; `tf` removes it again (and
  /// unmutes the outputs when the tuner-mute setting is on). That host state
  /// outlives an HMI reconnect — and a crash of this app — so the desired
  /// state is reconciled on every connect instead of relying on the widget's
  /// initState/dispose alone. A fresh app assumes the host may still have a
  /// tuner from a previous run and asks for it to be removed.
  bool _tunerWanted = false;
  bool _tunerNeedsOff = true;

  /// Tuner settings as last announced by the host (`ti`/`tr`) or set here.
  /// 427..453 Hz is the firmware's menu range and the gxtuner REFFREQ range.
  static const int tunerRefFreqMin = 427;
  static const int tunerRefFreqMax = 453;
  int _tunerInput = 1;
  int _tunerRefFreq = 440;
  int get tunerInput => _tunerInput;
  int get tunerRefFreq => _tunerRefFreq;

  /// Tuner mute preference (menu item 2 / `boot`), and the settings changes
  /// made while no host was connected so they can be replayed on connect.
  bool _tunerMute = false;
  bool _tunerInputNeedsSync = false;
  bool _tunerRefNeedsSync = false;
  bool _tunerMuteNeedsSync = false;
  bool get tunerMute => _tunerMute;

  /// Last snapshot list handed to the UI (kept across `sn` notifications).
  List<Snapshot> _snapshots = [];

  /// Window accumulation for the paged listings.
  final Map<int, Snapshot> _snapshotAcc = {};
  final Map<int, BankEntry> _bankAcc = {};
  final Map<int, PedalboardEntry> _pedalboardAcc = {};
  int _pedalboardAccBank = 0;

  // Stream controllers for events
  final _pedalboardChangeController =
      StreamController<PedalboardChangeEvent>.broadcast();
  final _pedalboardLoadController =
      StreamController<PedalboardLoadEvent>.broadcast();
  final _pedalboardListController =
      StreamController<PedalboardListEvent>.broadcast();
  final _initialStateController =
      StreamController<InitialStateEvent>.broadcast();
  final _bankListController = StreamController<BankListEvent>.broadcast();
  final _bootController = StreamController<BootEvent>.broadcast();
  final _tunerController = StreamController<TunerEvent>.broadcast();
  final _tunerSettingsController =
      StreamController<TunerSettingsEvent>.broadcast();
  final _snapshotsController = StreamController<SnapshotsEvent>.broadcast();
  final _menuItemController = StreamController<MenuItemEvent>.broadcast();

  /// Last known value of each `c` menu item. Settings pages are rebuilt from
  /// scratch when they are opened, so they seed their controls from this cache
  /// instead of showing defaults until the next host push.
  final Map<int, dynamic> _menuItemValues = {};
  final _fileParamController = StreamController<FileParamEvent>.broadcast();
  final _pedalboardClearController = StreamController<void>.broadcast();
  final _connectController = StreamController<void>.broadcast();

  /// Stream of bank listings (response to [getBanks])
  Stream<BankListEvent> get onBankList => _bankListController.stream;

  /// Stream of pedalboard change events
  Stream<PedalboardChangeEvent> get onPedalboardChange =>
      _pedalboardChangeController.stream;

  /// Stream of pedalboard load events
  Stream<PedalboardLoadEvent> get onPedalboardLoad =>
      _pedalboardLoadController.stream;

  /// Stream of pedalboard listings (response to [getPedalboards])
  Stream<PedalboardListEvent> get onPedalboardList =>
      _pedalboardListController.stream;

  /// Stream of initial-state notifications
  Stream<InitialStateEvent> get onInitialState =>
      _initialStateController.stream;

  /// Stream of boot notifications
  Stream<BootEvent> get onBoot => _bootController.stream;

  /// Stream of tuner events
  Stream<TunerEvent> get onTuner => _tunerController.stream;

  /// Stream of tuner input / reference-frequency announcements (`ti`/`tr`)
  Stream<TunerSettingsEvent> get onTunerSettings =>
      _tunerSettingsController.stream;

  /// Stream of snapshots events
  Stream<SnapshotsEvent> get onSnapshots => _snapshotsController.stream;

  /// Stream of menu item events
  Stream<MenuItemEvent> get onMenuItem => _menuItemController.stream;

  /// Last known value of a `c` menu item (host push or local announcement).
  dynamic menuItemValue(int menuId) => _menuItemValues[menuId];

  /// Stream of file parameter events
  Stream<FileParamEvent> get onFileParam => _fileParamController.stream;

  /// Stream of pedalboard clear events
  Stream<void> get onPedalboardClear => _pedalboardClearController.stream;

  /// Stream of "the host connected (or reconnected)" events.
  ///
  /// This app is the server: it may well start before mod-ui, so anything
  /// requested before that first connection was dropped and has to be asked for
  /// again here.
  Stream<void> get onConnected => _connectController.stream;

  /// Completes once the socket is bound; [port] is valid afterwards.
  Future<void> get ready => _ready.future;

  /// The bound port (with `port: 0` the OS picks one).
  int get port => _serverSocket!.port;

  /// Whether a host (mod-ui) is currently connected.
  bool get connected => _clients.isNotEmpty;

  /// Full wire trace (every RX/TX line, including tuner telemetry and replies)
  /// when the service runs with `MOD_HMI_TRACE=1`. Without it, every command
  /// and reply is logged at INFO except the high-rate `ts` stream.
  bool get _traceWire => Platform.environment['MOD_HMI_TRACE'] == '1';

  DateTime? _lastTunerLog;

  void _logRx(String message) {
    if (!message.startsWith('${HMIProtocol.CMD_TUNER} ')) {
      log.info('RX: $message');
      return;
    }

    // Tuner telemetry is high-rate. With tracing log every message; otherwise
    // sample one per second so the journal proves `ts` is flowing without a
    // flood.
    final now = DateTime.now();
    if (_traceWire ||
        _lastTunerLog == null ||
        now.difference(_lastTunerLog!) > const Duration(seconds: 1)) {
      _lastTunerLog = now;
      log.info('RX: $message');
    } else {
      log.fine('RX: $message');
    }
  }

  void _logTx(String message) {
    if (_traceWire) {
      log.info('TX: $message');
    } else {
      log.fine('TX: $message');
    }
  }

  final Completer<void> _ready = Completer<void>();
  ServerSocket? _serverSocket;
  final List<ServerSocket> _serverSockets = [];
  bool _disposed = false;
  bool _everConnected = false;
  Timer? _connectionHintTimer;

  /// Listen on [port] (the packaged default) and, unless disabled, also on
  /// mod-ui's built-in TCP default (5000). The host is configured with
  /// `MOD_HMI_TCP_PORT`; when that variable is missing mod-ui dials 5000 and the
  /// HMI would otherwise never see it.
  HMIServer.init({int port = 9898, List<int> alsoListen = const [5000]}) {
    _bind(port);
    for (final other in alsoListen) {
      if (other != port) _bind(other, required: false);
    }

    // Port 0 is the test/ephemeral bind; a pending hint timer would trip the
    // widget-test timer check before teardown cancels it.
    if (port != 0) {
      _connectionHintTimer = Timer(const Duration(seconds: 10), () {
        if (_disposed || _everConnected) return;
        log.warning('No host has connected to the HMI yet. Check the mod-ui '
            'environment: MOD_HMI_TRANSPORT must be "tcp" and MOD_HMI_TCP_PORT '
            'must match a listening port (this app listens on '
            '${[
          port,
          ...alsoListen
        ].join(' and ')}; mod-ui defaults to 5000).');
      });
    }
  }

  /// Bind the HMI socket, retrying if the port is still held by a previous
  /// instance. Without the retry (and the log) the app would keep running deaf,
  /// showing its disk fallback while mod-ui's messages go nowhere.
  Future<void> _bind(int port, {bool required = true}) async {
    if (_disposed) return;

    try {
      final socket = await ServerSocket.bind(InternetAddress.anyIPv4, port);
      if (_disposed) {
        await socket.close();
        return;
      }

      _serverSockets.add(socket);
      if (required) _serverSocket = socket;
      log.info("Server is running at <${socket.address}:${socket.port}>"
          '${required ? '' : ' (also listening for the mod-ui default port)'}');
      socket.listen(
        handleNewClient,
        onDone: () {
          socket.close();
          _serverSockets.remove(socket);
          log.info("Server closed on port $port.");
        },
      );
      if (required && !_ready.isCompleted) _ready.complete();
    } catch (e) {
      if (required) {
        log.severe("Could not bind HMI port $port: $e; retrying in 2s");
        if (_disposed) return;
        Timer(const Duration(seconds: 2), () => _bind(port));
      } else {
        // Another service owns the fallback port; the configured one is enough.
        log.warning("Could not bind the optional HMI port $port: $e");
      }
    }
  }

  void handleNewClient(Socket client) {
    final clientAddress = "${client.remoteAddress}:${client.remotePort}";
    log.info("<$clientAddress> connected.");
    _everConnected = true;
    _clients.add(client);
    _buffers[client] = [];
    // anything queued before the (re)connect is stale
    _clearPending();
    _reconcileTuner();
    _connectController.add(null);

    client.listen(
      (data) {
        _buffers[client]!.addAll(data);
        _processBuffer(client);
      },
      onDone: () {
        _clients.remove(client);
        _buffers.remove(client);
        client.close();
        log.info("<$clientAddress> disconnected.");
        // A reconnect means mod-ui restarted; nothing we asked it before is
        // still pending.
        _clearPending();
      },
      onError: (error) {
        log.warning("<$clientAddress> error: $error");
        _clients.remove(client);
        _buffers.remove(client);
        client.close();
        _clearPending();
      },
    );
  }

  void _processBuffer(Socket client) {
    final buffer = _buffers[client]!;

    // Process all complete messages (null-terminated)
    while (true) {
      final nullIndex = buffer.indexOf(0);
      if (nullIndex == -1) break;

      // Extract the message
      final messageBytes = buffer.sublist(0, nullIndex);
      buffer.removeRange(0, nullIndex + 1);

      final message = utf8.decode(messageBytes, allowMalformed: true).trim();
      if (message.isNotEmpty) {
        _handleMessage(client, message);
      }
    }
  }

  /// Host→HMI commands the Dwarf firmware implements that this touchscreen app
  /// has no use for, so it just acknowledges them.
  ///
  /// The firmware answers all of these with `r 0` (`protocol_init` registers
  /// them and each callback ends in `protocol_send_response(CMD_RESPONSE, 0)`);
  /// answering anything else — the previous `r -1` — makes mod-ui's
  /// one-message-in-flight queue report the action as failed and log an error.
  ///
  /// `l` (LED), `displ_bright`, `glcd_*` need the Dwarf's segment LCD and
  /// LEDs; `a`/`d`/`s`/`g`/`pa` need addressable knobs/footswitches (this app
  /// drives plugin parameters by name with `cps` instead); `restore`,
  /// `reset_eeprom` and `screenshot` are maintenance actions from the web UI,
  /// and the last one additionally expects the device to stream display
  /// segments back, which a Flutter surface cannot provide.
  static const Set<String> _acknowledgeOnly = {
    HMIProtocol.CMD_LED,
    HMIProtocol.CMD_DISP_BRIGHTNESS,
    HMIProtocol.CMD_GLCD_TEXT,
    HMIProtocol.CMD_GLCD_DIALOG,
    HMIProtocol.CMD_GLCD_DRAW,
    HMIProtocol.CMD_CONTROL_ADD,
    HMIProtocol.CMD_CONTROL_REMOVE,
    HMIProtocol.CMD_CONTROL_SET,
    HMIProtocol.CMD_CONTROL_GET,
    HMIProtocol.CMD_DWARF_PAGES_AVAILABLE,
    HMIProtocol.CMD_RESTORE,
    HMIProtocol.CMD_RESET_EEPROM,
    HMIProtocol.CMD_SCREENSHOT,
  };

  void _handleMessage(Socket client, String message) {
    _logRx(message);

    final parts = message.split(' ');
    if (parts.isEmpty || parts.first.isEmpty) return;

    final command = parts[0];
    final args = parts.sublist(1);

    if (_acknowledgeOnly.contains(command)) {
      log.fine("Acknowledging unused command: $message");
      _sendResponse(client, 0);
      return;
    }

    switch (command) {
      case HMIProtocol.CMD_RESPONSE:
        _handleResponse(args);
        break;

      case HMIProtocol.CMD_PING:
        _sendResponse(client, 0);
        break;

      case HMIProtocol.CMD_SAY:
        // The reference echoes the message straight back (`cb_say`).
        _sendRaw(client, args.join(' '));
        break;

      case HMIProtocol.CMD_GUI_CONNECTED:
        log.info("GUI connected notification received");
        _sendResponse(client, 0);
        break;

      case HMIProtocol.CMD_GUI_DISCONNECTED:
        log.info("GUI disconnected notification received");
        _sendResponse(client, 0);
        break;

      case HMIProtocol.CMD_PEDALBOARD_CLEAR:
        log.info("Pedalboard clear");
        _pedalboardClearController.add(null);
        _sendResponse(client, 0);
        break;

      case HMIProtocol.CMD_PEDALBOARD_CHANGE:
        _handlePedalboardChange(client, args);
        break;

      case HMIProtocol.CMD_PEDALBOARD_LOAD:
        _handlePedalboardLoad(client, args);
        break;

      case HMIProtocol.CMD_PEDALBOARD_NAME_SET:
        _handlePedalboardNameSet(client, args);
        break;

      case HMIProtocol.CMD_TUNER:
        _handleTuner(client, args);
        break;

      case HMIProtocol.CMD_TUNER_INPUT:
        _handleTunerInput(client, args);
        break;

      case HMIProtocol.CMD_TUNER_REF_FREQ:
        _handleTunerRefFreq(client, args);
        break;

      case HMIProtocol.CMD_SNAPSHOTS:
        _handleSnapshots(client, args);
        break;

      case HMIProtocol.CMD_MENU_ITEM_CHANGE:
        _handleMenuItemChange(client, args);
        break;

      case HMIProtocol.CMD_FILE_PARAM_CURRENT:
        _handleFileParamCurrent(client, args);
        break;

      case HMIProtocol.CMD_INITIAL_STATE:
        _handleInitialState(client, args);
        break;

      case HMIProtocol.CMD_DUO_BOOT:
        _handleBoot(client, args);
        break;

      case HMIProtocol.CMD_SNAPSHOT_NAME_SET:
        _handleSnapshotNameSet(client, args);
        break;

      default:
        // The firmware's protocol_parse answers an unregistered command with
        // the plain text "not found" (RESP_ERR_COMMAND_NOT_FOUND), which
        // mod-ui's Protocol class recognises as a response.
        log.warning("Unknown command: $command");
        _sendRaw(client, 'not found');
    }
  }

  // ============ Outgoing command plumbing ============

  /// Send a command and remember that mod-ui owes us exactly one `r` reply.
  ///
  /// Returns whether the command went out; a command queued while no host is
  /// connected is dropped (the caller may need to flush it on the next
  /// connection, as the tuner does).
  bool _send(String command) {
    if (_clients.isEmpty) {
      log.fine("Not connected, dropping: $command");
      return false;
    }
    _enqueue(_PendingRequest(command.split(' ').first));
    broadcast(command);
    return true;
  }

  /// Send a command and wait for its `r` reply.
  ///
  /// Used where the caller must know the host finished (e.g. a pedalboard save,
  /// after which the on-disk TTL can be re-read) rather than just fire and
  /// forget. The future always completes: with [HmiReply.notConnected],
  /// [HmiReply.lost] (socket dropped / timeout), or the actual reply.
  Future<HmiReply> _request(String command) {
    if (_clients.isEmpty) {
      log.fine("Not connected, dropping: $command");
      return Future.value(HmiReply.notConnected);
    }
    final completer = Completer<HmiReply>();
    _enqueue(_PendingRequest(command.split(' ').first, reply: completer));
    broadcast(command);
    return completer.future;
  }

  void _enqueue(_PendingRequest request) {
    _pending.add(request);
    _armPendingTimeout();
  }

  /// Re-apply the tuner's desired state after a (re)connect.
  ///
  /// A socket reconnect means mod-ui restarted (or is finally up). Its host
  /// state for the tuner may be gone, so an open tuner screen must ask for
  /// `tn` again or it would never receive another `ts`. Conversely a `tf`
  /// that could not be delivered must be replayed so the audio outputs do not
  /// stay muted, and the same goes for input/reference/mute changes made while
  /// no host was connected.
  void _reconcileTuner() {
    if (_tunerInputNeedsSync) {
      log.info("Reconnected, re-applying tuner input $_tunerInput");
      _tunerInputNeedsSync =
          !_send('${HMIProtocol.CMD_TUNER_INPUT} $_tunerInput');
    }
    if (_tunerRefNeedsSync) {
      log.info(
          "Reconnected, re-applying tuner reference frequency $_tunerRefFreq");
      _tunerRefNeedsSync =
          !_send('${HMIProtocol.CMD_TUNER_REF_FREQ} $_tunerRefFreq');
    }
    if (_tunerMuteNeedsSync) {
      log.info("Reconnected, re-applying tuner mute $_tunerMute");
      _tunerMuteNeedsSync = !_send(
          '${HMIProtocol.CMD_MENU_ITEM_CHANGE} ${HMIProtocol.MENU_ID_TUNER_MUTE} ${_tunerMute ? 1 : 0}');
    }
    if (_tunerWanted) {
      log.info("Reconnected with the tuner open, re-requesting it");
      _request(HMIProtocol.CMD_TUNER_ON).then((reply) {
        if (!reply.ok) {
          log.warning("Tuner could not be started after reconnect: $reply "
              '(is the gxtuner plugin installed?)');
        }
      });
    } else if (_tunerNeedsOff) {
      log.info("Reconnected, making sure the host tuner is off");
      _tunerNeedsOff = false;
      _request(HMIProtocol.CMD_TUNER_OFF);
    }
  }

  /// Send a command that carries list context, used when its reply arrives.
  ///
  /// `ssg <props> <snapshot id>`, `p <props> <pedalboard index> <bank id>`,
  /// `b <dir> <bank id>` — all of them page 9 entries at a time.
  void _sendListRequest(_PendingRequest request) {
    final command = buildListingRequest(
      request.command,
      dir: request.props,
      index: request.index,
      bank: request.bank,
    );

    if (_clients.isEmpty) {
      log.fine("Not connected, dropping: $command");
      return;
    }
    request.feedListing = true;
    _enqueue(request);
    broadcast(command);
  }

  void _armPendingTimeout() {
    _pendingTimer?.cancel();
    _pendingTimer = Timer(const Duration(seconds: 8), () {
      if (_pending.isEmpty) return;
      log.warning(
          "No HMI reply for ${_pending.first.command}, dropping ${_pending.length} pending request(s)");
      _clearPending();
    });
  }

  void _clearPending() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
    for (final request in _pending) {
      if (request.reply != null && !request.reply!.isCompleted) {
        request.reply!.complete(HmiReply.lost);
      }
    }
    _pending.clear();
    _snapshotAcc.clear();
    _bankAcc.clear();
    _pedalboardAcc.clear();
  }

  void _handleResponse(List<String> args) {
    _pendingTimer?.cancel();
    _pendingTimer = null;

    if (_pending.isEmpty) {
      log.warning("Unsolicited HMI response: ${args.join(' ')}");
      return;
    }

    final request = _pending.removeAt(0);
    final status = args.isEmpty ? -1 : (int.tryParse(args[0]) ?? -1);
    final data = args.length > 1 ? args.sublist(1).join(' ') : '';

    // Wake up an awaiter (e.g. savePedalboard) before doing any list work.
    if (request.reply != null && !request.reply!.isCompleted) {
      request.reply!.complete(HmiReply(status, data));
    }

    if (status <= 0) {
      log.warning("${request.command} failed with status $status");
      return;
    }

    if (!request.feedListing) return;

    switch (request.command) {
      case HMIProtocol.CMD_SNAPSHOTS:
        _onSnapshotsResponse(data);
        break;
      case HMIProtocol.CMD_BANKS:
        _onBanksResponse(data);
        break;
      case HMIProtocol.CMD_PEDALBOARDS:
        _onPedalboardsResponse(data);
        break;
      default:
        if (data.isNotEmpty)
          log.fine("Response data for ${request.command}: $data");
        break;
    }
  }

  // ============ Listings (request/response, paged 9 at a time) ============

  /// Decode `<count> <start> <end>` plus per-entry tokens.
  static _Window? _parseWindow(String data) {
    final tokens = tokenizeHmi(data);
    if (tokens.length < 3) return null;

    final count = int.tryParse(tokens[0]);
    final start = int.tryParse(tokens[1]);
    final end = int.tryParse(tokens[2]);
    if (count == null || start == null || end == null) return null;

    return _Window(count, start, end, tokens.sublist(3));
  }

  /// Fetch the snapshot list of the current pedalboard.
  ///
  /// The protocol has no "give me everything" form: every reply is a 9 entry
  /// window, so this walks the windows (props = PAGE_UP) until the end is
  /// reached, then emits the accumulated list once.
  void getSnapshots() {
    _snapshotAcc.clear();
    _sendListRequest(_PendingRequest(HMIProtocol.CMD_SNAPSHOTS,
        props: HMIProtocol.FLAG_PAGINATION_INITIAL_REQ));
  }

  void _onSnapshotsResponse(String data) {
    final window = _parseWindow(data);

    if (window == null) {
      // `r 0` with no payload: the pedalboard has no snapshots yet.
      _snapshotsController.add(SnapshotsEvent(-1, []));
      return;
    }

    final tokens = window.tokens;
    for (var i = 0; i + 1 < tokens.length; i += 2) {
      final name = tokens[i];
      final index = int.tryParse(tokens[i + 1]);
      if (index == null) break;
      _snapshotAcc[index] = Snapshot(index, name);
    }

    if (window.end < window.count && window.end > window.start) {
      // next window, starting at the last entry we have
      _sendListRequest(_PendingRequest(HMIProtocol.CMD_SNAPSHOTS,
          props: HMIProtocol.FLAG_PAGINATION_PAGE_UP, index: window.end - 1));
      return;
    }

    _snapshots = _snapshotAcc.values.toList()
      ..sort((a, b) => a.index.compareTo(b.index));
    _snapshotsController.add(SnapshotsEvent(_currentSnapshotIndex, _snapshots));
  }

  /// Fetch the bank list.
  ///
  /// `b <dir> <bank>` takes a *direction*, not a pagination bitmask: the
  /// Dwarf sends `PAGE_DIR_INIT` (2, absolute) with the bank it is on for the
  /// first/refresh request and `PAGE_DIR_UP` (1) with the current hover when
  /// paging (see `request_banks_list()` in the reference firmware). Passing
  /// 1 here would make mod-ui step one bank first.
  void getBanks({int? bankId}) {
    final bank = bankId ?? _currentBankId;
    _bankAcc.clear();
    _sendListRequest(_PendingRequest(HMIProtocol.CMD_BANKS,
        props: HMIProtocol.BANK_DIR_INIT, index: bank < 0 ? 0 : bank));
  }

  void _onBanksResponse(String data) {
    final window = _parseWindow(data);

    if (window == null) {
      _bankListController.add(BankListEvent([]));
      return;
    }

    final tokens = window.tokens;
    final entries = window.end - window.start;

    // Both layouts exist depending on whether mod-ui has factory banks:
    //   factory  : <bankId> <flags> "title"
    //   plain    : "title" <bankId>
    // The entry count is known from the window, so the layout is decidable.
    final factory = tokens.length == entries * 3;

    if (factory) {
      for (var i = 0; i + 2 < tokens.length; i += 3) {
        final id = int.tryParse(tokens[i]);
        final flags = int.tryParse(tokens[i + 1]);
        if (id == null || flags == null) break;
        _bankAcc[id] = BankEntry(id, tokens[i + 2], flags);
      }
    } else {
      for (var i = 0; i + 1 < tokens.length; i += 2) {
        final id = int.tryParse(tokens[i + 1]);
        if (id == null) break;
        _bankAcc[id] = BankEntry(id, tokens[i], 0);
      }
    }

    if (window.end < window.count && window.end > window.start) {
      _sendListRequest(_PendingRequest(HMIProtocol.CMD_BANKS,
          props: HMIProtocol.BANK_DIR_NEXT, index: window.end - 1));
      return;
    }

    final banks = _bankAcc.values.toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    _bankListController.add(BankListEvent(banks));
  }

  /// Fetch the pedalboard list of [bankId] (mod-ui's own indexing).
  ///
  /// Without [makeCurrent] the request does not change the bank used by
  /// [getBanks]/[loadPedalboard] defaults, which matters for the bank editor
  /// looking at a bank other than the one currently shown.
  void getPedalboards(int bankId, {bool makeCurrent = true}) {
    if (makeCurrent) _currentBankId = bankId;
    _pedalboardAcc.clear();
    _pedalboardAccBank = bankId;
    _sendListRequest(_PendingRequest(HMIProtocol.CMD_PEDALBOARDS,
        props: HMIProtocol.FLAG_PAGINATION_INITIAL_REQ,
        index: 0,
        bank: bankId));
  }

  /// Decode the entries of a `p` window, with their 0-based bank positions.
  ///
  /// The layout depends on factory banks, and the announced index carries
  /// mod-ui's `pedalboard_index_offset`; the position is the raw array index,
  /// which is what `pb`, `br`, `pbd` and `ba` index with.
  static List<PedalboardEntry> _parsePedalboardEntries(_Window window) {
    final tokens = window.tokens;
    final count = window.end - window.start;
    final factory = tokens.length == count * 3;
    final result = <PedalboardEntry>[];
    var position = window.start;

    if (factory) {
      for (var i = 0; i + 2 < tokens.length; i += 3, position++) {
        final index = int.tryParse(tokens[i]);
        final flags = int.tryParse(tokens[i + 1]);
        if (index == null || flags == null) break;
        result.add(
            PedalboardEntry(index, tokens[i + 2], flags, position: position));
      }
    } else {
      for (var i = 0; i + 1 < tokens.length; i += 2, position++) {
        final index = int.tryParse(tokens[i + 1]);
        if (index == null) break;
        result.add(PedalboardEntry(index, tokens[i], 0, position: position));
      }
    }

    return result;
  }

  void _onPedalboardsResponse(String data) {
    final window = _parseWindow(data);

    if (window == null) {
      _pedalboardListController
          .add(PedalboardListEvent(_pedalboardAccBank, []));
      return;
    }

    for (final entry in _parsePedalboardEntries(window)) {
      _pedalboardAcc[entry.position] = entry;
    }

    if (window.end < window.count && window.end > window.start) {
      _sendListRequest(_PendingRequest(HMIProtocol.CMD_PEDALBOARDS,
          props: HMIProtocol.FLAG_PAGINATION_PAGE_UP,
          index: window.end - 1,
          bank: _pedalboardAccBank));
      return;
    }

    final pedalboards = _pedalboardAcc.values.toList()
      ..sort((a, b) => a.position.compareTo(b.position));
    _pedalboardListController
        .add(PedalboardListEvent(_pedalboardAccBank, pedalboards));
  }

  /// Fetch a bank's pedalboards without the push event, paging through the
  /// windows. Used by the bank editor (it may look at several banks).
  Future<List<PedalboardEntry>> listPedalboards(int bankId) async {
    final entries = <int, PedalboardEntry>{};
    var index = 0;
    var props = HMIProtocol.FLAG_PAGINATION_INITIAL_REQ;

    while (true) {
      final reply = await _request(buildListingRequest(
        HMIProtocol.CMD_PEDALBOARDS,
        dir: props,
        index: index,
        bank: bankId,
      ));
      if (!reply.ok) {
        log.warning("Listing pedalboards of bank $bankId failed: $reply");
        break;
      }

      final window = _parseWindow(reply.data);
      if (window == null) break;

      for (final entry in _parsePedalboardEntries(window)) {
        entries[entry.position] = entry;
      }

      if (window.end < window.count && window.end > window.start) {
        props = HMIProtocol.FLAG_PAGINATION_PAGE_UP;
        index = window.end - 1;
        continue;
      }
      break;
    }

    return entries.values.toList()
      ..sort((a, b) => a.position.compareTo(b.position));
  }

  // ============ Notifications from mod-ui ============

  void _handleInitialState(Socket client, List<String> args) {
    _sendResponse(client, 0);

    final tokens = tokenizeHmi(args.join(' '));
    if (tokens.length < 5) {
      log.warning("Initial state too short: $tokens");
      return;
    }

    final count = int.tryParse(tokens[0]) ?? 0;
    final start = int.tryParse(tokens[1]) ?? 0;
    final end = int.tryParse(tokens[2]) ?? 0;
    final bankId = int.tryParse(tokens[3]) ?? 0;
    _currentBankId = bankId;

    final entries = end - start;
    final rest = tokens.sublist(4);

    // factory banks add a `bankFlags` field before the pedalboard index, and
    // tag each entry with `<index> <flags> "title"` instead of `"title" <index>`
    final factory = rest.length == 2 + entries * 3;

    final pedalboards = <PedalboardEntry>[];
    final current = factory
        ? (rest.length > 1 ? int.tryParse(rest[1]) ?? -1 : -1)
        : (rest.isNotEmpty ? int.tryParse(rest[0]) ?? -1 : -1);

    final tail = factory
        ? (rest.length > 2 ? rest.sublist(2) : <String>[])
        : (rest.isNotEmpty ? rest.sublist(1) : <String>[]);
    pedalboards
        .addAll(_parsePedalboardEntries(_Window(count, start, end, tail)));

    log.info("Initial state: bank=$bankId current=$current count=$count");
    _initialStateController
        .add(InitialStateEvent(bankId, current, count, pedalboards));
  }

  void _handleBoot(Socket client, List<String> args) {
    _sendResponse(client, 0);

    final tokens = tokenizeHmi(args.join(' '));
    if (tokens.length < 4) {
      log.warning("Boot message too short: $tokens");
      return;
    }

    final brightness = int.tryParse(tokens[0]) ?? 0;
    final quickBypassMode = int.tryParse(tokens[1]) ?? 0;
    final tunerMute = (int.tryParse(tokens[2]) ?? 0) != 0;
    final profileIndex = int.tryParse(tokens[3]) ?? 1;

    log.info("Boot: brightness=$brightness qbmode=$quickBypassMode "
        "tunermute=$tunerMute profile=$profileIndex");
    _tunerMute = tunerMute;
    _bootController
        .add(BootEvent(brightness, quickBypassMode, tunerMute, profileIndex));
  }

  void _handlePedalboardChange(Socket client, List<String> args) {
    final index = args.isEmpty ? null : int.tryParse(args[0]);

    if (index == null) {
      log.warning(
          "Pedalboard change: invalid index '${args.isEmpty ? '' : args[0]}'");
      _sendResponse(client, -1);
      return;
    }

    log.info("Pedalboard change to index: $index");
    _pedalboardChangeController.add(PedalboardChangeEvent(index));
    _sendResponse(client, 0);
  }

  void _handlePedalboardLoad(Socket client, List<String> args) {
    // `pb <bank id> <pedalboard index>` — a request the host itself never sends,
    // but keep answering it for protocol completeness.
    final tokens = tokenizeHmi(args.join(' '));
    if (tokens.length < 2) {
      log.warning("Pedalboard load: missing arguments");
      _sendResponse(client, -1);
      return;
    }

    final index = int.tryParse(tokens[1]);
    if (index == null) {
      log.warning("Pedalboard load: invalid index '${tokens[1]}'");
      _sendResponse(client, -1);
      return;
    }

    _pedalboardLoadController.add(PedalboardLoadEvent(index, ''));
    _sendResponse(client, 0);
  }

  void _handlePedalboardNameSet(Socket client, List<String> args) {
    final tokens = tokenizeHmi(args.join(' '));
    log.info("Pedalboard name set: ${tokens.isEmpty ? '' : tokens.first}");
    _sendResponse(client, 0);
  }

  void _handleSnapshotNameSet(Socket client, List<String> args) {
    // `sn <index> "<name>"` — the only place the host tells us which snapshot is
    // selected, so track it and refresh the list selection.
    final tokens = tokenizeHmi(args.join(' '));
    final index = tokens.isEmpty ? null : int.tryParse(tokens[0]);

    if (index != null) {
      _currentSnapshotIndex = index;
      log.info(
          "Snapshot name set: index=$index name=${tokens.length > 1 ? tokens[1] : ''}");
      _snapshotsController
          .add(SnapshotsEvent(_currentSnapshotIndex, _snapshots));
    }

    _sendResponse(client, 0);

    if (index != null) {
      // `sn` is sent once a load has finished, so this is the right moment to
      // refresh the list (a fetch issued right after `pb` can still see the
      // previous board's snapshots). Answer `sn` first so the host's queue is
      // not waiting on us while it serves the listing.
      getSnapshots();
    }
  }

  void _handleTuner(Socket client, List<String> args) {
    final tokens = tokenizeHmi(args.join(' '));
    if (tokens.length < 3) {
      log.warning("Tuner: missing arguments");
      _sendResponse(client, -1);
      return;
    }

    final frequency = double.tryParse(tokens[0]) ?? 0;
    final note = tokens[1];
    final cents = int.tryParse(tokens[2]) ?? 0;

    log.fine("Tuner: freq=$frequency, note=$note, cents=$cents");
    _tunerController.add(TunerEvent(frequency, note, cents));
    _sendResponse(client, 0);
  }

  /// `ti <port>`: the host telling the HMI which tuner input is selected.
  ///
  /// This is the same direction mod-ui uses at boot when the hardware
  /// descriptor enables `hmi_set_tuner_input` (the Dwarf does; our descriptor
  /// does not). The reference firmware applies only 1 or 2 and always answers
  /// `r 0`, so do the same.
  void _handleTunerInput(Socket client, List<String> args) {
    final input = args.isEmpty ? null : int.tryParse(args[0]);

    if (input == 1 || input == 2) {
      _tunerInput = input!;
      _tunerInputNeedsSync = false;
      log.info("Tuner input set to $input");
      _tunerSettingsController
          .add(TunerSettingsEvent(_tunerInput, _tunerRefFreq));
    } else {
      log.warning(
          "Tuner input: invalid value '${args.isEmpty ? '' : args[0]}'");
    }

    _sendResponse(client, 0);
  }

  /// `tr <hz>`: the host announcing the tuner's A reference frequency.
  ///
  /// Same boot-time push as [HMIProtocol.CMD_TUNER_INPUT]. The reference only
  /// accepts its 427..453 Hz menu range and answers `r 0` either way.
  void _handleTunerRefFreq(Socket client, List<String> args) {
    final freq = args.isEmpty ? null : int.tryParse(args[0]);

    if (freq != null && freq >= tunerRefFreqMin && freq <= tunerRefFreqMax) {
      _tunerRefFreq = freq;
      _tunerRefNeedsSync = false;
      log.info("Tuner reference frequency set to $freq Hz");
      _tunerSettingsController
          .add(TunerSettingsEvent(_tunerInput, _tunerRefFreq));
    } else {
      log.warning(
          "Tuner reference frequency: invalid value '${args.isEmpty ? '' : args[0]}'");
    }

    _sendResponse(client, 0);
  }

  void _handleSnapshots(Socket client, List<String> args) {
    // mod-ui never pushes the list; it only answers an `ssg` request. Kept so a
    // host that does push one is still understood.
    final window = _parseWindow(args.join(' '));
    if (window == null) {
      _sendResponse(client, -1);
      return;
    }

    final snapshots = <Snapshot>[];
    final tokens = window.tokens;
    for (var i = 0; i + 1 < tokens.length; i += 2) {
      final index = int.tryParse(tokens[i + 1]);
      if (index == null) break;
      snapshots.add(Snapshot(index, tokens[i]));
    }

    _snapshotsController.add(SnapshotsEvent(_currentSnapshotIndex, snapshots));
    _sendResponse(client, 0);
  }

  void _handleMenuItemChange(Socket client, List<String> args) {
    // `c <id> <value> [<id> <value>]…` — mod-ui's set_profile_values() packs eight
    // pairs into a single message, so walk all of them.
    final pairs = tokenizeHmi(args.join(' '));

    if (pairs.length < 2) {
      log.warning("Menu item change: missing arguments");
      _sendResponse(client, -1);
      return;
    }

    for (var i = 0; i + 1 < pairs.length; i += 2) {
      final menuId = int.tryParse(pairs[i]);
      if (menuId == null) break;

      final raw = pairs[i + 1];
      final value = raw.contains('.')
          ? (double.tryParse(raw) ?? 0.0)
          : (int.tryParse(raw) ?? 0);

      if (menuId == HMIProtocol.MENU_ID_TUNER_MUTE) {
        _tunerMute = value != 0;
      }

      _menuItemValues[menuId] = value;
      log.info("Menu item change: id=$menuId, value=$value");
      _menuItemController.add(MenuItemEvent(menuId, value));
    }

    _sendResponse(client, 0);
  }

  void _handleFileParamCurrent(Socket client, List<String> args) {
    // `fpc <instance> <paramuri> <path>` — the path is the only free field and
    // may contain spaces.
    final tokens = tokenizeHmi(args.join(' '));
    if (tokens.length < 3) {
      log.warning("File param current: missing arguments");
      _sendResponse(client, -1);
      return;
    }

    final instance = tokens[0];
    final paramUri = tokens[1];
    final path = tokens.sublist(2).join(' ');

    log.info(
        "File param current: instance=$instance, uri=$paramUri, path=$path");
    _fileParamController.add(FileParamEvent(instance, paramUri, path));
    _sendResponse(client, 0);
  }

  /// Write one null-terminated protocol line.
  ///
  /// mod-ui encodes/decodes the HMI stream as UTF-8 (`data.decode("utf-8")`
  /// and `msg.encode('utf-8')` in hmi.py) and the firmware passes the bytes
  /// through untouched, so free text (file paths in `fpc`/`fps`, snapshot
  /// names in `ssa`) must be UTF-8 on the wire, not Dart's UTF-16 code units.
  void _writeLine(Socket client, String message) {
    client.add(utf8.encode('$message\x00'));
    _logTx(message);
  }

  void _sendResponse(Socket client, int status, [String? data]) {
    final response = data != null
        ? '${HMIProtocol.CMD_RESPONSE} $status $data'
        : '${HMIProtocol.CMD_RESPONSE} $status';
    _writeLine(client, response);
  }

  /// Send a bare response with no `r <status>` prefix (`say`, error texts).
  void _sendRaw(Socket client, String message) {
    _writeLine(client, message);
  }

  /// Send a command to all connected clients
  void broadcast(String command) {
    for (final client in _clients) {
      client.add(utf8.encode('$command\x00'));
    }
    _logTx(command);
  }

  /// Set the current bank ID for pedalboard operations
  void setCurrentBank(int bankId) {
    _currentBankId = bankId;
    log.info("Current bank set to: $bankId");
  }

  /// Get the current bank ID
  int get currentBankId => _currentBankId;

  /// Ask mod-ui to load a pedalboard from a bank (`pb <bank id> <index>`).
  ///
  /// [pedalboardIndex] is the 0-based position in the bank (what the listings
  /// carry as [PedalboardEntry.position]).
  void loadPedalboard(int pedalboardIndex, {int? bankId}) {
    final effectiveBankId = bankId ?? _currentBankId;
    final command =
        '${HMIProtocol.CMD_PEDALBOARD_LOAD} $effectiveBankId $pedalboardIndex';
    log.info(
        "Requesting pedalboard load: bankId=$effectiveBankId, index=$pedalboardIndex");
    _send(command);
  }

  // ============ Bank management (bank contents) ============

  /// Create a user bank (`bn <title>`).
  ///
  /// Fails when the title is empty, already used, or reserved; mod-ui answers
  /// `-2` for duplicates. The new bank is appended, so refresh the `b` listing.
  Future<bool> createBank(String title) async {
    final clean = title.replaceAll('"', '').trim();
    if (clean.isEmpty) {
      log.warning('Refusing to create a bank with an empty title');
      return false;
    }
    log.info("Creating bank '$clean'");
    final reply = await _request('${HMIProtocol.CMD_BANK_NEW} $clean');
    if (!reply.ok) log.warning("Creating bank '$clean' failed: $reply");
    return reply.ok;
  }

  /// Delete a user bank (`bd <id>`). Its pedalboards remain in the All bank.
  Future<bool> deleteBank(int bankId) async {
    if (bankId < 0) return false;
    log.info('Deleting bank $bankId');
    final reply = await _request('${HMIProtocol.CMD_BANK_DELETE} $bankId');
    if (!reply.ok) log.warning('Deleting bank $bankId failed: $reply');
    return reply.ok;
  }

  /// Append pedalboards to [bankId] (`ba <bank> <source> <positions…>`).
  ///
  /// [positions] are 0-based positions in [sourceBankId] as reported by
  /// [listPedalboards] (the All bank is a valid source). The operation copies;
  /// remove from the source afterwards for a move.
  Future<bool> addPedalboardsToBank(
      int bankId, int sourceBankId, List<int> positions) async {
    final selected = positions.toSet().where((p) => p >= 0).toList()..sort();
    if (bankId < 0 || sourceBankId < 0 || selected.isEmpty) {
      log.warning('Refusing to add pedalboards: bank=$bankId '
          'source=$sourceBankId positions=$positions');
      return false;
    }

    log.info('Adding ${selected.length} pedalboard(s) from bank $sourceBankId '
        'to bank $bankId');
    final reply = await _request('${HMIProtocol.CMD_ADD_PBS_TO_BANK} '
        '$bankId $sourceBankId ${selected.join(' ')}');
    if (!reply.ok) log.warning('Adding pedalboards failed: $reply');
    return reply.ok;
  }

  /// Append the pedalboards of whole [bankIds] to [bankId]
  /// (`ba <bank> -1 <bank ids…>`). Sources are not modified.
  Future<bool> mergeBanksIntoBank(int bankId, List<int> bankIds) async {
    final selected = bankIds.toSet().where((b) => b >= 0).toList()..sort();
    if (bankId < 0 || selected.isEmpty) {
      log.warning(
          'Refusing to merge banks: destination=$bankId sources=$bankIds');
      return false;
    }

    log.info('Merging ${selected.length} bank(s) into bank $bankId');
    final reply = await _request('${HMIProtocol.CMD_ADD_PBS_TO_BANK} '
        '$bankId -1 ${selected.join(' ')}');
    if (!reply.ok) log.warning('Merging banks failed: $reply');
    return reply.ok;
  }

  /// Remove the pedalboard at 0-based [position] from [bankId] (`pbd`).
  ///
  /// This only removes the bank membership; the bundle stays in the All bank.
  Future<bool> removePedalboardFromBank(int bankId, int position) async {
    if (bankId < 0 || position < 0) return false;
    log.info('Removing pedalboard $position from bank $bankId');
    final reply = await _request(
        '${HMIProtocol.CMD_PEDALBOARD_DELETE} $bankId $position');
    if (!reply.ok) {
      log.warning(
          'Removing pedalboard $position from bank $bankId failed: $reply');
    }
    return reply.ok;
  }

  /// Move the pedalboard at [from] to [to] inside [bankId] (`br`).
  ///
  /// Both are 0-based positions. Note that mod-ui currently does not persist
  /// this on its own (it updates its in-memory bank list only); the next bank
  /// operation that saves `banks.json` writes the new order.
  Future<bool> reorderPedalboardInBank(int bankId, int from, int to) async {
    if (bankId < 0 || from < 0 || to < 0 || from == to) return false;
    log.info('Moving pedalboard $from -> $to in bank $bankId');
    final reply = await _request(
        '${HMIProtocol.CMD_REORDER_PBS_IN_BANK} $bankId $from $to');
    if (!reply.ok)
      log.warning('Reordering pedalboards in bank $bankId failed: $reply');
    return reply.ok;
  }

  /// Set a plugin parameter value (`cps <instance> <port symbol> <value>`)
  void setParameter(String instance, String portSymbol, double value) {
    final command =
        '${HMIProtocol.CMD_CONTROL_PARAM_SET} $instance $portSymbol $value';
    log.info("Setting parameter: $instance/$portSymbol = $value");
    _send(command);
  }

  /// Set a plugin file parameter value (`fps <instance> <uri> <path>`)
  void setFileParameter(String instance, String paramUri, String path) {
    final command =
        '${HMIProtocol.CMD_FILE_PARAM_SET} $instance $paramUri $path';
    log.info("Setting file parameter: $instance/$paramUri = $path");
    _send(command);
  }

  /// Save the current pedalboard (`ps`).
  ///
  /// The returned future completes when mod-ui has written the bundle and
  /// answered, which is the point at which the on-disk TTL can be re-read (see
  /// `Pedalboard.invalidate()`); `false` means it was not saved (no host,
  /// timeout, or a host-side failure).
  Future<bool> savePedalboard() async {
    log.info("Saving pedalboard");
    final reply = await _request(HMIProtocol.CMD_PEDALBOARD_SAVE);
    if (!reply.ok) log.warning("Pedalboard save failed: $reply");
    return reply.ok;
  }

  /// Save the current pedalboard under a new [title] (`psa <title>`).
  ///
  /// Fails when the title is already used (mod-ui returns `-2`) or when no host
  /// is connected.
  Future<bool> savePedalboardAs(String title) async {
    final clean = title.replaceAll('"', '').trim();
    if (clean.isEmpty) {
      log.warning("Refusing to save the pedalboard with an empty title");
      return false;
    }
    log.info("Saving pedalboard as '$clean'");
    final reply =
        await _request('${HMIProtocol.CMD_PEDALBOARD_SAVE_AS} $clean');
    if (!reply.ok) log.warning("Pedalboard save-as failed: $reply");
    return reply.ok;
  }

  /// Turn the tuner on (`tn`): mod-ui adds its tuner plugin and starts
  /// streaming `ts`; the state is re-applied after a reconnect.
  ///
  /// Returns false when the host refused or could not add the tuner (usually
  /// the gxtuner plugin missing); no `ts` will arrive in that case.
  Future<bool> tunerOn() async {
    _tunerWanted = true;
    _tunerNeedsOff = false;
    log.info("Turning tuner on");
    final reply = await _request(HMIProtocol.CMD_TUNER_ON);
    if (!reply.ok) {
      log.warning("Tuner could not be started: $reply "
          '(is the gxtuner plugin installed? check `lv2ls | grep gxtuner`)');
    }
    return reply.ok;
  }

  /// Turn the tuner off (`tf`). If the command cannot be delivered it is
  /// replayed on the next connection, because leaving the host tuner active
  /// would keep streaming `ts` and, with the tuner-mute setting on, keep the
  /// audio outputs muted.
  void tunerOff() {
    _tunerWanted = false;
    log.info("Turning tuner off");
    if (!_send(HMIProtocol.CMD_TUNER_OFF)) {
      _tunerNeedsOff = true;
    }
  }

  /// Set the tuner input port (`ti`, 1 or 2).
  ///
  /// mod-ui rejects anything else (`hmi_tuner_input`), and the reference
  /// firmware only ever sends 1 or 2. A change made while no host is
  /// connected is replayed on the next connection.
  void setTunerInput(int port) {
    if (port != 1 && port != 2) {
      log.warning("Refusing to set tuner input to $port (must be 1 or 2)");
      return;
    }
    _tunerInput = port;
    log.info("Setting tuner input to port $port");
    _tunerInputNeedsSync = !_send('${HMIProtocol.CMD_TUNER_INPUT} $port');
  }

  /// Set the tuner reference frequency (`tr`, 427..453 Hz, default 440).
  void setTunerRefFreq(int freq) {
    if (freq < tunerRefFreqMin || freq > tunerRefFreqMax) {
      log.warning("Refusing to set tuner reference frequency to $freq Hz "
          "(outside $tunerRefFreqMin..$tunerRefFreqMax)");
      return;
    }
    _tunerRefFreq = freq;
    log.info("Setting tuner reference frequency to $freq Hz");
    _tunerRefNeedsSync = !_send('${HMIProtocol.CMD_TUNER_REF_FREQ} $freq');
  }

  /// Enable/disable muting the outputs while tuning (`c 2`, MENU_ID_TUNER_MUTE).
  ///
  /// The host applies the mute immediately, so it is only meaningful while the
  /// tuner is on; `tf` unmutes again. The preference is persisted by mod-ui.
  void setTunerMute(bool mute) {
    _tunerMute = mute;
    log.info("Setting tuner mute to $mute");
    _tunerMuteNeedsSync = !_send(
        '${HMIProtocol.CMD_MENU_ITEM_CHANGE} ${HMIProtocol.MENU_ID_TUNER_MUTE} ${mute ? 1 : 0}');
  }

  // ============ Snapshot Commands ============

  /// Load a snapshot by index
  void loadSnapshot(int index) {
    log.info("Loading snapshot $index");
    _currentSnapshotIndex = index;
    _send('${HMIProtocol.CMD_SNAPSHOTS_LOAD} $index');
  }

  /// Store the current state into the *current* snapshot (`sss` takes no index;
  /// mod-ui saves into `current_pedalboard_snapshot_id`).
  void saveSnapshot() {
    log.info("Saving current snapshot");
    _send(HMIProtocol.CMD_SNAPSHOTS_SAVE);
  }

  /// Save the current state as a new named snapshot
  void saveSnapshotAs(String name) {
    log.info("Saving snapshot as '$name'");
    _send('${HMIProtocol.CMD_SNAPSHOT_SAVE_AS} $name');
  }

  /// Delete a snapshot
  void deleteSnapshot(int index) {
    log.info("Deleting snapshot $index");
    _send('${HMIProtocol.CMD_SNAPSHOT_DELETE} $index');
  }

  // ============ Menu Item Commands ============

  /// Set a menu item value (tempo, bypass, MIDI settings, etc.)
  ///
  /// `c` is typed `[int, int]` on the host: a value sent as `120.0` is rejected
  /// as a bad argument, so doubles are rounded here.
  bool setMenuItem(int menuId, dynamic value) {
    final intValue = value is double ? value.round() : (value as num).toInt();
    log.info("Setting menu item $menuId to $intValue");
    return _send('${HMIProtocol.CMD_MENU_ITEM_CHANGE} $menuId $intValue');
  }

  /// Announces a menu item we just changed ourselves.
  ///
  /// mod-ui does not echo a tempo/BPM-bar/play change that came from the HMI
  /// (`hmi_menu_set_tempo_bpm` passes `sendHMI=False`), so without this the
  /// screens that mirror the host state — the pedalboard BPM chip, the
  /// transport page — would keep showing the previous value until something
  /// else pushed one.
  void _announceMenuItem(int menuId, int value) {
    _menuItemValues[menuId] = value;
    if (_menuItemController.isClosed) return;
    _menuItemController.add(MenuItemEvent(menuId, value));
  }

  /// Set tempo BPM
  void setTempo(double bpm) {
    final value = bpm.round();
    if (setMenuItem(HMIProtocol.MENU_ID_TEMPO, bpm)) {
      _announceMenuItem(HMIProtocol.MENU_ID_TEMPO, value);
    }
  }

  /// Set beats per bar
  void setBeatsPerBar(int beats) {
    if (setMenuItem(HMIProtocol.MENU_ID_BEATS_PER_BAR, beats)) {
      _announceMenuItem(HMIProtocol.MENU_ID_BEATS_PER_BAR, beats);
    }
  }

  /// Set play status (0=stopped, 1=playing)
  void setPlayStatus(bool playing) {
    final value = playing ? 1 : 0;
    if (setMenuItem(HMIProtocol.MENU_ID_PLAY_STATUS, value)) {
      _announceMenuItem(HMIProtocol.MENU_ID_PLAY_STATUS, value);
    }
  }

  /// Bypass both channels (menu items 11 and 12 are per-channel true bypass;
  /// item 3 is only the *mode* of the hardware footswitch, not a bypass toggle).
  void setMasterBypass(bool bypassed) {
    setMenuItem(HMIProtocol.MENU_ID_BYPASS1, bypassed ? 1 : 0);
    setMenuItem(HMIProtocol.MENU_ID_BYPASS2, bypassed ? 1 : 0);
  }

  /// Set bypass for channel 1 (0=off, 1=on)
  void setBypass1(bool bypassed) {
    setMenuItem(HMIProtocol.MENU_ID_BYPASS1, bypassed ? 1 : 0);
  }

  /// Set bypass for channel 2 (0=off, 1=on)
  void setBypass2(bool bypassed) {
    setMenuItem(HMIProtocol.MENU_ID_BYPASS2, bypassed ? 1 : 0);
  }

  /// Set MIDI clock source (0=internal, 1=MIDI, 2=Ableton Link)
  void setMidiClockSource(int source) {
    if (setMenuItem(HMIProtocol.MENU_ID_MIDI_CLK_SOURCE, source)) {
      _announceMenuItem(HMIProtocol.MENU_ID_MIDI_CLK_SOURCE, source);
    }
  }

  /// Set MIDI clock send (0=off, 1=on)
  void setMidiClockSend(bool send) {
    final value = send ? 1 : 0;
    if (setMenuItem(HMIProtocol.MENU_ID_MIDI_CLK_SEND, value)) {
      _announceMenuItem(HMIProtocol.MENU_ID_MIDI_CLK_SEND, value);
    }
  }

  /// Set the snapshot program-change channel (0 = off, 1-16).
  void setSnapshotPrgCh(int channel) {
    if (setMenuItem(HMIProtocol.MENU_ID_SNAPSHOT_PRGCHGE, channel)) {
      _announceMenuItem(HMIProtocol.MENU_ID_SNAPSHOT_PRGCHGE, channel);
    }
  }

  /// Set the pedalboard program-change channel (0 = off, 1-16).
  void setPedalboardPrgCh(int channel) {
    if (setMenuItem(HMIProtocol.MENU_ID_PB_PRGCHNGE, channel)) {
      _announceMenuItem(HMIProtocol.MENU_ID_PB_PRGCHNGE, channel);
    }
  }

  // ============ Profile Commands ============

  /// Store current settings to a profile (1..4)
  void storeProfile(int index) {
    log.info("Storing profile $index");
    _send('${HMIProtocol.CMD_PROFILE_STORE} $index');
  }

  /// Load a profile (1..4)
  void loadProfile(int index) {
    log.info("Loading profile $index");
    _send('${HMIProtocol.CMD_PROFILE_LOAD} $index');
  }

  void dispose() {
    _disposed = true;
    _pendingTimer?.cancel();
    _connectionHintTimer?.cancel();
    _bankListController.close();
    _pedalboardChangeController.close();
    _pedalboardLoadController.close();
    _pedalboardListController.close();
    _initialStateController.close();
    _bootController.close();
    _tunerController.close();
    _tunerSettingsController.close();
    _snapshotsController.close();
    _menuItemController.close();
    _fileParamController.close();
    _pedalboardClearController.close();
    _connectController.close();
    for (final client in _clients) {
      client.close();
    }
    for (final socket in _serverSockets) {
      socket.close();
    }
    _serverSockets.clear();
    _serverSocket = null;
  }
}

class _Window {
  final int count;
  final int start;
  final int end;
  final List<String> tokens;

  _Window(this.count, this.start, this.end, this.tokens);
}

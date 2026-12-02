import 'dart:async';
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

/// Event emitted when a bank change command is received
class BankChangeEvent {
  final int bankId;
  BankChangeEvent(this.bankId);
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
  final int index;
  final String title;
  final int flags;
  PedalboardEntry(this.index, this.title, this.flags);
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
  InitialStateEvent(this.bankId, this.pedalboardIndex, this.count, this.pedalboards);
}

/// The `boot` message: display brightness, quick-bypass mode, tuner mute,
/// current profile index and (optionally) master volume state.
class BootEvent {
  final int brightness;
  final int quickBypassMode;
  final bool tunerMute;
  final int profileIndex;
  BootEvent(this.brightness, this.quickBypassMode, this.tunerMute, this.profileIndex);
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

/// A command mod-ui has to answer with `r <status> [data]`.
class _PendingRequest {
  final String command;
  final int props;
  final int index;
  final int bank;

  _PendingRequest(this.command, {this.props = 0, this.index = 0, this.bank = 0});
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

  /// Last snapshot list handed to the UI (kept across `sn` notifications).
  List<Snapshot> _snapshots = [];

  /// Window accumulation for the paged listings.
  final Map<int, Snapshot> _snapshotAcc = {};
  final Map<int, BankEntry> _bankAcc = {};
  final Map<int, PedalboardEntry> _pedalboardAcc = {};
  int _pedalboardAccBank = 0;

  // Stream controllers for events
  final _bankChangeController = StreamController<BankChangeEvent>.broadcast();
  final _pedalboardChangeController = StreamController<PedalboardChangeEvent>.broadcast();
  final _pedalboardLoadController = StreamController<PedalboardLoadEvent>.broadcast();
  final _pedalboardListController = StreamController<PedalboardListEvent>.broadcast();
  final _initialStateController = StreamController<InitialStateEvent>.broadcast();
  final _bankListController = StreamController<BankListEvent>.broadcast();
  final _bootController = StreamController<BootEvent>.broadcast();
  final _tunerController = StreamController<TunerEvent>.broadcast();
  final _snapshotsController = StreamController<SnapshotsEvent>.broadcast();
  final _menuItemController = StreamController<MenuItemEvent>.broadcast();
  final _fileParamController = StreamController<FileParamEvent>.broadcast();
  final _pedalboardClearController = StreamController<void>.broadcast();
  final _pedalboardReloadController = StreamController<void>.broadcast();
  final _connectController = StreamController<void>.broadcast();

  /// Stream of bank change events
  Stream<BankChangeEvent> get onBankChange => _bankChangeController.stream;

  /// Stream of bank listings (response to [getBanks])
  Stream<BankListEvent> get onBankList => _bankListController.stream;

  /// Stream of pedalboard change events
  Stream<PedalboardChangeEvent> get onPedalboardChange => _pedalboardChangeController.stream;

  /// Stream of pedalboard load events
  Stream<PedalboardLoadEvent> get onPedalboardLoad => _pedalboardLoadController.stream;

  /// Stream of pedalboard listings (response to [getPedalboards])
  Stream<PedalboardListEvent> get onPedalboardList => _pedalboardListController.stream;

  /// Stream of initial-state notifications
  Stream<InitialStateEvent> get onInitialState => _initialStateController.stream;

  /// Stream of boot notifications
  Stream<BootEvent> get onBoot => _bootController.stream;

  /// Stream of pedalboard list reload events
  Stream<void> get onPedalboardReload => _pedalboardReloadController.stream;

  /// Stream of tuner events
  Stream<TunerEvent> get onTuner => _tunerController.stream;

  /// Stream of snapshots events
  Stream<SnapshotsEvent> get onSnapshots => _snapshotsController.stream;

  /// Stream of menu item events
  Stream<MenuItemEvent> get onMenuItem => _menuItemController.stream;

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

  HMIServer.init({int port = 9898}) {
    ServerSocket.bind(InternetAddress.anyIPv4, port).then((value) {
      serverSocket = value;
      log.info("Server is running at <${serverSocket.address.toString()}:${serverSocket.port}>");
      serverSocket.listen(
        (client) {
          handleNewClient(client);
        },
        onDone: () {
          serverSocket.close();
          log.info("Server closed.");
        },
      );
    });
  }

  void handleNewClient(Socket client) {
    final clientAddress = "${client.remoteAddress}:${client.remotePort}";
    log.info("<$clientAddress> connected.");
    _clients.add(client);
    _buffers[client] = [];
    // anything queued before the (re)connect is stale
    _clearPending();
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

      final message = String.fromCharCodes(messageBytes).trim();
      if (message.isNotEmpty) {
        _handleMessage(client, message);
      }
    }
  }

  void _handleMessage(Socket client, String message) {
    log.info("Received: $message");

    final parts = message.split(' ');
    if (parts.isEmpty) return;

    final command = parts[0];
    final args = parts.sublist(1);

    switch (command) {
      case HMIProtocol.CMD_RESPONSE:
        _handleResponse(args);
        break;

      case HMIProtocol.CMD_PING:
        _sendResponse(client, 0);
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

      case HMIProtocol.CMD_BANK_CHANGE:
        _handleBankChange(client, args);
        break;

      case HMIProtocol.CMD_PEDALBOARD_CHANGE:
        _handlePedalboardChange(client, args);
        break;

      case HMIProtocol.CMD_PEDALBOARD_RELOAD_LIST:
        log.info("Pedalboard list reload requested");
        _pedalboardReloadController.add(null);
        _sendResponse(client, 0);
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
        log.warning("Unknown command: $command");
        _sendResponse(client, -1);
    }
  }

  // ============ Outgoing command plumbing ============

  /// Send a command and remember that mod-ui owes us exactly one `r` reply.
  void _send(String command) {
    if (_clients.isEmpty) {
      log.fine("Not connected, dropping: $command");
      return;
    }
    _pending.add(_PendingRequest(command.split(' ').first));
    _armPendingTimeout();
    broadcast(command);
  }

  /// Send a command that carries list context, used when its reply arrives.
  ///
  /// `ssg <props> <snapshot id>`, `p <props> <pedalboard index> <bank id>`,
  /// `b <dir up> <bank id>` — all of them page 9 entries at a time.
  void _sendListRequest(_PendingRequest request) {
    final parts = [request.command];

    if (request.command == HMIProtocol.CMD_SNAPSHOTS) {
      parts.add('${request.props}');
      parts.add('${request.index}');
    } else if (request.command == HMIProtocol.CMD_PEDALBOARDS) {
      parts.add('${request.props}');
      parts.add('${request.index}');
      parts.add('${request.bank}');
    } else if (request.command == HMIProtocol.CMD_BANKS) {
      parts.add('${request.props}');
      parts.add('${request.index}');
    }

    if (_clients.isEmpty) {
      log.fine("Not connected, dropping: ${parts.join(' ')}");
      return;
    }
    _pending.add(request);
    _armPendingTimeout();
    broadcast(parts.join(' '));
  }

  void _armPendingTimeout() {
    _pendingTimer?.cancel();
    _pendingTimer = Timer(const Duration(seconds: 8), () {
      if (_pending.isEmpty) return;
      log.warning("No HMI reply for ${_pending.first.command}, dropping ${_pending.length} pending request(s)");
      _clearPending();
    });
  }

  void _clearPending() {
    _pendingTimer?.cancel();
    _pendingTimer = null;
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

    if (status < 0) {
      log.warning("${request.command} failed with status $status");
      return;
    }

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
        if (data.isNotEmpty) log.fine("Response data for ${request.command}: $data");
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

    _snapshots = _snapshotAcc.values.toList()..sort((a, b) => a.index.compareTo(b.index));
    _snapshotsController.add(SnapshotsEvent(_currentSnapshotIndex, _snapshots));
  }

  /// Fetch the bank list. `b` has no "initial" flag: dir_up=1 from bank 0 gives
  /// the first window.
  void getBanks() {
    _bankAcc.clear();
    _sendListRequest(_PendingRequest(HMIProtocol.CMD_BANKS, props: 1, index: 0));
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
          props: HMIProtocol.FLAG_PAGINATION_PAGE_UP, index: window.end - 1));
      return;
    }

    final banks = _bankAcc.values.toList()..sort((a, b) => a.id.compareTo(b.id));
    _bankListController.add(BankListEvent(banks));
  }

  /// Fetch the pedalboard list of [bankId] (mod-ui's own indexing).
  void getPedalboards(int bankId) {
    _currentBankId = bankId;
    _pedalboardAcc.clear();
    _pedalboardAccBank = bankId;
    _sendListRequest(_PendingRequest(HMIProtocol.CMD_PEDALBOARDS,
        props: HMIProtocol.FLAG_PAGINATION_INITIAL_REQ, index: 0, bank: bankId));
  }

  void _onPedalboardsResponse(String data) {
    final window = _parseWindow(data);

    if (window == null) {
      _pedalboardListController.add(PedalboardListEvent(_pedalboardAccBank, []));
      return;
    }

    final tokens = window.tokens;
    final entries = window.end - window.start;
    final factory = tokens.length == entries * 3;

    if (factory) {
      for (var i = 0; i + 2 < tokens.length; i += 3) {
        final index = int.tryParse(tokens[i]);
        final flags = int.tryParse(tokens[i + 1]);
        if (index == null || flags == null) break;
        _pedalboardAcc[index] = PedalboardEntry(index, tokens[i + 2], flags);
      }
    } else {
      for (var i = 0; i + 1 < tokens.length; i += 2) {
        final index = int.tryParse(tokens[i + 1]);
        if (index == null) break;
        _pedalboardAcc[index] = PedalboardEntry(index, tokens[i], 0);
      }
    }

    if (window.end < window.count && window.end > window.start) {
      _sendListRequest(_PendingRequest(HMIProtocol.CMD_PEDALBOARDS,
          props: HMIProtocol.FLAG_PAGINATION_PAGE_UP,
          index: window.end - 1,
          bank: _pedalboardAccBank));
      return;
    }

    final pedalboards = _pedalboardAcc.values.toList()..sort((a, b) => a.index.compareTo(b.index));
    _pedalboardListController.add(PedalboardListEvent(_pedalboardAccBank, pedalboards));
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

    if (factory) {
      final tail = rest.sublist(2);
      for (var i = 0; i + 2 < tail.length; i += 3) {
        final index = int.tryParse(tail[i]);
        final flags = int.tryParse(tail[i + 1]);
        if (index == null || flags == null) break;
        pedalboards.add(PedalboardEntry(index, tail[i + 2], flags));
      }
    } else {
      final tail = rest.isNotEmpty ? rest.sublist(1) : <String>[];
      for (var i = 0; i + 1 < tail.length; i += 2) {
        final index = int.tryParse(tail[i + 1]);
        if (index == null) break;
        pedalboards.add(PedalboardEntry(index, tail[i], 0));
      }
    }

    log.info("Initial state: bank=$bankId current=$current count=$count");
    _initialStateController.add(InitialStateEvent(bankId, current, count, pedalboards));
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
    _bootController.add(BootEvent(brightness, quickBypassMode, tunerMute, profileIndex));
  }

  void _handleBankChange(Socket client, List<String> args) {
    final tokens = tokenizeHmi(args.join(' '));
    final bankId = tokens.isEmpty ? null : int.tryParse(tokens[0]);

    if (bankId == null) {
      log.warning("Bank change: invalid arguments '$args'");
      _sendResponse(client, -1);
      return;
    }

    log.info("Bank change to: $bankId");
    _currentBankId = bankId;
    _bankChangeController.add(BankChangeEvent(bankId));
    _sendResponse(client, 0);
  }

  void _handlePedalboardChange(Socket client, List<String> args) {
    final index = args.isEmpty ? null : int.tryParse(args[0]);

    if (index == null) {
      log.warning("Pedalboard change: invalid index '${args.isEmpty ? '' : args[0]}'");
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
      log.info("Snapshot name set: index=$index name=${tokens.length > 1 ? tokens[1] : ''}");
      _snapshotsController.add(SnapshotsEvent(_currentSnapshotIndex, _snapshots));
    }

    _sendResponse(client, 0);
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
      final value = raw.contains('.') ? (double.tryParse(raw) ?? 0.0) : (int.tryParse(raw) ?? 0);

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

    log.info("File param current: instance=$instance, uri=$paramUri, path=$path");
    _fileParamController.add(FileParamEvent(instance, paramUri, path));
    _sendResponse(client, 0);
  }

  void _sendResponse(Socket client, int status, [String? data]) {
    final response = data != null
        ? "${HMIProtocol.CMD_RESPONSE} $status $data\x00"
        : "${HMIProtocol.CMD_RESPONSE} $status\x00";
    client.add(response.codeUnits);
    log.fine("Sent: $response");
  }

  /// Send a command to all connected clients
  void broadcast(String command) {
    final message = "$command\x00";
    for (final client in _clients) {
      client.add(message.codeUnits);
    }
    log.fine("Broadcast: $command");
  }

  /// Set the current bank ID for pedalboard operations
  void setCurrentBank(int bankId) {
    _currentBankId = bankId;
    log.info("Current bank set to: $bankId");
  }

  /// Get the current bank ID
  int get currentBankId => _currentBankId;

  /// Ask mod-ui to load a pedalboard from a bank (`pb <bank id> <index>`).
  void loadPedalboard(int pedalboardIndex, {int? bankId}) {
    final effectiveBankId = bankId ?? _currentBankId;
    final command = '${HMIProtocol.CMD_PEDALBOARD_LOAD} $effectiveBankId $pedalboardIndex';
    log.info("Requesting pedalboard load: bankId=$effectiveBankId, index=$pedalboardIndex");
    _send(command);
  }

  /// Set a plugin parameter value (`cps <instance> <port symbol> <value>`)
  void setParameter(String instance, String portSymbol, double value) {
    final command = '${HMIProtocol.CMD_CONTROL_PARAM_SET} $instance $portSymbol $value';
    log.info("Setting parameter: $instance/$portSymbol = $value");
    _send(command);
  }

  /// Set a plugin file parameter value (`fps <instance> <uri> <path>`)
  void setFileParameter(String instance, String paramUri, String path) {
    final command = '${HMIProtocol.CMD_FILE_PARAM_SET} $instance $paramUri $path';
    log.info("Setting file parameter: $instance/$paramUri = $path");
    _send(command);
  }

  /// Save the current pedalboard
  void savePedalboard() {
    log.info("Saving pedalboard");
    _send(HMIProtocol.CMD_PEDALBOARD_SAVE);
  }

  /// Turn the tuner on
  void tunerOn() {
    log.info("Turning tuner on");
    _send(HMIProtocol.CMD_TUNER_ON);
  }

  /// Turn the tuner off
  void tunerOff() {
    log.info("Turning tuner off");
    _send(HMIProtocol.CMD_TUNER_OFF);
  }

  /// Set the tuner input port (1 or 2)
  void setTunerInput(int port) {
    log.info("Setting tuner input to port $port");
    _send('${HMIProtocol.CMD_TUNER_INPUT} $port');
  }

  /// Set the tuner reference frequency (default 440Hz)
  void setTunerRefFreq(int freq) {
    log.info("Setting tuner reference frequency to $freq Hz");
    _send('${HMIProtocol.CMD_TUNER_REF_FREQ} $freq');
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
  void setMenuItem(int menuId, dynamic value) {
    final intValue = value is double ? value.round() : (value as num).toInt();
    log.info("Setting menu item $menuId to $intValue");
    _send('${HMIProtocol.CMD_MENU_ITEM_CHANGE} $menuId $intValue');
  }

  /// Set tempo BPM
  void setTempo(double bpm) {
    setMenuItem(HMIProtocol.MENU_ID_TEMPO, bpm);
  }

  /// Set beats per bar
  void setBeatsPerBar(int beats) {
    setMenuItem(HMIProtocol.MENU_ID_BEATS_PER_BAR, beats);
  }

  /// Set play status (0=stopped, 1=playing)
  void setPlayStatus(bool playing) {
    setMenuItem(HMIProtocol.MENU_ID_PLAY_STATUS, playing ? 1 : 0);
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
    setMenuItem(HMIProtocol.MENU_ID_MIDI_CLK_SOURCE, source);
  }

  /// Set MIDI clock send (0=off, 1=on)
  void setMidiClockSend(bool send) {
    setMenuItem(HMIProtocol.MENU_ID_MIDI_CLK_SEND, send ? 1 : 0);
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
    _pendingTimer?.cancel();
    _bankChangeController.close();
    _bankListController.close();
    _pedalboardChangeController.close();
    _pedalboardLoadController.close();
    _pedalboardListController.close();
    _initialStateController.close();
    _bootController.close();
    _tunerController.close();
    _snapshotsController.close();
    _menuItemController.close();
    _fileParamController.close();
    _pedalboardClearController.close();
    _pedalboardReloadController.close();
    _connectController.close();
    for (final client in _clients) {
      client.close();
    }
    serverSocket.close();
  }
}

class _Window {
  final int count;
  final int start;
  final int end;
  final List<String> tokens;

  _Window(this.count, this.start, this.end, this.tokens);
}

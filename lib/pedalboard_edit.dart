import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/pedal.dart';
import 'package:stom_pi_hmi/pedalboard_graph.dart';

final _log = Logger('PedalboardEdit');

/// A plugin instance in a board being edited.
///
/// This is the mutable counterpart of [Pedal]: it carries what the editor and
/// the transport need (instance name, plugin URI, canvas position, user label,
/// enabled state), not the parsed port values.
class DraftPlugin {
  final String instance;
  final String uri;

  /// `pedal:instanceNumber` when loaded from disk; new plugins get theirs from
  /// the host on save.
  final int? number;

  double x;
  double y;
  String? label;
  bool enabled;

  DraftPlugin({
    required this.instance,
    required this.uri,
    this.number,
    this.x = 0.0,
    this.y = 0.0,
    this.label,
    this.enabled = true,
  });

  factory DraftPlugin.fromPedal(Pedal pedal) => DraftPlugin(
        instance: pedal.instanceName,
        uri: pedal.pluginUri,
        number: pedal.instanceNumber,
        x: pedal.canvasX,
        y: pedal.canvasY,
        label: pedal.instanceLabel,
        enabled: pedal.enabled,
      );

  DraftPlugin copy() => DraftPlugin(
        instance: instance,
        uri: uri,
        number: number,
        x: x,
        y: y,
        label: label,
        enabled: enabled,
      );

  @override
  String toString() =>
      'DraftPlugin($instance: $uri at $x,$y${label == null ? '' : ' "$label"'})';
}

/// One operation performed on a [PedalboardEditSession].
///
/// The list of changes is what a transport replays to mod-ui, in order. They
/// are transport-agnostic: a future HMI command set and the web UI's HTTP /
/// websocket API can both be driven from the same log.
sealed class PedalboardChange {
  const PedalboardChange();

  /// Human-readable form for logs.
  String get summary;
}

final class AddPluginChange extends PedalboardChange {
  final String instance;
  final String uri;
  final double x;
  final double y;
  final String? label;

  const AddPluginChange({
    required this.instance,
    required this.uri,
    required this.x,
    required this.y,
    this.label,
  });

  @override
  String get summary => 'add $instance ($uri) at $x,$y';
}

final class RemovePluginChange extends PedalboardChange {
  final String instance;

  const RemovePluginChange(this.instance);

  @override
  String get summary => 'remove $instance';
}

final class ConnectChange extends PedalboardChange {
  final PortRef from;
  final PortRef to;

  const ConnectChange(this.from, this.to);

  @override
  String get summary => 'connect ${from.id} -> ${to.id}';
}

final class DisconnectChange extends PedalboardChange {
  final PortRef from;
  final PortRef to;

  const DisconnectChange(this.from, this.to);

  @override
  String get summary => 'disconnect ${from.id} -> ${to.id}';
}

final class PositionChange extends PedalboardChange {
  final String instance;
  final double x;
  final double y;

  const PositionChange(this.instance, this.x, this.y);

  @override
  String get summary => 'move $instance to $x,$y';
}

final class LabelChange extends PedalboardChange {
  final String instance;
  final String? label;

  const LabelChange(this.instance, this.label);

  @override
  String get summary => 'label $instance = ${label ?? '(default)'}';
}

final class EnabledChange extends PedalboardChange {
  final String instance;
  final bool enabled;

  const EnabledChange(this.instance, this.enabled);

  @override
  String get summary => '${enabled ? 'enable' : 'bypass'} $instance';
}

/// A mutable copy of a pedalboard with validated operations and a change log.
///
/// This is the model half of pedalboard editing; it performs no I/O. A UI edits
/// a session and a transport (added with the wire work) replays [changes] to
/// mod-ui. [revert] restores the last [markSaved] state; after a successful
/// save, call `Pedalboard.invalidate()` and rebuild the session from the disk
/// so it reflects what mod-ui wrote.
class PedalboardEditSession {
  final String title;

  final List<DraftPlugin> _plugins = [];
  final List<PedalConnection> _connections = [];
  final List<PedalboardChange> _changes = [];

  List<DraftPlugin> _savedPlugins = const [];
  List<PedalConnection> _savedConnections = const [];

  PedalboardEditSession({
    required this.title,
    Iterable<DraftPlugin> plugins = const [],
    Iterable<PedalConnection> connections = const [],
  }) {
    for (final plugin in plugins) {
      if (_loadablePattern.hasMatch(plugin.instance) &&
          plugin.instance != reservedInstance) {
        _plugins.add(plugin.copy());
      } else {
        _log.warning('Ignoring plugin with invalid instance name: ${plugin.instance}');
      }
    }
    for (final connection in connections) {
      if (!_connections.contains(connection)) _connections.add(connection);
    }
    _snapshot();
  }

  /// Build a session from an already parsed board.
  factory PedalboardEditSession.fromGraph({
    required String title,
    required PedalboardGraph graph,
  }) =>
      PedalboardEditSession(
        title: title,
        plugins: graph.pedals.map(DraftPlugin.fromPedal),
        connections: graph.connections,
      );

  /// Instance names become part of `/graph/<instance>/<port>` and the TTL, so
  /// new ones are kept to what mod-ui's editor generates (`[A-Za-z0-9_]`, not
  /// starting with a digit); `pedalboard` is the reserved instance mod-ui uses
  /// for the board itself.
  static final RegExp _instancePattern = RegExp(r'^[A-Za-z0-9_]+$');
  static final RegExp _leadingDigit = RegExp(r'^[0-9]');

  /// What an existing board may contain: be more lenient than [isValidInstanceName]
  /// so an unusual but parseable name is not silently dropped from the editor.
  static final RegExp _loadablePattern = RegExp(r'^[^\s"<>/]+$');

  static const String reservedInstance = 'pedalboard';

  static bool isValidInstanceName(String name) =>
      _instancePattern.hasMatch(name) &&
      !_leadingDigit.hasMatch(name) &&
      name != reservedInstance;

  List<DraftPlugin> get plugins => List.unmodifiable(_plugins);
  List<PedalConnection> get connections => List.unmodifiable(_connections);
  List<PedalboardChange> get changes => List.unmodifiable(_changes);

  bool get isDirty => _changes.isNotEmpty;
  int get changeCount => _changes.length;

  DraftPlugin? pluginByInstance(String instance) {
    for (final plugin in _plugins) {
      if (plugin.instance == instance) return plugin;
    }
    return null;
  }

  bool hasPlugin(String instance) => pluginByInstance(instance) != null;

  /// Pick a unique, valid instance name for [uri].
  ///
  /// Uses [preferred] when given (a plugin card label, say), otherwise the last
  /// path/fragment segment of the plugin URI.
  String suggestInstanceName(String uri, {String? preferred}) {
    var base = preferred?.trim() ?? '';
    if (base.isEmpty) {
      // Take the last URI component that has an alphanumeric character, the
      // same way the web UI's `generateInstance` does.
      base = uri;
      while (true) {
        var cut = -1;
        for (final separator in const ['/', '?', '#', ':']) {
          final index = base.lastIndexOf(separator);
          if (index > cut) cut = index;
        }
        if (cut < 0) break;
        final tail = base.substring(cut + 1);
        if (RegExp(r'[A-Za-z0-9]').hasMatch(tail)) {
          base = tail;
          break;
        }
        base = base.substring(0, cut);
      }
    }

    var name = base.replaceAll(RegExp(r'[^A-Za-z0-9_]+'), '_');
    if (name.isEmpty) name = 'plugin';
    if (_leadingDigit.hasMatch(name)) name = '_$name';
    if (name == reservedInstance) name = 'plugin';

    var candidate = name;
    var suffix = 2;
    while (hasPlugin(candidate)) {
      candidate = '${name}_$suffix';
      suffix++;
    }
    return candidate;
  }

  /// Add a plugin. Returns null (and logs) when the instance name is invalid or
  /// already used.
  DraftPlugin? addPlugin({
    required String uri,
    required String instance,
    double x = 0.0,
    double y = 0.0,
    String? label,
    bool enabled = true,
  }) {
    if (!isValidInstanceName(instance)) {
      _log.warning("Invalid instance name '$instance'");
      return null;
    }
    if (hasPlugin(instance)) {
      _log.warning("Instance '$instance' already exists");
      return null;
    }

    final plugin = DraftPlugin(
      instance: instance,
      uri: uri,
      x: x,
      y: y,
      label: _normalizeLabel(label),
      enabled: enabled,
    );
    _plugins.add(plugin);
    _changes.add(AddPluginChange(
      instance: plugin.instance,
      uri: plugin.uri,
      x: plugin.x,
      y: plugin.y,
      label: plugin.label,
    ));
    return plugin;
  }

  /// Remove a plugin and every cable attached to it.
  ///
  /// The transport's remove operation is expected to drop the attached cables
  /// too (mod-ui's `remove_plugin` does), so the log carries only the removal.
  bool removePlugin(String instance) {
    final index = _plugins.indexWhere((p) => p.instance == instance);
    if (index < 0) return false;

    _plugins.removeAt(index);
    _connections.removeWhere((c) => c.touches(instance));
    _changes.add(RemovePluginChange(instance));
    return true;
  }

  /// Connect two ports. Both instances must exist (a system port has an empty
  /// instance). Identical and duplicate cables are rejected.
  bool connect(PortRef from, PortRef to) {
    if (from == to) {
      _log.warning('Refusing to connect a port to itself: $from');
      return false;
    }
    for (final endpoint in [from, to]) {
      if (!endpoint.isSystem && !hasPlugin(endpoint.instance)) {
        _log.warning("Unknown instance '${endpoint.instance}'");
        return false;
      }
      if (endpoint.symbol.isEmpty) {
        _log.warning('Empty port symbol in $endpoint');
        return false;
      }
    }

    final connection = PedalConnection(from, to);
    if (_connections.contains(connection)) {
      _log.fine('Connection already exists: $connection');
      return false;
    }
    _connections.add(connection);
    _changes.add(ConnectChange(from, to));
    return true;
  }

  /// Remove a cable; returns false when it was not there.
  bool disconnect(PortRef from, PortRef to) {
    final connection = PedalConnection(from, to);
    if (!_connections.remove(connection)) return false;
    _changes.add(DisconnectChange(from, to));
    return true;
  }

  /// Move a plugin on the canvas.
  bool movePlugin(String instance, double x, double y) {
    final plugin = pluginByInstance(instance);
    if (plugin == null) return false;
    if (plugin.x == x && plugin.y == y) return false;
    plugin.x = x;
    plugin.y = y;
    _changes.add(PositionChange(instance, x, y));
    return true;
  }

  /// Set (or clear, with null/empty) the user label shown instead of the plugin
  /// name. This is `pedal:instanceLabel` in the TTL.
  bool setLabel(String instance, String? label) {
    final plugin = pluginByInstance(instance);
    if (plugin == null) return false;
    final normalized = _normalizeLabel(label);
    if (plugin.label == normalized) return false;
    plugin.label = normalized;
    _changes.add(LabelChange(instance, normalized));
    return true;
  }

  /// Enable or bypass the plugin (`ingen:enabled`).
  bool setEnabled(String instance, bool enabled) {
    final plugin = pluginByInstance(instance);
    if (plugin == null) return false;
    if (plugin.enabled == enabled) return false;
    plugin.enabled = enabled;
    _changes.add(EnabledChange(instance, enabled));
    return true;
  }

  static String? _normalizeLabel(String? label) {
    final trimmed = label?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  /// The transport applied [changes] to mod-ui; keep the log empty but leave the
  /// revert baseline at the last saved state.
  void clearChanges() => _changes.clear();

  /// The board was written to disk: the current state becomes the new baseline.
  void markSaved() {
    _changes.clear();
    _snapshot();
  }

  /// Undo every change made since the last [markSaved] (or construction).
  void revert() {
    _plugins
      ..clear()
      ..addAll(_savedPlugins.map((p) => p.copy()));
    _connections
      ..clear()
      ..addAll(_savedConnections);
    _changes.clear();
  }

  void _snapshot() {
    _savedPlugins = _plugins.map((p) => p.copy()).toList();
    _savedConnections = List.of(_connections);
  }

  @override
  String toString() => 'PedalboardEditSession($title: ${_plugins.length} plugins, '
      '${_connections.length} connections, ${_changes.length} changes)';
}

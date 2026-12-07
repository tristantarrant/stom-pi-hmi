import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/pedal.dart';

final _log = Logger('PedalboardGraph');

/// One endpoint of a cable: a block instance and one of its ports.
///
/// The pedalboard TTL writes these as `<instance/port>`; a system port has no
/// instance (`capture_1`, `playback_1`). mod-ui's internal/websocket form is
/// `/graph/<instance>/<port>` (`/graph/<port>` for a system port), so both are
/// accepted and [graphId] produces the latter for a transport.
class PortRef {
  /// Block instance, or empty for a system port.
  final String instance;
  final String symbol;

  const PortRef(this.instance, this.symbol);

  bool get isSystem => instance.isEmpty;

  /// TTL form: `instance/port`, or just `port` for a system port.
  String get id => isSystem ? symbol : '$instance/$symbol';

  /// mod-ui form: `/graph/instance/port`, or `/graph/port` for a system port.
  String get graphId => isSystem ? '/graph/$symbol' : '/graph/$instance/$symbol';

  /// Parse either form (`instance/port`, `/graph/instance/port`, `port`).
  ///
  /// Splits at the *last* slash, so an instance name that itself contains a
  /// slash still works.
  static PortRef parse(String id) {
    var path = id.trim();
    if (path.startsWith('/graph/')) path = path.substring('/graph/'.length);
    final slash = path.lastIndexOf('/');
    if (slash < 0) return PortRef('', path);
    return PortRef(path.substring(0, slash), path.substring(slash + 1));
  }

  @override
  bool operator ==(Object other) =>
      other is PortRef && other.instance == instance && other.symbol == symbol;

  @override
  int get hashCode => Object.hash(instance, symbol);

  @override
  String toString() => id;
}

/// A cable: [from] (the block's output / system capture) to [to] (the block's
/// input / system playback).
///
/// The TTL stores this as an `ingen:tail` (from) / `ingen:head` (to) pair on a
/// blank node; see `save_state_mainfile()` in mod-ui's host.py.
class PedalConnection {
  final PortRef from;
  final PortRef to;

  const PedalConnection(this.from, this.to);

  bool touches(String instance) =>
      from.instance == instance || to.instance == instance;

  @override
  bool operator ==(Object other) =>
      other is PedalConnection && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);

  @override
  String toString() => '${from.id} -> ${to.id}';
}

/// A snapshot of a pedalboard parsed from disk: its plugins and cables.
///
/// Positions are on the [Pedal] objects (`canvasX`/`canvasY`); the board size
/// is computed by mod-ui and is not stored in the TTL.
class PedalboardGraph {
  final List<Pedal> pedals;
  final List<PedalConnection> connections;

  const PedalboardGraph({required this.pedals, required this.connections});

  static const empty = PedalboardGraph(pedals: [], connections: []);

  @override
  String toString() => 'PedalboardGraph(${pedals.length} pedals, '
      '${connections.length} connections)';
}

/// Best-effort parse of the `ingen:head`/`ingen:tail` arcs in a board TTL.
///
/// Kept here rather than in [Pedalboard] so it can be unit-tested without
/// touching the filesystem. `arcs` maps a blank-node id to its head and tail.
List<PedalConnection> connectionsFromArcs(
  Map<String, String> tails,
  Map<String, String> heads,
) {
  final connections = <PedalConnection>[];
  for (final entry in tails.entries) {
    final head = heads[entry.key];
    if (head == null) {
      _log.fine('Ignoring incomplete arc ${entry.key}');
      continue;
    }
    final from = PortRef.parse(entry.value);
    final to = PortRef.parse(head);
    if (from.symbol.isEmpty || to.symbol.isEmpty) {
      _log.fine('Ignoring arc with an empty port: $from -> $to');
      continue;
    }
    connections.add(PedalConnection(from, to));
  }
  return connections;
}

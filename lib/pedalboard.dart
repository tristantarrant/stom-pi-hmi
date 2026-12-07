import 'dart:io';

import 'package:logging/logging.dart';
import 'package:rdflib/rdflib.dart';
import 'package:stom_pi_hmi/pedal.dart';
import 'package:stom_pi_hmi/pedalboard_graph.dart';

final _log = Logger('Pedalboard');

class Pedalboard {
  final String name;
  final String path;
  final String _ttlFileName;
  final double bpm;
  final int bpb;
  PedalboardGraph? _graph;
  bool _metadataLoaded = false;

  Pedalboard(this.name, this.path, this._ttlFileName, {this.bpm = 120.0, this.bpb = 4});

  static const _rdfType = 'http://www.w3.org/1999/02/22-rdf-syntax-ns#type';
  static const _ingenBlock = 'http://drobilla.net/ns/ingen#Block';
  static const _ingenPrototype = 'http://lv2plug.in/ns/lv2core#prototype';
  static const _ingenValue = 'http://drobilla.net/ns/ingen#value';
  static const _ingenEnabled = 'http://drobilla.net/ns/ingen#enabled';
  static const _ingenCanvasX = 'http://drobilla.net/ns/ingen#canvasX';
  static const _ingenCanvasY = 'http://drobilla.net/ns/ingen#canvasY';
  static const _ingenTail = 'http://drobilla.net/ns/ingen#tail';
  static const _ingenHead = 'http://drobilla.net/ns/ingen#head';
  static const _modInstanceNumber = 'http://moddevices.com/ns/modpedal#instanceNumber';
  static const _modInstanceLabel = 'http://moddevices.com/ns/modpedal#instanceLabel';

  static Pedalboard? load(FileSystemEntity f) {
    try {
      Graph g = Graph();
      g.parseTurtle(File("${f.path}/manifest.ttl").readAsStringSync());
      var triples = g.matchTriples("http://www.w3.org/2000/01/rdf-schema#seeAlso");
      if (triples.isEmpty) {
        _log.warning('No seeAlso triple in ${f.path}/manifest.ttl');
        return null;
      }
      var uri = triples.first.obj as URIRef;
      g = Graph();
      g.parseTurtle(File("${f.path}/${uri.value}").readAsStringSync());
      triples = g.matchTriples("http://usefulinc.com/ns/doap#name");
      if (triples.isEmpty) {
        _log.warning('No doap:name triple in ${f.path}/${uri.value}');
        return null;
      }
      var name = triples.first.obj as Literal;

      // Parse transport values (bpm, bpb) from the pedalboard TTL
      double bpm = 120.0;
      int bpb = 4;
      try {
        final pbGraph = Graph();
        pbGraph.parseTurtle(File("${f.path}/${uri.value}").readAsStringSync());
        final ingenValue = 'http://drobilla.net/ns/ingen#value';
        for (final t in pbGraph.triples) {
          if (t.pre.value == ingenValue && t.obj is Literal) {
            final val = (t.obj as Literal).value;
            if (t.sub.value.endsWith(':bpm') || t.sub.value.endsWith('/bpm')) {
              bpm = double.tryParse(val) ?? bpm;
            } else if (t.sub.value.endsWith(':bpb') || t.sub.value.endsWith('/bpb')) {
              bpb = (double.tryParse(val) ?? bpb.toDouble()).toInt();
            }
          }
        }
      } catch (e) {
        _log.fine('Could not parse transport from ${f.path}/${uri.value}: $e');
      }

      return Pedalboard(name.value, f.path, uri.value, bpm: bpm, bpb: bpb);
    } catch (e) {
      _log.warning('Failed to load pedalboard from ${f.path}: $e');
      return null;
    }
  }

  /// Drop the parsed graph so the next [getGraph]/[getPedals] re-reads the
  /// files. mod-ui rewrites the TTL when it saves, so a board parsed before a
  /// save (or a change made from the web UI) is stale until this is called.
  void invalidate() {
    _graph = null;
    _metadataLoaded = false;
  }

  /// Parse the pedalboard bundle: plugins (with canvas positions and user
  /// labels) and cables.
  ///
  /// The result is cached; call [invalidate] to force a re-read. Pass
  /// `loadMetadata: false` for a structural scan that does not touch the LV2
  /// bundles (the metadata is then loaded on the first normal call).
  Future<PedalboardGraph> getGraph({bool loadMetadata = true}) async {
    if (_graph != null) {
      if (loadMetadata && !_metadataLoaded) {
        await _loadPedalMetadata(_graph!.pedals);
        _metadataLoaded = true;
      }
      return _graph!;
    }

    // Boards that only exist host-side (factory banks, or tough luck bundles we
    // cannot read) are listed by name with no local bundle to parse.
    if (path.isEmpty || _ttlFileName.isEmpty) {
      _metadataLoaded = true;
      return _graph = PedalboardGraph.empty;
    }

    final pedals = <Pedal>[];
    final connections = <PedalConnection>[];

    try {
      final g = Graph();
      g.parseTurtle(File('$path/$_ttlFileName').readAsStringSync());

      // Find all ingen:Block instances (plugins)
      final blockTriples = g.triples.where(
          (t) => t.pre.value == _rdfType && t.obj.value == _ingenBlock);

      for (final blockTriple in blockTriples) {
        final instanceName = blockTriple.sub.value;

        // Find the prototype URI for this block
        final protoTriples = g.triples.where(
            (t) => t.sub.value == instanceName && t.pre.value == _ingenPrototype);

        if (protoTriples.isEmpty) continue;

        final pluginUri = protoTriples.first.obj.value;

        // Find instance number
        final instanceNumTriples = g.triples.where(
            (t) => t.sub.value == instanceName && t.pre.value == _modInstanceNumber);

        int instanceNumber = 0;
        if (instanceNumTriples.isNotEmpty) {
          final numLiteral = instanceNumTriples.first.obj as Literal;
          instanceNumber = int.tryParse(numLiteral.value) ?? 0;
        }

        // Find enabled state
        final enabledTriples = g.triples.where(
            (t) => t.sub.value == instanceName && t.pre.value == _ingenEnabled);

        bool enabled = true;
        if (enabledTriples.isNotEmpty) {
          final enabledVal = enabledTriples.first.obj;
          if (enabledVal is Literal) {
            enabled = enabledVal.value == 'true';
          }
        }

        double number(String predicate) {
          final triples = g.triples
              .where((t) => t.sub.value == instanceName && t.pre.value == predicate);
          if (triples.isEmpty || triples.first.obj is! Literal) return 0.0;
          return double.tryParse((triples.first.obj as Literal).value) ?? 0.0;
        }

        String? userLabel;
        final labelTriples = g.triples.where(
            (t) => t.sub.value == instanceName && t.pre.value == _modInstanceLabel);
        if (labelTriples.isNotEmpty && labelTriples.first.obj is Literal) {
          final value = (labelTriples.first.obj as Literal).value;
          userLabel = value.isEmpty ? null : value;
        }

        // Find port values for this instance
        // Ports are named like <instanceName/portSymbol> with ingen:value
        final portValues = <String, double>{};
        final portPrefix = '$instanceName/';

        for (final triple in g.triples) {
          if (triple.sub.value.startsWith(portPrefix) &&
              triple.pre.value == _ingenValue) {
            final portSymbol = triple.sub.value.substring(portPrefix.length);
            final valueObj = triple.obj;
            if (valueObj is Literal) {
              final value = double.tryParse(valueObj.value);
              if (value != null) {
                portValues[portSymbol] = value;
              }
            }
          }
        }

        // Extract file parameter values from LV2 state
        final fileValues = _readFileParamState(instanceNumber);

        pedals.add(Pedal(
          instanceName: instanceName,
          pluginUri: pluginUri,
          instanceNumber: instanceNumber,
          enabled: enabled,
          portValues: portValues,
          fileValues: fileValues,
          canvasX: number(_ingenCanvasX),
          canvasY: number(_ingenCanvasY),
          instanceLabel: userLabel,
        ));
      }

      // Cables: one ingen:tail (source) / ingen:head (destination) pair per
      // blank-node arc.
      final tails = <String, String>{};
      final heads = <String, String>{};
      for (final triple in g.triples) {
        if (triple.pre.value == _ingenTail) {
          tails[triple.sub.value] = triple.obj.value;
        } else if (triple.pre.value == _ingenHead) {
          heads[triple.sub.value] = triple.obj.value;
        }
      }
      final seen = <String>{};
      for (final connection in connectionsFromArcs(tails, heads)) {
        if (seen.add('${connection.from.id}\u0000${connection.to.id}')) {
          connections.add(connection);
        }
      }

      // Sort by instance number
      pedals.sort((a, b) => a.instanceNumber.compareTo(b.instanceNumber));

      if (loadMetadata) {
        await _loadPedalMetadata(pedals);
        _metadataLoaded = true;
      } else {
        _metadataLoaded = false;
      }

      _log.info('Loaded ${pedals.length} pedals and ${connections.length} '
          'connections from $name');
    } catch (e) {
      _log.warning('Failed to load pedals from $path: $e');
    }

    return _graph = PedalboardGraph(pedals: pedals, connections: connections);
  }

  Future<void> _loadPedalMetadata(List<Pedal> pedals) async {
    final cache = LV2PluginCache.instance;
    for (final pedal in pedals) {
      await pedal.loadMetadata(cache);
    }
  }

  /// Load and return the list of pedals in this pedalboard
  Future<List<Pedal>> getPedals() async => (await getGraph()).pedals;

  /// Load and return the cables in this pedalboard
  Future<List<PedalConnection>> getConnections() async =>
      (await getGraph()).connections;

  /// Read file parameter values from the LV2 state directory for a plugin instance.
  /// State files are stored in effect-{instanceNumber}/effect.ttl within the
  /// pedalboard bundle. The state format uses angle brackets for both param URI
  /// and file value: `<param_uri> <url_encoded_filename>`
  /// The file value is relative to the effect directory and URL-encoded.
  Map<String, String> _readFileParamState(int instanceNumber) {
    final fileValues = <String, String>{};
    final effectDir = '$path/effect-$instanceNumber';
    final effectTtl = File('$effectDir/effect.ttl');
    if (!effectTtl.existsSync()) return fileValues;

    try {
      final content = effectTtl.readAsStringSync();
      // Match state entries: <param_uri> <filename> or <param_uri> "path"
      // Inside state:state [...] block, params look like:
      //   <http://...#model> <URL%20encoded%20name.nam>
      // or sometimes:
      //   <http://...#model> "/absolute/path"
      final anglePattern = RegExp(r'<(https?://[^>]+)>\s+<([^>]+)>');
      for (final match in anglePattern.allMatches(content)) {
        final paramUri = match.group(1)!;
        final rawValue = match.group(2)!;
        // Skip URIs that look like full http URLs (not file references)
        if (rawValue.startsWith('http://') || rawValue.startsWith('https://')) continue;
        final decoded = Uri.decodeComponent(rawValue);
        fileValues[paramUri] = decoded;
      }
      // Also match quoted string values: <param_uri> "path"
      final quotedPattern = RegExp(r'<(https?://[^>]+)>\s+"([^"]*)"');
      for (final match in quotedPattern.allMatches(content)) {
        final paramUri = match.group(1)!;
        final value = match.group(2)!;
        if (value.isNotEmpty && value != 'None') {
          fileValues[paramUri] = value;
        }
      }
    } catch (e) {
      _log.fine('Could not read state for effect-$instanceNumber: $e');
    }

    return fileValues;
  }
}
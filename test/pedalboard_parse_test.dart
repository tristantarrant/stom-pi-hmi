import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/pedalboard.dart';
import 'package:stom_pi_hmi/pedalboard_graph.dart';

const _manifest = '''
@prefix ingen: <http://drobilla.net/ns/ingen#> .
@prefix lv2:   <http://lv2plug.in/ns/lv2core#> .
@prefix pedal: <http://moddevices.com/ns/modpedal#> .
@prefix rdfs:  <http://www.w3.org/2000/01/rdf-schema#> .

<board.ttl>
    lv2:prototype ingen:GraphPrototype ;
    a lv2:Plugin ,
        ingen:Graph ,
        pedal:Pedalboard ;
    rdfs:seeAlso <board.ttl> .
''';

String _board({String extraBlock = '', String extraArc = ''}) => '''
@prefix atom:  <http://lv2plug.in/ns/ext/atom#> .
@prefix doap:  <http://usefulinc.com/ns/doap#> .
@prefix ingen: <http://drobilla.net/ns/ingen#> .
@prefix lv2:   <http://lv2plug.in/ns/lv2core#> .
@prefix pedal: <http://moddevices.com/ns/modpedal#> .

_:b1
    ingen:tail <A/out> ;
    ingen:head <B/in> .

_:b2
    ingen:tail <B/out> ;
    ingen:head <playback_1> .
$extraArc
<A>
    ingen:canvasX 10.0 ;
    ingen:canvasY 20.0 ;
    ingen:enabled true ;
    lv2:port <A/in> ,
             <A/out> ;
    lv2:prototype <urn:test:plugin-a> ;
    pedal:instanceNumber 1 ;
    pedal:instanceLabel "Guitar" ;
    a ingen:Block .

<A/in>
    a lv2:AudioPort ,
        lv2:InputPort .
<A/out>
    a lv2:AudioPort ,
        lv2:OutputPort .

<B>
    ingen:canvasX 300.0 ;
    ingen:canvasY 20.0 ;
    ingen:enabled false ;
    lv2:port <B/in> ,
             <B/out> ,
             <B/gain> ;
    lv2:prototype <urn:test:plugin-b> ;
    pedal:instanceNumber 2 ;
    a ingen:Block .

<B/in>
    a lv2:AudioPort ,
        lv2:InputPort .
<B/out>
    a lv2:AudioPort ,
        lv2:OutputPort .
<B/gain>
    ingen:value 0.5 ;
    a lv2:ControlPort ,
        lv2:InputPort .
$extraBlock
<>
    doap:name "Test Board" ;
    a lv2:Plugin ,
        ingen:Graph ,
        pedal:Pedalboard .
''';

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('stom-pi-board-');
    File('${dir.path}/manifest.ttl').writeAsStringSync(_manifest);
    File('${dir.path}/board.ttl').writeAsStringSync(_board());
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('PortRef', () {
    test('parses TTL, /graph and system forms', () {
      expect(PortRef.parse('A/out'), const PortRef('A', 'out'));
      expect(PortRef.parse('/graph/A/out'), const PortRef('A', 'out'));
      expect(PortRef.parse('playback_1'), const PortRef('', 'playback_1'));
      expect(PortRef.parse('/graph/playback_1'), const PortRef('', 'playback_1'));
    });

    test('round-trips through id and graphId', () {
      const ref = PortRef('Fuzz', 'out');
      expect(ref.id, 'Fuzz/out');
      expect(ref.graphId, '/graph/Fuzz/out');
      expect(PortRef.parse(ref.graphId), ref);

      const system = PortRef('', 'capture_1');
      expect(system.id, 'capture_1');
      expect(system.graphId, '/graph/capture_1');
      expect(PortRef.parse(system.graphId), system);
    });
  });

  test('parses plugins, positions, labels, bypass and cables', () async {
    final board = Pedalboard.load(dir)!;
    final graph = await board.getGraph(loadMetadata: false);

    expect(graph.pedals, hasLength(2));
    final a = graph.pedals[0];
    expect(a.instanceName, 'A');
    expect(a.pluginUri, 'urn:test:plugin-a');
    expect(a.instanceNumber, 1);
    expect(a.canvasX, 10.0);
    expect(a.canvasY, 20.0);
    expect(a.instanceLabel, 'Guitar');
    expect(a.enabled, isTrue);

    final b = graph.pedals[1];
    expect(b.instanceName, 'B');
    expect(b.instanceLabel, isNull);
    expect(b.enabled, isFalse);
    expect(b.portValues, containsPair('gain', 0.5));

    expect(graph.connections, [
      const PedalConnection(PortRef('A', 'out'), PortRef('B', 'in')),
      const PedalConnection(PortRef('B', 'out'), PortRef('', 'playback_1')),
    ]);
  });

  test('invalidate() re-reads the bundle (mod-ui rewrites it on save)', () async {
    final board = Pedalboard.load(dir)!;
    expect((await board.getGraph(loadMetadata: false)).pedals, hasLength(2));

    File('${dir.path}/board.ttl').writeAsStringSync(_board(extraBlock: '''
<C>
    ingen:canvasX 500.0 ;
    ingen:canvasY 20.0 ;
    ingen:enabled true ;
    lv2:prototype <urn:test:plugin-c> ;
    pedal:instanceNumber 3 ;
    a ingen:Block .
'''));

    // Still cached.
    expect((await board.getGraph(loadMetadata: false)).pedals, hasLength(2));

    board.invalidate();
    final refreshed = await board.getGraph(loadMetadata: false);
    expect(refreshed.pedals, hasLength(3));
    expect(refreshed.pedals.last.instanceName, 'C');
  });

  test('a host-only board (no bundle) parses as empty', () async {
    final board = Pedalboard('Factory', '', '');
    final graph = await board.getGraph(loadMetadata: false);
    expect(graph.pedals, isEmpty);
    expect(graph.connections, isEmpty);
  });
}

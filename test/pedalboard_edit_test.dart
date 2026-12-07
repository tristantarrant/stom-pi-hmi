import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/pedal.dart';
import 'package:stom_pi_hmi/pedalboard_edit.dart';
import 'package:stom_pi_hmi/pedalboard_graph.dart';

Pedal _pedal(
  String instance, {
  String uri = 'urn:test:plugin',
  int number = 1,
  double x = 0,
  double y = 0,
  String? label,
  bool enabled = true,
}) =>
    Pedal(
      instanceName: instance,
      pluginUri: uri,
      instanceNumber: number,
      enabled: enabled,
      canvasX: x,
      canvasY: y,
      instanceLabel: label,
    );

PedalboardEditSession _session() => PedalboardEditSession.fromGraph(
      title: 'Test Board',
      graph: PedalboardGraph(
        pedals: [
          _pedal('A', uri: 'urn:a', number: 1, x: 10, y: 20, label: 'Guitar'),
          _pedal('B', uri: 'urn:b', number: 2, x: 300, y: 20, enabled: false),
        ],
        connections: const [
          PedalConnection(PortRef('A', 'out'), PortRef('B', 'in')),
        ],
      ),
    );

void main() {
  group('loading', () {
    test('copies plugins, positions, labels and cables', () {
      final session = _session();

      expect(session.title, 'Test Board');
      expect(session.plugins.map((p) => p.instance), ['A', 'B']);
      expect(session.pluginByInstance('A')!.x, 10);
      expect(session.pluginByInstance('A')!.label, 'Guitar');
      expect(session.pluginByInstance('B')!.enabled, isFalse);
      expect(session.connections, hasLength(1));
      expect(session.isDirty, isFalse);
    });

    test('drops invalid instance names', () {
      final session = PedalboardEditSession(
        title: 'x',
        plugins: [
          DraftPlugin.fromPedal(_pedal('pedalboard')),
          DraftPlugin.fromPedal(_pedal('has space')),
          DraftPlugin.fromPedal(_pedal('ok_1')),
        ],
      );
      expect(session.plugins.map((p) => p.instance), ['ok_1']);
    });
  });

  group('addPlugin', () {
    test('records the change', () {
      final session = _session();
      final plugin = session.addPlugin(
        uri: 'urn:new',
        instance: 'C',
        x: 5,
        y: 6,
        label: ' Extra ',
      );

      expect(plugin, isNotNull);
      expect(plugin!.label, 'Extra');
      expect(session.hasPlugin('C'), isTrue);
      expect(session.isDirty, isTrue);

      final change = session.changes.single as AddPluginChange;
      expect(change.instance, 'C');
      expect(change.uri, 'urn:new');
      expect(change.x, 5);
      expect(change.y, 6);
      expect(change.label, 'Extra');
    });

    test('rejects duplicates and invalid names', () {
      final session = _session();
      expect(session.addPlugin(uri: 'urn:x', instance: 'A'), isNull);
      expect(session.addPlugin(uri: 'urn:x', instance: 'no spaces'), isNull);
      expect(session.addPlugin(uri: 'urn:x', instance: 'pedalboard'), isNull);
      expect(session.addPlugin(uri: 'urn:x', instance: '9lives'), isNull,
          reason: 'mod-ui prefixes leading digits');
      expect(session.addPlugin(uri: 'urn:x', instance: '_9lives'), isNotNull);
      expect(session.isDirty, isTrue);
    });

    test('suggests unique names from the URI or a preferred label', () {
      final session = _session();

      expect(session.suggestInstanceName('urn:test:plugin-a'), 'plugin_a');
      expect(session.suggestInstanceName('http://x/y/fuzz#main'), 'main');
      expect(session.suggestInstanceName('http://x/y/fuzz'), 'fuzz');
      expect(session.suggestInstanceName('urn:test:9lives'), '_9lives');
      expect(session.suggestInstanceName('urn:x', preferred: 'Big Muff'), 'Big_Muff');

      session.addPlugin(uri: 'urn:a2', instance: 'fuzz');
      expect(session.suggestInstanceName('http://x/y/fuzz'), 'fuzz_2');
    });
  });

  group('removePlugin', () {
    test('drops the plugin and its cables, and logs the removal', () {
      final session = _session();
      expect(session.removePlugin('A'), isTrue);

      expect(session.hasPlugin('A'), isFalse);
      expect(session.connections, isEmpty);
      expect(session.changes.single, isA<RemovePluginChange>());
      expect(session.removePlugin('A'), isFalse);
    });
  });

  group('connections', () {
    test('connect validates instances, ports and duplicates', () {
      final session = _session();
      const cIn = PortRef('C', 'in');

      expect(session.connect(const PortRef('A', 'out'), cIn), isFalse,
          reason: 'unknown instance');
      expect(session.connect(const PortRef('A', 'out'), const PortRef('A', 'out')),
          isFalse,
          reason: 'same port');
      expect(session.connect(const PortRef('A', 'out'), const PortRef('B', 'in')),
          isFalse,
          reason: 'already connected');
      expect(session.connect(const PortRef('A', ''), const PortRef('B', 'in')),
          isFalse,
          reason: 'empty symbol');

      expect(session.connect(const PortRef('B', 'out'), const PortRef('', 'playback_1')),
          isTrue);
      expect((session.changes.single as ConnectChange).to.id, 'playback_1');
    });

    test('disconnect removes an existing cable only', () {
      final session = _session();
      const from = PortRef('A', 'out');
      const to = PortRef('B', 'in');

      expect(session.disconnect(from, to), isTrue);
      expect(session.connections, isEmpty);
      expect(session.changes.single, isA<DisconnectChange>());
      expect(session.disconnect(from, to), isFalse);
    });

    test('a cable between two different ports of one plugin is allowed', () {
      final session = _session();
      expect(session.connect(const PortRef('A', 'out'), const PortRef('A', 'in')),
          isTrue);
    });
  });

  group('plugin properties', () {
    test('move, label and enable record changes', () {
      final session = _session();

      expect(session.movePlugin('A', 11, 21), isTrue);
      expect(session.movePlugin('A', 11, 21), isFalse, reason: 'no-op');
      expect(session.setLabel('A', '  '), isTrue);
      expect(session.pluginByInstance('A')!.label, isNull);
      expect(session.setEnabled('B', true), isTrue);
      expect(session.setEnabled('B', true), isFalse, reason: 'no-op');
      expect(session.movePlugin('nope', 0, 0), isFalse);

      expect(session.changes.map((c) => c.runtimeType), [
        PositionChange,
        LabelChange,
        EnabledChange,
      ]);
    });
  });

  group('commit and revert', () {
    test('markSaved makes the current state the revert baseline', () {
      final session = _session();
      session.addPlugin(uri: 'urn:new', instance: 'C');
      session.movePlugin('A', 1, 2);

      session.markSaved();
      expect(session.isDirty, isFalse);
      expect(session.hasPlugin('C'), isTrue);

      session.setLabel('A', 'Lead');
      expect(session.isDirty, isTrue);

      session.revert();
      expect(session.isDirty, isFalse);
      expect(session.pluginByInstance('A')!.label, 'Guitar',
          reason: 'saved label kept');
      expect(session.pluginByInstance('A')!.x, 1);
      expect(session.hasPlugin('C'), isTrue);
    });

    test('revert undoes everything since construction', () {
      final session = _session();
      session.removePlugin('A');
      session.connect(const PortRef('B', 'out'), const PortRef('', 'capture_1'));

      session.revert();

      expect(session.hasPlugin('A'), isTrue);
      expect(session.connections, hasLength(1));
      expect(session.isDirty, isFalse);
    });

    test('clearChanges keeps the revert baseline', () {
      final session = _session();
      session.movePlugin('A', 99, 99);
      session.clearChanges();

      expect(session.isDirty, isFalse);
      session.revert();
      expect(session.pluginByInstance('A')!.x, 10);
    });
  });
}

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/backgrounds.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ships four unique JPEG backgrounds that load from the bundle',
      () async {
    expect(appBackgrounds.length, 4);
    expect(appBackgrounds.map((background) => background.id).toSet().length,
        appBackgrounds.length);

    for (final background in appBackgrounds) {
      expect(background.asset, startsWith('assets/'));
      expect(background.asset, endsWith('.jpg'));
      final data = await rootBundle.load(background.asset);
      expect(data.lengthInBytes, greaterThan(1000));
    }
  });

  test('unknown ids fall back to the default', () {
    expect(backgroundForId(null).id, defaultBackgroundId);
    expect(backgroundForId('nope').id, defaultBackgroundId);
    expect(backgroundForId('tweed').label, 'Tweed');
  });

  group('BackgroundStore', () {
    late Directory dir;
    late BackgroundStore store;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('background_store_test');
      store = BackgroundStore(settingsDirectory: dir.path);
      addTearDown(() => dir.deleteSync(recursive: true));
    });

    test('a missing file uses the default', () {
      expect(store.loadSync(), defaultBackgroundId);
    });

    test('round-trips the id through background.json', () async {
      await store.save('tweed');
      expect(File('${dir.path}/background.json').existsSync(), isTrue);
      expect(store.loadSync(), 'tweed');
    });

    test('corrupt or unknown values fall back to the default', () async {
      File('${dir.path}/background.json').writeAsStringSync('{nope');
      expect(store.loadSync(), defaultBackgroundId);

      File('${dir.path}/background.json').writeAsStringSync('{"id":"nope"}');
      expect(store.loadSync(), defaultBackgroundId);
    });
  });
}

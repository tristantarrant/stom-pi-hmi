import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/bank.dart';
import 'package:stom_pi_hmi/hmi_protocol.dart';

Bank _bank(int id, String title, {int flags = 0}) =>
    Bank(id: id, title: title, flags: flags);

void main() {
  group('canEditContents', () {
    test('plain user banks are editable', () {
      final bank = _bank(2, 'My Bank');
      expect(bank.canEditContents, isTrue);
      expect(bank.canBeSource, isTrue);
    });

    test('dividers, read-only, factory and All banks are not', () {
      expect(_bank(0, '', flags: HMIProtocol.FLAG_NAVIGATION_DIVIDER)
          .canEditContents, isFalse);
      expect(_bank(1, 'All User Pedalboards',
              flags: HMIProtocol.FLAG_NAVIGATION_READ_ONLY)
          .canEditContents, isFalse);
      expect(_bank(4, 'Factory', flags: HMIProtocol.FLAG_NAVIGATION_FACTORY)
          .canEditContents, isFalse);
      expect(_bank(0, 'All Pedalboards').canEditContents, isFalse,
          reason: 'recognised by title when the host sends no flags');
      expect(_bank(0, 'all factory pedalboards').canEditContents, isFalse);
    });

    test('the All bank can be a source, factory banks cannot', () {
      expect(_bank(0, 'All Pedalboards').canBeSource, isTrue);
      expect(_bank(4, 'Factory', flags: HMIProtocol.FLAG_NAVIGATION_FACTORY)
          .canBeSource, isFalse);
      expect(_bank(0, '', flags: HMIProtocol.FLAG_NAVIGATION_DIVIDER)
          .canBeSource, isFalse);
    });
  });
}

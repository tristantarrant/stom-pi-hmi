import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:stom_pi_hmi/hmi_server.dart';

final _log = Logger('Bank');

/// mod-ui renders titles for the HMI with `normalize_for_hw()`: ascii only,
/// upper case, at most 31 characters. Matching our own titles the same way is
/// the only way to line the host's bank/pedalboard listing up with the bundles
/// found on disk.
String hwTitle(String title) {
  final ascii = String.fromCharCodes(
      title.codeUnits.where((c) => c >= 0x20 && c <= 0x7e));
  final upper = ascii.toUpperCase();
  return upper.length > 31 ? upper.substring(0, 31) : upper;
}

/// A bank, either as announced by mod-ui (`BankEntry`) or as read from
/// `banks.json`.
///
/// The authoritative id/title/flags come from the host: bank ids are *not*
/// "1 = all, 2 = first user bank" — they depend on whether mod-ui was built
/// with factory banks (see `supports_factory_banks` in mod/host.py).
class Bank {
  final int id;
  final String title;
  final List<String> pedalboardBundles;
  final int flags;

  Bank({
    required this.id,
    required this.title,
    this.pedalboardBundles = const [],
    this.flags = 0,
  });

  bool get isDivider => (flags & 0x4) != 0; // FLAG_NAVIGATION_DIVIDER
  bool get isReadOnly => (flags & 0x2) != 0; // FLAG_NAVIGATION_READ_ONLY
  bool get isFactory => (flags & 0x1) != 0; // FLAG_NAVIGATION_FACTORY

  /// The "All Pedalboards" / "All User Pedalboards" / "All Factory Pedalboards"
  /// pseudo-banks. They are read-only for membership even when the host does
  /// not send flags (without factory banks mod-ui lists every bank with 0).
  bool get isAllPedalboards {
    final title = hwTitle(this.title);
    return title == 'ALL PEDALBOARDS' ||
        title == 'ALL USER PEDALBOARDS' ||
        title == 'ALL FACTORY PEDALBOARDS';
  }

  /// Whether pedalboards can be added to/removed from this bank and reordered
  /// in it. Matches mod-ui's `userbanks_offset` checks: only real user banks.
  bool get canEditContents =>
      !isDivider && !isReadOnly && !isFactory && !isAllPedalboards;

  /// Whether this bank can be used as a source for [canEditContents] checks
  /// (the All bank can be copied from; factory banks cannot).
  bool get canBeSource => !isDivider && !isFactory;

  /// Preset bank list for one banks.json entry.
  factory Bank.fromJson(int index, Map<String, dynamic> json) {
    final pedalboards = (json['pedalboards'] as List<dynamic>?) ?? [];
    return Bank(
      id: index,
      title: json['title'] as String? ?? 'Unnamed Bank',
      pedalboardBundles: pedalboards
          .map((pb) => pb['bundle'] as String?)
          .where((b) => b != null)
          .cast<String>()
          .toList(),
    );
  }

  /// Read the user banks from `banks.json` (the same file mod-ui reads).
  ///
  /// Indexes are sequential from 0 and only meaningful inside this list: use
  /// [merge] to attach these bundle lists to the ids the host announced.
  static Future<List<Bank>> loadAll() async {
    final banks = <Bank>[];

    final dataDir = Platform.environment['MOD_DATA_DIR'] ??
        '${Platform.environment['HOME']}/data';
    final banksFile = File('$dataDir/banks.json');

    if (await banksFile.exists()) {
      try {
        final content = await banksFile.readAsString();
        final List<dynamic> jsonBanks = jsonDecode(content);

        for (var i = 0; i < jsonBanks.length; i++) {
          banks.add(Bank.fromJson(i, jsonBanks[i]));
        }
        _log.info('Loaded ${jsonBanks.length} user banks');
      } catch (e) {
        _log.warning('Failed to load banks: $e');
      }
    } else {
      _log.info('No banks.json found at ${banksFile.path}');
    }

    return banks;
  }

  /// Combine the host's bank listing with the bundle lists from banks.json.
  ///
  /// Titles are the only stable link between the two: mod-ui reads the very
  /// same banks.json and only renames duplicates.
  static List<Bank> merge(List<BankEntry> entries, List<Bank> fromDisk) {
    final byTitle = <String, Bank>{
      for (final bank in fromDisk) hwTitle(bank.title): bank,
    };

    return [
      for (final entry in entries)
        Bank(
          id: entry.id,
          title: entry.title,
          flags: entry.flags,
          pedalboardBundles:
              byTitle[hwTitle(entry.title)]?.pedalboardBundles ?? const [],
        ),
    ];
  }

  @override
  String toString() => 'Bank($id: $title, ${pedalboardBundles.length} pedalboards)';
}

import 'package:flutter_test/flutter_test.dart';
import 'package:stom_pi_hmi/hmi_protocol.dart';
import 'package:stom_pi_hmi/hmi_server.dart';

/// The wire contract, transcribed from the reference implementation:
/// `mod-protocol.h` (mod-controller-proto) and `mod-ui/mod/mod_protocol.py`.
///
/// These tests exist because the app was originally written by trial and error
/// against a black-box mod-ui; a typo in one of these strings is silent at
/// build time and only shows up as an unanswered command at run time.
void main() {
  group('command names match the reference', () {
    const commands = <String, String>{
      'CMD_PING': 'pi',
      'CMD_SAY': 'say',
      'CMD_LED': 'l',
      'CMD_DISP_BRIGHTNESS': 'displ_bright',
      'CMD_GLCD_TEXT': 'glcd_text',
      'CMD_GLCD_DIALOG': 'glcd_dialog',
      'CMD_GLCD_DRAW': 'glcd_draw',
      'CMD_GUI_CONNECTED': 'uc',
      'CMD_GUI_DISCONNECTED': 'ud',
      'CMD_CONTROL_ADD': 'a',
      'CMD_CONTROL_REMOVE': 'd',
      'CMD_CONTROL_GET': 'g',
      'CMD_CONTROL_SET': 's',
      'CMD_CONTROL_PARAM_SET': 'cps',
      'CMD_FILE_PARAM_SET': 'fps',
      'CMD_FILE_PARAM_CURRENT': 'fpc',
      'CMD_CONTROL_PAGE': 'ncp',
      'CMD_INITIAL_STATE': 'is',
      'CMD_BANKS': 'b',
      'CMD_BANK_NEW': 'bn',
      'CMD_BANK_DELETE': 'bd',
      'CMD_ADD_PBS_TO_BANK': 'ba',
      'CMD_REORDER_PBS_IN_BANK': 'br',
      'CMD_PEDALBOARDS': 'p',
      'CMD_PEDALBOARD_NAME_SET': 'pn',
      'CMD_PEDALBOARD_CHANGE': 'pchng',
      'CMD_PEDALBOARD_LOAD': 'pb',
      'CMD_PEDALBOARD_RESET': 'pr',
      'CMD_PEDALBOARD_SAVE': 'ps',
      'CMD_PEDALBOARD_SAVE_AS': 'psa',
      'CMD_PEDALBOARD_CLEAR': 'pcl',
      'CMD_PEDALBOARD_DELETE': 'pbd',
      'CMD_REORDER_SSS_IN_PB': 'sr',
      'CMD_SNAPSHOTS': 'ssg',
      'CMD_SNAPSHOT_NAME_SET': 'sn',
      'CMD_SNAPSHOTS_LOAD': 'ssl',
      'CMD_SNAPSHOTS_SAVE': 'sss',
      'CMD_SNAPSHOT_SAVE_AS': 'ssa',
      'CMD_SNAPSHOT_DELETE': 'ssd',
      'CMD_TUNER': 'ts',
      'CMD_TUNER_ON': 'tn',
      'CMD_TUNER_OFF': 'tf',
      'CMD_TUNER_INPUT': 'ti',
      'CMD_TUNER_REF_FREQ': 'tr',
      'CMD_RESTORE': 'restore',
      'CMD_SCREENSHOT': 'screenshot',
      'CMD_RESPONSE': 'r',
      'CMD_MENU_ITEM_CHANGE': 'c',
      'CMD_PROFILE_LOAD': 'upr',
      'CMD_PROFILE_STORE': 'ups',
      'CMD_NEXT_PAGE': 'lp',
      'CMD_RESET_EEPROM': 'reset_eeprom',
      'CMD_DUO_BOOT': 'boot',
      'CMD_DUO_FOOT_NAVIG': 'fn',
      'CMD_DUO_BANK_CONFIG': 'bc',
      'CMD_DUO_CONTROL_NEXT': 'n',
      'CMD_DUO_CONTROL_INDEX_SET': 'si',
      'CMD_DUOX_SNAPSHOT_SAVE': 'ss',
      'CMD_DUOX_SNAPSHOT_LOAD': 'sl',
      'CMD_DUOX_SNAPSHOT_CLEAR': 'sc',
      'CMD_DUOX_SET_CONTRAST': 's_contrast',
      'CMD_DUOX_EXP_OVERCURRENT': 'exp_overcurrent',
      'CMD_DWARF_CONTROL_SUBPAGE': 'cs',
      'CMD_DWARF_PAGES_AVAILABLE': 'pa',
    };

    const values = <String, String>{
      'CMD_PING': HMIProtocol.CMD_PING,
      'CMD_SAY': HMIProtocol.CMD_SAY,
      'CMD_LED': HMIProtocol.CMD_LED,
      'CMD_DISP_BRIGHTNESS': HMIProtocol.CMD_DISP_BRIGHTNESS,
      'CMD_GLCD_TEXT': HMIProtocol.CMD_GLCD_TEXT,
      'CMD_GLCD_DIALOG': HMIProtocol.CMD_GLCD_DIALOG,
      'CMD_GLCD_DRAW': HMIProtocol.CMD_GLCD_DRAW,
      'CMD_GUI_CONNECTED': HMIProtocol.CMD_GUI_CONNECTED,
      'CMD_GUI_DISCONNECTED': HMIProtocol.CMD_GUI_DISCONNECTED,
      'CMD_CONTROL_ADD': HMIProtocol.CMD_CONTROL_ADD,
      'CMD_CONTROL_REMOVE': HMIProtocol.CMD_CONTROL_REMOVE,
      'CMD_CONTROL_GET': HMIProtocol.CMD_CONTROL_GET,
      'CMD_CONTROL_SET': HMIProtocol.CMD_CONTROL_SET,
      'CMD_CONTROL_PARAM_SET': HMIProtocol.CMD_CONTROL_PARAM_SET,
      'CMD_FILE_PARAM_SET': HMIProtocol.CMD_FILE_PARAM_SET,
      'CMD_FILE_PARAM_CURRENT': HMIProtocol.CMD_FILE_PARAM_CURRENT,
      'CMD_CONTROL_PAGE': HMIProtocol.CMD_CONTROL_PAGE,
      'CMD_INITIAL_STATE': HMIProtocol.CMD_INITIAL_STATE,
      'CMD_BANKS': HMIProtocol.CMD_BANKS,
      'CMD_BANK_NEW': HMIProtocol.CMD_BANK_NEW,
      'CMD_BANK_DELETE': HMIProtocol.CMD_BANK_DELETE,
      'CMD_ADD_PBS_TO_BANK': HMIProtocol.CMD_ADD_PBS_TO_BANK,
      'CMD_REORDER_PBS_IN_BANK': HMIProtocol.CMD_REORDER_PBS_IN_BANK,
      'CMD_PEDALBOARDS': HMIProtocol.CMD_PEDALBOARDS,
      'CMD_PEDALBOARD_NAME_SET': HMIProtocol.CMD_PEDALBOARD_NAME_SET,
      'CMD_PEDALBOARD_CHANGE': HMIProtocol.CMD_PEDALBOARD_CHANGE,
      'CMD_PEDALBOARD_LOAD': HMIProtocol.CMD_PEDALBOARD_LOAD,
      'CMD_PEDALBOARD_RESET': HMIProtocol.CMD_PEDALBOARD_RESET,
      'CMD_PEDALBOARD_SAVE': HMIProtocol.CMD_PEDALBOARD_SAVE,
      'CMD_PEDALBOARD_SAVE_AS': HMIProtocol.CMD_PEDALBOARD_SAVE_AS,
      'CMD_PEDALBOARD_CLEAR': HMIProtocol.CMD_PEDALBOARD_CLEAR,
      'CMD_PEDALBOARD_DELETE': HMIProtocol.CMD_PEDALBOARD_DELETE,
      'CMD_REORDER_SSS_IN_PB': HMIProtocol.CMD_REORDER_SSS_IN_PB,
      'CMD_SNAPSHOTS': HMIProtocol.CMD_SNAPSHOTS,
      'CMD_SNAPSHOT_NAME_SET': HMIProtocol.CMD_SNAPSHOT_NAME_SET,
      'CMD_SNAPSHOTS_LOAD': HMIProtocol.CMD_SNAPSHOTS_LOAD,
      'CMD_SNAPSHOTS_SAVE': HMIProtocol.CMD_SNAPSHOTS_SAVE,
      'CMD_SNAPSHOT_SAVE_AS': HMIProtocol.CMD_SNAPSHOT_SAVE_AS,
      'CMD_SNAPSHOT_DELETE': HMIProtocol.CMD_SNAPSHOT_DELETE,
      'CMD_TUNER': HMIProtocol.CMD_TUNER,
      'CMD_TUNER_ON': HMIProtocol.CMD_TUNER_ON,
      'CMD_TUNER_OFF': HMIProtocol.CMD_TUNER_OFF,
      'CMD_TUNER_INPUT': HMIProtocol.CMD_TUNER_INPUT,
      'CMD_TUNER_REF_FREQ': HMIProtocol.CMD_TUNER_REF_FREQ,
      'CMD_RESTORE': HMIProtocol.CMD_RESTORE,
      'CMD_SCREENSHOT': HMIProtocol.CMD_SCREENSHOT,
      'CMD_RESPONSE': HMIProtocol.CMD_RESPONSE,
      'CMD_MENU_ITEM_CHANGE': HMIProtocol.CMD_MENU_ITEM_CHANGE,
      'CMD_PROFILE_LOAD': HMIProtocol.CMD_PROFILE_LOAD,
      'CMD_PROFILE_STORE': HMIProtocol.CMD_PROFILE_STORE,
      'CMD_NEXT_PAGE': HMIProtocol.CMD_NEXT_PAGE,
      'CMD_RESET_EEPROM': HMIProtocol.CMD_RESET_EEPROM,
      'CMD_DUO_BOOT': HMIProtocol.CMD_DUO_BOOT,
      'CMD_DUO_FOOT_NAVIG': HMIProtocol.CMD_DUO_FOOT_NAVIG,
      'CMD_DUO_BANK_CONFIG': HMIProtocol.CMD_DUO_BANK_CONFIG,
      'CMD_DUO_CONTROL_NEXT': HMIProtocol.CMD_DUO_CONTROL_NEXT,
      'CMD_DUO_CONTROL_INDEX_SET': HMIProtocol.CMD_DUO_CONTROL_INDEX_SET,
      'CMD_DUOX_SNAPSHOT_SAVE': HMIProtocol.CMD_DUOX_SNAPSHOT_SAVE,
      'CMD_DUOX_SNAPSHOT_LOAD': HMIProtocol.CMD_DUOX_SNAPSHOT_LOAD,
      'CMD_DUOX_SNAPSHOT_CLEAR': HMIProtocol.CMD_DUOX_SNAPSHOT_CLEAR,
      'CMD_DUOX_SET_CONTRAST': HMIProtocol.CMD_DUOX_SET_CONTRAST,
      'CMD_DUOX_EXP_OVERCURRENT': HMIProtocol.CMD_DUOX_EXP_OVERCURRENT,
      'CMD_DWARF_CONTROL_SUBPAGE': HMIProtocol.CMD_DWARF_CONTROL_SUBPAGE,
      'CMD_DWARF_PAGES_AVAILABLE': HMIProtocol.CMD_DWARF_PAGES_AVAILABLE,
    };

    for (final entry in commands.entries) {
      test(entry.key, () => expect(values[entry.key], entry.value));
    }
  });

  group('flags match mod-protocol.h', () {
    test('navigation', () {
      expect(HMIProtocol.FLAG_NAVIGATION_FACTORY, 0x1);
      expect(HMIProtocol.FLAG_NAVIGATION_READ_ONLY, 0x2);
      expect(HMIProtocol.FLAG_NAVIGATION_DIVIDER, 0x4);
      expect(HMIProtocol.FLAG_NAVIGATION_TRIAL_PLUGINS, 0x8);
    });

    test('control', () {
      expect(HMIProtocol.FLAG_CONTROL_BYPASS, 0x001);
      expect(HMIProtocol.FLAG_CONTROL_TAP_TEMPO, 0x002);
      expect(HMIProtocol.FLAG_CONTROL_ENUMERATION, 0x004);
      expect(HMIProtocol.FLAG_CONTROL_SCALE_POINTS, 0x008);
      expect(HMIProtocol.FLAG_CONTROL_TRIGGER, 0x010);
      expect(HMIProtocol.FLAG_CONTROL_TOGGLED, 0x020);
      expect(HMIProtocol.FLAG_CONTROL_LOGARITHMIC, 0x040);
      expect(HMIProtocol.FLAG_CONTROL_INTEGER, 0x080);
      expect(HMIProtocol.FLAG_CONTROL_REVERSE, 0x100);
      expect(HMIProtocol.FLAG_CONTROL_MOMENTARY, 0x200);
    });

    test('pagination', () {
      expect(HMIProtocol.FLAG_PAGINATION_PAGE_UP, 0x1);
      expect(HMIProtocol.FLAG_PAGINATION_WRAP_AROUND, 0x2);
      expect(HMIProtocol.FLAG_PAGINATION_INITIAL_REQ, 0x4);
      expect(HMIProtocol.FLAG_PAGINATION_ALT_LED_COLOR, 0x8);
    });

    test('scalepoints', () {
      expect(HMIProtocol.FLAG_SCALEPOINT_PAGINATED, 0x1);
      expect(HMIProtocol.FLAG_SCALEPOINT_WRAP_AROUND, 0x2);
      expect(HMIProtocol.FLAG_SCALEPOINT_END_PAGE, 0x4);
      expect(HMIProtocol.FLAG_SCALEPOINT_ALT_LED_COLOR, 0x8);
    });
  });

  group('menu item ids match mod-protocol.h', () {
    test('shared', () {
      expect(HMIProtocol.MENU_ID_SL_IN, 0);
      expect(HMIProtocol.MENU_ID_SL_OUT, 1);
      expect(HMIProtocol.MENU_ID_TUNER_MUTE, 2);
      expect(HMIProtocol.MENU_ID_QUICK_BYPASS, 3);
      expect(HMIProtocol.MENU_ID_PLAY_STATUS, 4);
      expect(HMIProtocol.MENU_ID_MIDI_CLK_SOURCE, 5);
      expect(HMIProtocol.MENU_ID_MIDI_CLK_SEND, 6);
      expect(HMIProtocol.MENU_ID_SNAPSHOT_PRGCHGE, 7);
      expect(HMIProtocol.MENU_ID_PB_PRGCHNGE, 8);
      expect(HMIProtocol.MENU_ID_TEMPO, 9);
      expect(HMIProtocol.MENU_ID_BEATS_PER_BAR, 10);
      expect(HMIProtocol.MENU_ID_BYPASS1, 11);
      expect(HMIProtocol.MENU_ID_BYPASS2, 12);
      expect(HMIProtocol.MENU_ID_BRIGHTNESS, 13);
      expect(HMIProtocol.MENU_ID_CURRENT_PROFILE, 14);
      expect(HMIProtocol.MENU_ID_FOOTSWITCH_NAV, 30);
      expect(HMIProtocol.MENU_ID_EXP_CV_INPUT, 40);
      expect(HMIProtocol.MENU_ID_HP_CV_OUTPUT, 41);
      expect(HMIProtocol.MENU_ID_MASTER_VOL_PORT, 42);
      expect(HMIProtocol.MENU_ID_EXP_MODE, 43);
      expect(HMIProtocol.MENU_ID_TOP, 44);
    });
  });

  group('listing requests', () {
    test('banks use the direction argument, not the pagination bitmask', () {
      expect(
        buildListingRequest(HMIProtocol.CMD_BANKS,
            dir: HMIProtocol.BANK_DIR_INIT, index: 3),
        'b 2 3',
      );
      expect(
        buildListingRequest(HMIProtocol.CMD_BANKS,
            dir: HMIProtocol.BANK_DIR_NEXT, index: 8),
        'b 1 8',
      );
      expect(
        buildListingRequest(HMIProtocol.CMD_BANKS,
            dir: HMIProtocol.BANK_DIR_PREV, index: 8),
        'b 0 8',
      );
    });

    test('pedalboards carry the bank as the last field', () {
      expect(
        buildListingRequest(HMIProtocol.CMD_PEDALBOARDS,
            dir: HMIProtocol.FLAG_PAGINATION_INITIAL_REQ, index: 0, bank: 4),
        'p 4 0 4',
      );
      expect(
        buildListingRequest(HMIProtocol.CMD_PEDALBOARDS,
            dir: HMIProtocol.FLAG_PAGINATION_PAGE_UP, index: 8, bank: 4),
        'p 1 8 4',
      );
    });

    test('snapshots take the props bitmask and the snapshot index', () {
      expect(
        buildListingRequest(HMIProtocol.CMD_SNAPSHOTS,
            dir: HMIProtocol.FLAG_PAGINATION_INITIAL_REQ, index: 0),
        'ssg 4 0',
      );
      expect(
        buildListingRequest(HMIProtocol.CMD_SNAPSHOTS,
            dir: HMIProtocol.FLAG_PAGINATION_PAGE_UP, index: 8),
        'ssg 1 8',
      );
    });

    test('anything else is rejected instead of sent as a bare command', () {
      expect(
        () => buildListingRequest(HMIProtocol.CMD_PING, dir: 0, index: 0),
        throwsArgumentError,
      );
    });
  });

  group('tokenizeHmi', () {
    test('splits on spaces', () {
      expect(tokenizeHmi('r 0 3 0 3'), ['r', '0', '3', '0', '3']);
    });

    test('keeps a quoted title with spaces in one token', () {
      expect(
        tokenizeHmi('r 0 1 0 1 2 0 "MY BOARD WITH SPACES"'),
        ['r', '0', '1', '0', '1', '2', '0', 'MY BOARD WITH SPACES'],
      );
    });

    test('unquotes empty titles (bank dividers) as an empty token', () {
      expect(tokenizeHmi('r 0 1 0 1 0 4 ""'), ['r', '0', '1', '0', '1', '0', '4', '']);
    });

    test('collapses runs of spaces like the firmware tokenizer', () {
      expect(tokenizeHmi('c   9  120'), ['c', '9', '120']);
    });
  });
}

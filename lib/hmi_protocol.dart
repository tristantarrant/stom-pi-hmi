/// Wire constants of the MOD HMI protocol.
///
/// The command names, argument layouts, flags and menu item ids mirror the
/// reference implementation: `mod-protocol.h` from mod-controller-proto (used
/// by the Dwarf firmware, mod-dwarf-controller) and the Python host schema in
/// `mod-ui/mod/mod_protocol.py`. Keep this file in sync with both.
class HMIProtocol {
  static const String CMD_PING = "pi";
  static const String CMD_SAY = "say";
  static const String CMD_LED = "l";
  static const String CMD_DISP_BRIGHTNESS = "displ_bright";
  static const String CMD_GLCD_TEXT = "glcd_text";
  static const String CMD_GLCD_DIALOG = "glcd_dialog";
  static const String CMD_GLCD_DRAW = "glcd_draw";
  static const String CMD_GUI_CONNECTED = "uc";
  static const String CMD_GUI_DISCONNECTED = "ud";
  static const String CMD_CONTROL_ADD = "a";
  static const String CMD_CONTROL_REMOVE = "d";
  static const String CMD_CONTROL_GET = "g";
  static const String CMD_CONTROL_SET = "s";
  static const String CMD_CONTROL_PARAM_SET = "cps";
  static const String CMD_FILE_PARAM_SET = "fps";
  static const String CMD_FILE_PARAM_CURRENT = "fpc";
  static const String CMD_CONTROL_PAGE = "ncp";
  static const String CMD_INITIAL_STATE = "is";
  static const String CMD_BANKS = "b";
  static const String CMD_BANK_NEW = "bn";
  static const String CMD_BANK_DELETE = "bd";
  static const String CMD_ADD_PBS_TO_BANK = "ba";
  static const String CMD_REORDER_PBS_IN_BANK = "br";
  static const String CMD_PEDALBOARDS = "p";
  static const String CMD_PEDALBOARD_NAME_SET = "pn";
  static const String CMD_PEDALBOARD_CHANGE = "pchng";
  static const String CMD_PEDALBOARD_LOAD = "pb";
  static const String CMD_PEDALBOARD_RESET = "pr";
  static const String CMD_PEDALBOARD_SAVE = "ps";
  static const String CMD_PEDALBOARD_SAVE_AS = "psa";
  static const String CMD_PEDALBOARD_CLEAR = "pcl";
  static const String CMD_PEDALBOARD_DELETE = "pbd";
  static const String CMD_REORDER_SSS_IN_PB = "sr";
  static const String CMD_SNAPSHOTS = "ssg";
  static const String CMD_SNAPSHOT_NAME_SET = "sn";
  static const String CMD_SNAPSHOTS_LOAD = "ssl";
  static const String CMD_SNAPSHOTS_SAVE = "sss";
  static const String CMD_SNAPSHOT_SAVE_AS = "ssa";
  static const String CMD_SNAPSHOT_DELETE = "ssd";
  static const String CMD_TUNER = "ts";
  static const String CMD_TUNER_ON = "tn";
  static const String CMD_TUNER_OFF = "tf";
  static const String CMD_TUNER_INPUT = "ti";
  static const String CMD_TUNER_REF_FREQ = "tr";
  static const String CMD_RESTORE = "restore";
  static const String CMD_SCREENSHOT = "screenshot";
  static const String CMD_RESPONSE = "r";
  static const String CMD_MENU_ITEM_CHANGE = "c";
  static const String CMD_PROFILE_LOAD = "upr";
  static const String CMD_PROFILE_STORE = "ups";
  static const String CMD_NEXT_PAGE = "lp";
  static const String CMD_RESET_EEPROM = "reset_eeprom";
  static const String CMD_SELFTEST_ENCODER_CLICKED = "enc_clicked";
  static const String CMD_SELFTEST_ENCODER_LEFT = "enc_left";
  static const String CMD_SELFTEST_ENCODER_RIGHT = "enc_right";
  static const String CMD_SELFTEST_BUTTON_CLICKED = "button_clicked";
  static const String CMD_SELFTEST_CHECK_CALIBRATION = "pot_call_check";
  static const String CMD_SELFTEST_CALLIBRATION_OK = "pot_call_ok";
  static const String CMD_SELFTEST_SKIP_CONTROL_ENABLE = "control_skip_enable";
  static const String CMD_SELFTEST_SKIP_CONTROL = "control_bad_skip";
  static const String CMD_SELFTEST_SAVE_POT_CALIBRATION = "save_pot_cal";
  static const String CMD_SYS_GAIN = "sys_gio";
  static const String CMD_SYS_HP_GAIN = "sys_ghp";
  static const String CMD_SYS_CVI_MODE = "sys_cvi";
  static const String CMD_SYS_EXP_MODE = "sys_exp";
  static const String CMD_SYS_CVO_MODE = "sys_cvo";
  static const String CMD_SYS_NG_CHANNEL = "sys_ngc";
  static const String CMD_SYS_NG_THRESHOLD = "sys_ngt";
  static const String CMD_SYS_NG_DECAY = "sys_ngd";
  static const String CMD_SYS_COMP_MODE = "sys_cmm";
  static const String CMD_SYS_COMP_RELEASE = "sys_cmr";
  static const String CMD_SYS_COMP_PEDALBOARD_GAIN = "sys_pbg";
  static const String CMD_SYS_AMIXER_SAVE = "sys_ams";
  static const String CMD_SYS_BT_STATUS = "sys_bts";
  static const String CMD_SYS_BT_DISCOVERY = "sys_btd";
  static const String CMD_SYS_SYSTEMCTL = "sys_ctl";
  static const String CMD_SYS_VERSION = "sys_ver";
  static const String CMD_SYS_SERIAL = "sys_ser";
  static const String CMD_SYS_USB_MODE = "sys_usb";
  static const String CMD_SYS_NOISE_REMOVAL = "sys_mnr";
  static const String CMD_SYS_REBOOT = "sys_rbt";
  static const String CMD_SYS_CHANGE_LED_BLINK = "sys_lbl";
  static const String CMD_SYS_CHANGE_LED_BRIGHTNESS = "sys_lbh";
  static const String CMD_SYS_CHANGE_NAME = "sys_nam";
  static const String CMD_SYS_CHANGE_UNIT = "sys_uni";
  static const String CMD_SYS_CHANGE_VALUE = "sys_val";
  static const String CMD_SYS_CHANGE_WIDGET_INDICATOR = "sys_ind";
  static const String CMD_SYS_LAUNCH_POPUP = "sys_pop";
  static const String CMD_SYS_PAGE_CHANGE = "sys_pch";
  static const String CMD_SYS_SUBPAGE_CHANGE = "sys_spc";
  static const String CMD_DUO_BOOT = "boot";
  static const String CMD_DUO_FOOT_NAVIG = "fn";
  static const String CMD_DUO_BANK_CONFIG = "bc";
  static const String CMD_DUO_CONTROL_NEXT = "n";
  static const String CMD_DUO_CONTROL_INDEX_SET = "si";
  static const String CMD_DUOX_BOOT = "boot";
  static const String CMD_DUOX_SNAPSHOT_SAVE = "ss";
  static const String CMD_DUOX_SNAPSHOT_LOAD = "sl";
  static const String CMD_DUOX_SNAPSHOT_CLEAR = "sc";
  static const String CMD_DUOX_PAGES_AVAILABLE = "pa";
  static const String CMD_DUOX_SET_CONTRAST = "s_contrast";
  static const String CMD_DUOX_EXP_OVERCURRENT = "exp_overcurrent";
  static const String CMD_DWARF_CONTROL_SUBPAGE = "cs";
  static const String CMD_DWARF_PAGES_AVAILABLE = "pa";

  static const int BANK_FUNC_NONE = 0;
  static const int BANK_FUNC_TRUE_BYPASS = 1;
  static const int BANK_FUNC_PEDALBOARD_NEXT = 2;
  static const int BANK_FUNC_PEDALBOARD_PREV = 3;
  static const int BANK_FUNC_COUNT = 4;

  static const int FLAG_NAVIGATION_FACTORY = 0x1;
  static const int FLAG_NAVIGATION_READ_ONLY = 0x2;
  static const int FLAG_NAVIGATION_DIVIDER = 0x4;
  static const int FLAG_NAVIGATION_TRIAL_PLUGINS = 0x8;

  static const int FLAG_CONTROL_BYPASS = 0x001;
  static const int FLAG_CONTROL_TAP_TEMPO = 0x002;
  static const int FLAG_CONTROL_ENUMERATION = 0x004;
  static const int FLAG_CONTROL_SCALE_POINTS = 0x008;
  static const int FLAG_CONTROL_TRIGGER = 0x010;
  static const int FLAG_CONTROL_TOGGLED = 0x020;
  static const int FLAG_CONTROL_LOGARITHMIC = 0x040;
  static const int FLAG_CONTROL_INTEGER = 0x080;
  static const int FLAG_CONTROL_REVERSE = 0x100;
  static const int FLAG_CONTROL_MOMENTARY = 0x200;

  static const int FLAG_PAGINATION_PAGE_UP = 0x1;
  static const int FLAG_PAGINATION_WRAP_AROUND = 0x2;
  static const int FLAG_PAGINATION_INITIAL_REQ = 0x4;
  static const int FLAG_PAGINATION_ALT_LED_COLOR = 0x8;

  static const int FLAG_SCALEPOINT_PAGINATED = 0x1;
  static const int FLAG_SCALEPOINT_WRAP_AROUND = 0x2;
  static const int FLAG_SCALEPOINT_END_PAGE = 0x4;
  static const int FLAG_SCALEPOINT_ALT_LED_COLOR = 0x8;

  static const int MENU_ID_SL_IN = 0;
  static const int MENU_ID_SL_OUT = 1;
  static const int MENU_ID_TUNER_MUTE = 2;
  // mode of the hardware footswitch bypass (0=ch1, 1=ch2, 2=both), NOT an
  // on/off state; the actual bypass state is MENU_ID_BYPASS1/2
  static const int MENU_ID_QUICK_BYPASS = 3;
  static const int MENU_ID_PLAY_STATUS = 4;
  static const int MENU_ID_MIDI_CLK_SOURCE = 5;
  static const int MENU_ID_MIDI_CLK_SEND = 6;
  static const int MENU_ID_SNAPSHOT_PRGCHGE = 7;
  static const int MENU_ID_PB_PRGCHNGE = 8;
  static const int MENU_ID_TEMPO = 9;
  static const int MENU_ID_BEATS_PER_BAR = 10;
  static const int MENU_ID_BYPASS1 = 11;
  static const int MENU_ID_BYPASS2 = 12;
  static const int MENU_ID_BRIGHTNESS = 13;
  static const int MENU_ID_CURRENT_PROFILE = 14;
  static const int MENU_ID_FOOTSWITCH_NAV = 30;
  static const int MENU_ID_EXP_CV_INPUT = 40;
  static const int MENU_ID_HP_CV_OUTPUT = 41;
  static const int MENU_ID_MASTER_VOL_PORT = 42;
  static const int MENU_ID_EXP_MODE = 43;
  static const int MENU_ID_TOP = 44;

  // Direction argument of the `b` (banks) request. Unlike `p`/`ssg` this is not
  // the pagination bitmask: the firmware sends 0/1 as a relative step and 2 as
  // "absolute, centre on the given bank" (PAGE_DIR_DOWN/UP/INIT in
  // mode_navigation.c). mod-ui also treats 0/1 as relative and anything else
  // as absolute.
  static const int BANK_DIR_PREV = 0;
  static const int BANK_DIR_NEXT = 1;
  static const int BANK_DIR_INIT = 2;
}

/// Build one of the paged listing requests.
///
/// The three requests differ in their middle argument, exactly as the Dwarf
/// firmware builds them (`request_banks_list`, `request_pedalboards`,
/// `request_snapshots` in mode_navigation.c), so keep the field order here:
///
///   `b <dir> <bank>`
///   `p <props bitmask> <pedalboard index> <bank>`
///   `ssg <props bitmask> <snapshot index>`
String buildListingRequest(
  String command, {
  required int dir,
  required int index,
  int bank = 0,
}) {
  switch (command) {
    case HMIProtocol.CMD_BANKS:
      return '${HMIProtocol.CMD_BANKS} $dir $index';
    case HMIProtocol.CMD_PEDALBOARDS:
      return '${HMIProtocol.CMD_PEDALBOARDS} $dir $index $bank';
    case HMIProtocol.CMD_SNAPSHOTS:
      return '${HMIProtocol.CMD_SNAPSHOTS} $dir $index';
  }
  throw ArgumentError.value(command, 'command', 'not a paged listing request');
}

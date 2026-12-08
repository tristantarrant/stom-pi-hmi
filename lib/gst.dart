import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// Minimal GStreamer bindings — only what [TrackPlayer] needs.
///
/// flutter-pi already links libgstreamer (it implements the audioplayers and
/// video_player plugins with it), so opening the library again just returns the
/// same handle: no extra build step, and GStreamer's own audio thread does the
/// real-time work.
class Gst {
  Gst._();

  /// `false` when libgstreamer is not loaded in this process (desktop builds
  /// without it, unit tests): the player then reports itself unavailable
  /// instead of crashing.
  static bool get available => _instance != null;

  static final GstCore? _instance = _open();

  static GstCore? _open() {
    try {
      return GstCore(DynamicLibrary.open('libgstreamer-1.0.so.0'));
    } catch (_) {
      try {
        return GstCore(DynamicLibrary.process());
      } catch (_) {
        return null;
      }
    }
  }

  static GstCore get i {
    final gst = _instance;
    if (gst == null) throw StateError('libgstreamer is not available');
    return gst;
  }

  // GStreamer constants used here.
  static const int stateNull = 1;
  static const int stateReady = 2;
  static const int statePaused = 3;
  static const int statePlaying = 4;

  static const int stateChangeSuccess = 0;
  static const int stateChangeAsync = 1;
  static const int stateChangeFailure = 2;
  static const int stateChangeNoPreroll = 3;

  static const int formatTime = 3;

  static const int messageEos = 1 << 0;
  static const int messageError = 1 << 1;

  static const int seekFlagFlush = 1 << 0;
  static const int seekFlagAccurate = 1 << 1;
}

class GstCore {
  GstCore(this.lib);

  final DynamicLibrary lib;

  late final _init = lib.lookupFunction<Void Function(Pointer<Void>, Pointer<Void>),
      void Function(Pointer<Void>, Pointer<Void>)>('gst_init');
  late final _parseLaunch = lib.lookupFunction<Pointer<Void> Function(Pointer<Utf8>, Pointer<Void>),
      Pointer<Void> Function(Pointer<Utf8>, Pointer<Void>)>('gst_parse_launch');
  late final _setState = lib.lookupFunction<Int32 Function(Pointer<Void>, Int32),
      int Function(Pointer<Void>, int)>('gst_element_set_state');
  late final _getState = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Int32>, Pointer<Int32>, Uint64),
      int Function(Pointer<Void>, Pointer<Int32>, Pointer<Int32>, int)>('gst_element_get_state');
  late final _queryPosition = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Int32, Pointer<Int64>),
      int Function(Pointer<Void>, int, Pointer<Int64>)>('gst_element_query_position');
  late final _queryDuration = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Int32, Pointer<Int64>),
      int Function(Pointer<Void>, int, Pointer<Int64>)>('gst_element_query_duration');
  late final _seekSimple = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Int32, Int32, Int64),
      int Function(Pointer<Void>, int, int, int)>('gst_element_seek_simple');
  late final _getBus = lib.lookupFunction<Pointer<Void> Function(Pointer<Void>),
      Pointer<Void> Function(Pointer<Void>)>('gst_element_get_bus');
  late final _busPopFiltered = lib.lookupFunction<
      Pointer<Void> Function(Pointer<Void>, Uint64, Int32),
      Pointer<Void> Function(Pointer<Void>, int, int)>('gst_bus_timed_pop_filtered');
  late final _messageUnref = lib.lookupFunction<Void Function(Pointer<Void>),
      void Function(Pointer<Void>)>('gst_message_unref');
  late final _objectUnref = lib.lookupFunction<Void Function(Pointer<Void>),
      void Function(Pointer<Void>)>('gst_object_unref');
  late final _binGetByName = lib.lookupFunction<
      Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>),
      Pointer<Void> Function(Pointer<Void>, Pointer<Utf8>)>('gst_bin_get_by_name');
  late final _utilSetObjectArg = lib.lookupFunction<
      Void Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>),
      void Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>('gst_util_set_object_arg');

  bool _initialised = false;

  void init() {
    if (_initialised) return;
    _init(nullptr, nullptr);
    _initialised = true;
  }

  /// Builds a pipeline from gst-launch syntax; `null` when parsing fails.
  GstPipeline? parseLaunch(String description) {
    init();
    final desc = description.toNativeUtf8();
    try {
      final ptr = _parseLaunch(desc, nullptr);
      if (ptr == nullptr) return null;
      return GstPipeline._(this, ptr);
    } finally {
      malloc.free(desc);
    }
  }
}

/// Thin wrapper around a `GstElement*` pipeline.
class GstPipeline {
  GstPipeline._(this._gst, this._ptr) {
    _bus = _gst._getBus(_ptr);
  }

  final GstCore _gst;
  final Pointer<Void> _ptr;
  Pointer<Void>? _bus;

  Pointer<Void> get bus => _bus ?? Pointer.fromAddress(0);

  void setState(int state) {
    _gst._setState(_ptr, state);
  }

  /// Polls the pending state change (never blocks the UI isolate).
  int stateChangeResult() {
    final state = malloc<Int32>();
    final pending = malloc<Int32>();
    try {
      return _gst._getState(_ptr, state, pending, 0);
    } finally {
      malloc.free(state);
      malloc.free(pending);
    }
  }

  /// Position in microseconds, `null` when the query fails.
  ///
  /// GStreamer reports GST_FORMAT_TIME in nanoseconds; the player works in
  /// microseconds like the rest of the app.
  int? position() => _queryNsToUs(_gst._queryPosition);

  int? duration() => _queryNsToUs(_gst._queryDuration);

  int? _queryNsToUs(
    int Function(Pointer<Void>, int, Pointer<Int64>) query,
  ) {
    final value = malloc<Int64>();
    try {
      if (query(_ptr, Gst.formatTime, value) == 0) return null;
      return value.value ~/ 1000;
    } finally {
      malloc.free(value);
    }
  }

  void seek(int microseconds) {
    _gst._seekSimple(_ptr, Gst.formatTime, Gst.seekFlagFlush | Gst.seekFlagAccurate,
        microseconds * 1000);
  }

  /// Sets a string property of a named element (e.g. the volume element).
  void setElementArg(String elementName, String property, String value) {
    final name = elementName.toNativeUtf8();
    final prop = property.toNativeUtf8();
    final val = value.toNativeUtf8();
    try {
      final element = _gst._binGetByName(_ptr, name);
      if (element == nullptr) return;
      try {
        _gst._utilSetObjectArg(element, prop, val);
      } finally {
        _gst._objectUnref(element);
      }
    } finally {
      malloc.free(name);
      malloc.free(prop);
      malloc.free(val);
    }
  }

  /// Pops one message of [mask] without blocking, or `null`.
  int? popMessageType(int mask) {
    final bus = _bus;
    if (bus == null) return null;
    for (final type in const [Gst.messageEos, Gst.messageError]) {
      if (mask & type == 0) continue;
      final msg = _gst._busPopFiltered(bus, 0, type);
      if (msg == nullptr) continue;
      _gst._messageUnref(msg);
      return type;
    }
    return null;
  }

  void dispose() {
    setState(Gst.stateNull);
    final bus = _bus;
    if (bus != null) {
      _gst._objectUnref(bus);
      _bus = null;
    }
    _gst._objectUnref(_ptr);
  }
}

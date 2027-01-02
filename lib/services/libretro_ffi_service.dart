import 'dart:ffi' as ffi;
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

// Standard Libretro Joypad button bit indices
class RetroButton {
  static const int b = 0;
  static const int y = 1;
  static const int select = 2;
  static const int start = 3;
  static const int up = 4;
  static const int down = 5;
  static const int left = 6;
  static const int right = 7;
  static const int a = 8;
  static const int x = 9;
  static const int l = 10;
  static const int r = 11;
  static const int l2 = 12;
  static const int r2 = 13;
  static const int l3 = 14;
  static const int r3 = 15;

  static const Map<int, String> labels = {
    up: '↑',
    down: '↓',
    left: '←',
    right: '→',
    a: 'A',
    b: 'B',
    x: 'X',
    y: 'Y',
    l: 'L1',
    r: 'R1',
    l2: 'L2',
    r2: 'R2',
    select: 'SELECT',
    start: 'START',
  };
}

/// Standard Libretro `enum retro_key` (SDL/ASCII compatible) codes for DOS / PC cores.
class RetroKey {
  static const int backspace = 8;
  static const int tab = 9;
  static const int enter = 13;
  static const int escape = 27;
  static const int space = 32;
  static const int minus = 45;
  static const int equals = 61;
  static const int delete = 127;
  static const int up = 273;
  static const int down = 274;
  static const int right = 275;
  static const int left = 276;
  static const int f1 = 282;
  static const int f2 = 283;
  static const int f3 = 284;
  static const int f4 = 285;
  static const int f5 = 286;
  static const int f6 = 287;
  static const int f7 = 288;
  static const int f8 = 289;
  static const int f9 = 290;
  static const int f10 = 291;
  static const int f11 = 292;
  static const int f12 = 293;
  static const int rshift = 303;
  static const int lshift = 304;
  static const int lctrl = 306;
  static const int lalt = 308;

  static const List<(String, int)> quickPickKeys = [
    // Common DOS / PC action & confirmation keys (金庸群俠傳 Y/N/ESC/ENTER/SPACE)
    ('ENTER', enter),
    ('SPACE', space),
    ('ESC', escape),
    ('Y', 121),
    ('N', 110),
    ('TAB', tab),
    ('BACKSPACE', backspace),
    ('DEL', delete),
    ('CTRL', lctrl),
    ('ALT', lalt),
    ('SHIFT', lshift),
    ('方向 ↑', up),
    ('方向 ↓', down),
    ('方向 ←', left),
    ('方向 →', right),
    // Full A-Z alphabet
    ('A', 97),
    ('B', 98),
    ('C', 99),
    ('D', 100),
    ('E', 101),
    ('F', 102),
    ('G', 103),
    ('H', 104),
    ('I', 105),
    ('J', 106),
    ('K', 107),
    ('L', 108),
    ('M', 109),
    ('O', 111),
    ('P', 112),
    ('Q', 113),
    ('R', 114),
    ('S', 115),
    ('T', 116),
    ('U', 117),
    ('V', 118),
    ('W', 119),
    ('X', 120),
    ('Z', 122),
    // Digits 0-9
    ('1', 49),
    ('2', 50),
    ('3', 51),
    ('4', 52),
    ('5', 53),
    ('6', 54),
    ('7', 55),
    ('8', 56),
    ('9', 57),
    ('0', 48),
    // Function keys F1-F12
    ('F1', f1),
    ('F2', f2),
    ('F3', f3),
    ('F4', f4),
    ('F5', f5),
    ('F6', f6),
    ('F7', f7),
    ('F8', f8),
    ('F9', f9),
    ('F10', f10),
    ('F11', f11),
    ('F12', f12),
  ];

  static String labelForCode(int code) {
    for (final item in quickPickKeys) {
      if (item.$2 == code) return item.$1;
    }
    if (code >= 33 && code <= 126) {
      return String.fromCharCode(code).toUpperCase();
    }
    return 'Key#$code';
  }

  /// Maps a Flutter physical/logical keyboard key to `(retroKeyCode, asciiChar)`
  /// for direct typing in DOS / Retro PC cores on Windows 11 and Android OTG keyboards.
  static (int, int)? fromFlutterKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      return (enter, 13);
    }
    if (key == LogicalKeyboardKey.space) return (space, 32);
    if (key == LogicalKeyboardKey.escape) return (escape, 27);
    if (key == LogicalKeyboardKey.tab) return (tab, 9);
    if (key == LogicalKeyboardKey.backspace) return (backspace, 8);
    if (key == LogicalKeyboardKey.delete) return (delete, 127);
    if (key == LogicalKeyboardKey.arrowUp) return (up, 0);
    if (key == LogicalKeyboardKey.arrowDown) return (down, 0);
    if (key == LogicalKeyboardKey.arrowLeft) return (left, 0);
    if (key == LogicalKeyboardKey.arrowRight) return (right, 0);
    if (key == LogicalKeyboardKey.shiftLeft) return (lshift, 0);
    if (key == LogicalKeyboardKey.shiftRight) return (rshift, 0);
    if (key == LogicalKeyboardKey.controlLeft || key == LogicalKeyboardKey.controlRight) {
      return (lctrl, 0);
    }
    if (key == LogicalKeyboardKey.altLeft || key == LogicalKeyboardKey.altRight) {
      return (lalt, 0);
    }
    if (key == LogicalKeyboardKey.f1) return (f1, 0);
    if (key == LogicalKeyboardKey.f2) return (f2, 0);
    if (key == LogicalKeyboardKey.f3) return (f3, 0);
    if (key == LogicalKeyboardKey.f4) return (f4, 0);
    if (key == LogicalKeyboardKey.f5) return (f5, 0);
    if (key == LogicalKeyboardKey.f6) return (f6, 0);
    if (key == LogicalKeyboardKey.f7) return (f7, 0);
    if (key == LogicalKeyboardKey.f8) return (f8, 0);
    if (key == LogicalKeyboardKey.f9) return (f9, 0);
    if (key == LogicalKeyboardKey.f10) return (f10, 0);
    if (key == LogicalKeyboardKey.f11) return (f11, 0);
    if (key == LogicalKeyboardKey.f12) return (f12, 0);
    if (key == LogicalKeyboardKey.minus) return (minus, 45);
    if (key == LogicalKeyboardKey.equal) return (equals, 61);
    if (key == LogicalKeyboardKey.slash) return (47, 47);
    if (key == LogicalKeyboardKey.period) return (46, 46);
    if (key == LogicalKeyboardKey.comma) return (44, 44);
    if (key == LogicalKeyboardKey.semicolon) return (59, 59);
    if (key == LogicalKeyboardKey.colon) return (58, 58);
    if (key == LogicalKeyboardKey.backslash) return (92, 92);

    final label = key.keyLabel;
    if (label.length == 1) {
      final lower = label.toLowerCase().codeUnitAt(0);
      if ((lower >= 97 && lower <= 122) || (lower >= 48 && lower <= 57)) {
        return (lower, lower);
      }
    }
    return null;
  }
}

class LibretroFfiService {
  ffi.DynamicLibrary? _lib;
  bool _nativeAvailable = false;
  String _lastError = '';

  bool get isNativeAvailable => _nativeAvailable;
  String get lastError => _lastError;

  // Function lookups
  late final int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>) _coreLoad;
  late final void Function() _coreUnload;
  late final int Function() _coreIsLoaded;
  late final ffi.Pointer<Utf8> Function() _coreGetName;
  late final ffi.Pointer<Utf8> Function() _coreGetVersion;
  late final ffi.Pointer<Utf8> Function() _coreGetExtensions;
  late final ffi.Pointer<Utf8> Function() _getLastError;
  late final int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>) _gameLoad;
  late final void Function() _gameUnload;
  late final void Function() _gameReset;
  late final void Function() _runFrame;
  late final ffi.Pointer<ffi.Uint8> Function() _videoGetRgba;
  late final int Function() _videoGetWidth;
  late final int Function() _videoGetHeight;
  late final double Function() _getFps;
  late final void Function(int, int) _setJoypadMask;
  late final void Function(int, int, int) _sendKey;
  late final void Function(int, int, int, int, int) _setMouse;
  int Function(int)? _xinputPollMask;
  void Function(int, int, int, int)? _setAnalog;
  void Function(int, int)? _setControllerDevice;
  void Function()? _clearKeyboard;
  void Function(int)? _setRewindMemoryLimit;
  int Function(int, ffi.Pointer<ffi.Uint32>, ffi.Pointer<ffi.Int16>, ffi.Pointer<ffi.Int16>,
      ffi.Pointer<ffi.Int16>, ffi.Pointer<ffi.Int16>)? _xinputPollState;
  ffi.Pointer<ffi.Uint32>? _xiMask;
  ffi.Pointer<ffi.Int16>? _xiAxes;
  late final int Function(ffi.Pointer<Utf8>) _stateSave;
  late final int Function(ffi.Pointer<Utf8>) _stateLoad;
  late final int Function(ffi.Pointer<Utf8>) _sramSave;
  late final int Function(ffi.Pointer<Utf8>) _sramLoad;
  late final void Function(int, int) _rewindConfigure;
  late final int Function() _rewindStepBack;
  late final int Function() _rewindAvailable;
  late final void Function() _cheatReset;
  late final void Function(int, int, ffi.Pointer<Utf8>) _cheatSet;
  late final int Function() _discGetCount;
  late final int Function() _discGetIndex;
  late final int Function(int) _discSwap;
  late final void Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>) _optionSet;
  late final void Function(int) _audioSetPaused;
  late final void Function(int) _audioSetMuted;
  late final void Function(double) _audioSetVolume;

  bool init() {
    if (_nativeAvailable) return true;
    try {
      if (Platform.isAndroid || Platform.isLinux) {
        _lib = ffi.DynamicLibrary.open('liblibretro_host.so');
      } else if (Platform.isWindows) {
        _lib = ffi.DynamicLibrary.open('libretro_host.dll');
      } else {
        _lastError = 'Unsupported platform for native host';
        return false;
      }

      final lib = _lib!;
      _coreLoad = lib.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>),
          int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>, ffi.Pointer<Utf8>)>('he_core_load');
      _coreUnload = lib.lookupFunction<ffi.Void Function(), void Function()>('he_core_unload');
      _coreIsLoaded = lib.lookupFunction<ffi.Int32 Function(), int Function()>('he_core_is_loaded');
      _coreGetName = lib.lookupFunction<ffi.Pointer<Utf8> Function(), ffi.Pointer<Utf8> Function()>('he_core_get_name');
      _coreGetVersion = lib.lookupFunction<ffi.Pointer<Utf8> Function(), ffi.Pointer<Utf8> Function()>('he_core_get_version');
      _coreGetExtensions = lib.lookupFunction<ffi.Pointer<Utf8> Function(), ffi.Pointer<Utf8> Function()>('he_core_get_extensions');
      _getLastError = lib.lookupFunction<ffi.Pointer<Utf8> Function(), ffi.Pointer<Utf8> Function()>('he_get_last_error');
      _gameLoad = lib.lookupFunction<
          ffi.Int32 Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>),
          int Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>)>('he_game_load');
      _gameUnload = lib.lookupFunction<ffi.Void Function(), void Function()>('he_game_unload');
      _gameReset = lib.lookupFunction<ffi.Void Function(), void Function()>('he_game_reset');
      _runFrame = lib.lookupFunction<ffi.Void Function(), void Function()>('he_run_frame');
      _videoGetRgba = lib.lookupFunction<ffi.Pointer<ffi.Uint8> Function(), ffi.Pointer<ffi.Uint8> Function()>('he_video_get_rgba_buffer');
      _videoGetWidth = lib.lookupFunction<ffi.Int32 Function(), int Function()>('he_video_get_width');
      _videoGetHeight = lib.lookupFunction<ffi.Int32 Function(), int Function()>('he_video_get_height');
      _getFps = lib.lookupFunction<ffi.Double Function(), double Function()>('he_get_fps');
      _setJoypadMask = lib.lookupFunction<ffi.Void Function(ffi.Int32, ffi.Uint32), void Function(int, int)>('he_input_set_joypad_mask');
      _sendKey = lib.lookupFunction<ffi.Void Function(ffi.Int32, ffi.Uint32, ffi.Uint32), void Function(int, int, int)>('he_input_send_key');
      _setMouse = lib.lookupFunction<ffi.Void Function(ffi.Int16, ffi.Int16, ffi.Int32, ffi.Int32, ffi.Int32), void Function(int, int, int, int, int)>('he_input_set_mouse');
      try {
        _xinputPollMask = lib.lookupFunction<ffi.Uint32 Function(ffi.Int32), int Function(int)>('he_xinput_poll_mask');
      } catch (_) {
        _xinputPollMask = null;
      }
      // Optional exports (older host builds may lack them): keep backward compatible.
      try {
        _setAnalog = lib.lookupFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Int16, ffi.Int16),
            void Function(int, int, int, int)>('he_input_set_analog');
      } catch (_) {
        _setAnalog = null;
      }
      try {
        _setControllerDevice = lib.lookupFunction<ffi.Void Function(ffi.Int32, ffi.Uint32),
            void Function(int, int)>('he_input_set_controller_device');
      } catch (_) {
        _setControllerDevice = null;
      }
      try {
        _clearKeyboard = lib.lookupFunction<ffi.Void Function(), void Function()>('he_input_clear_keyboard');
      } catch (_) {
        _clearKeyboard = null;
      }
      try {
        _setRewindMemoryLimit = lib.lookupFunction<ffi.Void Function(ffi.Int32), void Function(int)>(
            'he_rewind_set_memory_limit_mb');
      } catch (_) {
        _setRewindMemoryLimit = null;
      }
      try {
        _xinputPollState = lib.lookupFunction<
            ffi.Int32 Function(ffi.Int32, ffi.Pointer<ffi.Uint32>, ffi.Pointer<ffi.Int16>,
                ffi.Pointer<ffi.Int16>, ffi.Pointer<ffi.Int16>, ffi.Pointer<ffi.Int16>),
            int Function(int, ffi.Pointer<ffi.Uint32>, ffi.Pointer<ffi.Int16>, ffi.Pointer<ffi.Int16>,
                ffi.Pointer<ffi.Int16>, ffi.Pointer<ffi.Int16>)>('he_xinput_poll_state');
        _xiMask ??= calloc<ffi.Uint32>();
        _xiAxes ??= calloc<ffi.Int16>(4);
      } catch (_) {
        _xinputPollState = null;
      }
      _stateSave = lib.lookupFunction<ffi.Int32 Function(ffi.Pointer<Utf8>), int Function(ffi.Pointer<Utf8>)>('he_state_save_to_file');
      _stateLoad = lib.lookupFunction<ffi.Int32 Function(ffi.Pointer<Utf8>), int Function(ffi.Pointer<Utf8>)>('he_state_load_from_file');
      _sramSave = lib.lookupFunction<ffi.Int32 Function(ffi.Pointer<Utf8>), int Function(ffi.Pointer<Utf8>)>('he_sram_save_to_file');
      _sramLoad = lib.lookupFunction<ffi.Int32 Function(ffi.Pointer<Utf8>), int Function(ffi.Pointer<Utf8>)>('he_sram_load_from_file');
      _rewindConfigure = lib.lookupFunction<ffi.Void Function(ffi.Int32, ffi.Int32), void Function(int, int)>('he_rewind_configure');
      _rewindStepBack = lib.lookupFunction<ffi.Int32 Function(), int Function()>('he_rewind_step_back');
      _rewindAvailable = lib.lookupFunction<ffi.Int32 Function(), int Function()>('he_rewind_available_slots');
      _cheatReset = lib.lookupFunction<ffi.Void Function(), void Function()>('he_cheat_reset');
      _cheatSet = lib.lookupFunction<ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Pointer<Utf8>), void Function(int, int, ffi.Pointer<Utf8>)>('he_cheat_set');
      _discGetCount = lib.lookupFunction<ffi.Int32 Function(), int Function()>('he_disc_get_count');
      _discGetIndex = lib.lookupFunction<ffi.Int32 Function(), int Function()>('he_disc_get_index');
      _discSwap = lib.lookupFunction<ffi.Int32 Function(ffi.Int32), int Function(int)>('he_disc_swap');
      _optionSet = lib.lookupFunction<ffi.Void Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>), void Function(ffi.Pointer<Utf8>, ffi.Pointer<Utf8>)>('he_option_set');
      _audioSetPaused = lib.lookupFunction<ffi.Void Function(ffi.Int32), void Function(int)>('he_audio_set_paused');
      _audioSetMuted = lib.lookupFunction<ffi.Void Function(ffi.Int32), void Function(int)>('he_audio_set_muted');
      _audioSetVolume = lib.lookupFunction<ffi.Void Function(ffi.Float), void Function(double)>('he_audio_set_volume');

      _nativeAvailable = true;
      return true;
    } catch (e) {
      _lastError = e.toString();
      _nativeAvailable = false;
      return false;
    }
  }

  bool loadCore(String corePath, String systemDir, String saveDir) {
    if (!init()) return false;
    final pCore = corePath.toNativeUtf8();
    final pSys = systemDir.toNativeUtf8();
    final pSave = saveDir.toNativeUtf8();
    try {
      final rc = _coreLoad(pCore, pSys, pSave);
      if (rc != 0) {
        _lastError = _getLastError().toDartString();
      }
      return rc == 0;
    } finally {
      calloc.free(pCore);
      calloc.free(pSys);
      calloc.free(pSave);
    }
  }

  void unloadCore() {
    if (_nativeAvailable) _coreUnload();
  }

  bool get isCoreLoaded => _nativeAvailable && _coreIsLoaded() == 1;
  String get coreName => _nativeAvailable ? _coreGetName().toDartString() : 'Built-in Test Core';
  String get coreVersion => _nativeAvailable ? _coreGetVersion().toDartString() : '1.0';
  String get coreExtensions => _nativeAvailable ? _coreGetExtensions().toDartString() : '';

  bool loadGame(String romPath, {String? ipsPatchPath}) {
    if (!isCoreLoaded) return false;
    final pRom = romPath.toNativeUtf8();
    final pIps = (ipsPatchPath ?? '').toNativeUtf8();
    try {
      final rc = _gameLoad(pRom, pIps);
      if (rc != 0) _lastError = _getLastError().toDartString();
      return rc == 0;
    } finally {
      calloc.free(pRom);
      calloc.free(pIps);
    }
  }

  void unloadGame() {
    if (_nativeAvailable) _gameUnload();
  }

  void resetGame() {
    if (_nativeAvailable) _gameReset();
  }

  void runFrame() {
    if (_nativeAvailable) _runFrame();
  }

  Uint8List? copyRgbaFrame() {
    if (!_nativeAvailable) return null;
    final w = _videoGetWidth();
    final h = _videoGetHeight();
    if (w <= 0 || h <= 0) return null;
    final ptr = _videoGetRgba();
    if (ptr == ffi.nullptr) return null;
    return Uint8List.fromList(ptr.asTypedList(w * h * 4));
  }

  int get videoWidth => _nativeAvailable ? _videoGetWidth() : 0;
  int get videoHeight => _nativeAvailable ? _videoGetHeight() : 0;
  double get fps => _nativeAvailable ? _getFps() : 60.0;

  void setJoypadMask(int port, int mask) {
    if (_nativeAvailable) _setJoypadMask(port, mask);
  }

  void sendKey(bool down, int retroKeyCode, {int character = 0}) {
    if (_nativeAvailable) {
      _sendKey(down ? 1 : 0, retroKeyCode, character);
    }
  }

  void setMouse({
    int dx = 0,
    int dy = 0,
    int left = -1,
    int right = -1,
    int middle = -1,
  }) {
    if (_nativeAvailable) {
      _setMouse(dx, dy, left, right, middle);
    }
  }

  void setAnalog(int port, int stickIndex, int x, int y) {
    if (_nativeAvailable) _setAnalog?.call(port, stickIndex, x, y);
  }

  /// RETRO_DEVICE_JOYPAD = 1, RETRO_DEVICE_ANALOG = 5.
  void setControllerDevice(int port, int device) {
    if (_nativeAvailable) _setControllerDevice?.call(port, device);
  }

  /// Releases every held keyboard key inside the core and drops pending key state.
  void clearKeyboard() {
    if (_nativeAvailable) _clearKeyboard?.call();
  }

  void setRewindMemoryLimitMb(int mb) {
    if (_nativeAvailable) _setRewindMemoryLimit?.call(mb);
  }

  /// Windows XInput snapshot (buttons + both analog sticks). Returns null when unavailable
  /// or when no controller is connected on [port].
  ({int mask, int lx, int ly, int rx, int ry})? pollXInputState(int port) {
    final fn = _xinputPollState;
    final m = _xiMask;
    final a = _xiAxes;
    if (!_nativeAvailable || fn == null || m == null || a == null) return null;
    final ok = fn(port, m, a, a + 1, a + 2, a + 3);
    if (ok == 0) return null;
    return (mask: m.value, lx: a[0], ly: a[1], rx: a[2], ry: a[3]);
  }

  int pollXInputMask(int port) {
    if (!_nativeAvailable || _xinputPollMask == null) return 0;
    return _xinputPollMask!(port);
  }

  bool saveState(String path) {
    if (!isCoreLoaded) return false;
    final p = path.toNativeUtf8();
    try {
      return _stateSave(p) == 0;
    } finally {
      calloc.free(p);
    }
  }

  bool loadState(String path) {
    if (!isCoreLoaded) return false;
    final p = path.toNativeUtf8();
    try {
      return _stateLoad(p) == 0;
    } finally {
      calloc.free(p);
    }
  }

  bool saveSram(String path) {
    if (!isCoreLoaded) return false;
    final p = path.toNativeUtf8();
    try {
      return _sramSave(p) >= 0;
    } finally {
      calloc.free(p);
    }
  }

  bool loadSram(String path) {
    if (!isCoreLoaded) return false;
    final p = path.toNativeUtf8();
    try {
      return _sramLoad(p) >= 0;
    } finally {
      calloc.free(p);
    }
  }

  void configureRewind({required bool enabled, int maxSlots = 120}) {
    if (_nativeAvailable) _rewindConfigure(enabled ? 1 : 0, maxSlots);
  }

  bool rewindStepBack() => _nativeAvailable && _rewindStepBack() == 0;
  int get rewindAvailableSlots => _nativeAvailable ? _rewindAvailable() : 0;

  void applyCheats(List<({String code, bool enabled})> cheats) {
    if (!isCoreLoaded) return;
    _cheatReset();
    for (var i = 0; i < cheats.length; i++) {
      final p = cheats[i].code.toNativeUtf8();
      try {
        _cheatSet(i, cheats[i].enabled ? 1 : 0, p);
      } finally {
        calloc.free(p);
      }
    }
  }

  int get discCount => _nativeAvailable ? _discGetCount() : 1;
  int get discIndex => _nativeAvailable ? _discGetIndex() : 0;
  bool swapDisc(int index) => _nativeAvailable && _discSwap(index) == 0;

  void setCoreOption(String key, String value) {
    if (!_nativeAvailable) return;
    final pk = key.toNativeUtf8();
    final pv = value.toNativeUtf8();
    try {
      _optionSet(pk, pv);
    } finally {
      calloc.free(pk);
      calloc.free(pv);
    }
  }

  void setAudioPaused(bool paused) {
    if (_nativeAvailable) _audioSetPaused(paused ? 1 : 0);
  }

  void setAudioMuted(bool muted) {
    if (_nativeAvailable) _audioSetMuted(muted ? 1 : 0);
  }

  void setAudioVolume(double volume) {
    if (_nativeAvailable) _audioSetVolume(volume.clamp(0.0, 1.0));
  }
}

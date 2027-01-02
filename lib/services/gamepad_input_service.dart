import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'libretro_ffi_service.dart';

class GamepadButtonEvent {
  const GamepadButtonEvent({
    required this.button,
    required this.down,
    required this.label,
    this.deviceName = 'Gamepad',
  });

  /// Canonical button id: up, down, left, right, a, b, x, y, l, r, l2, r2, select, start, l3, r3
  final String button;
  final bool down;
  final String label;
  final String deviceName;
}

/// Analog stick snapshot. Values are in the libretro range -32767..32767
/// (positive Y is down). Left stick = (lx, ly), right stick = (rx, ry).
class GamepadAnalogEvent {
  const GamepadAnalogEvent({
    required this.lx,
    required this.ly,
    required this.rx,
    required this.ry,
    this.deviceId = 0,
    this.deviceName = 'Gamepad',
  });

  final int lx;
  final int ly;
  final int rx;
  final int ry;
  final int deviceId;
  final String deviceName;
}

/// Unified physical USB / Bluetooth gamepad input service across:
/// - Android native `EventChannel` (`KeyEvent` + `MotionEvent` triggers/hat/stick)
/// - Windows 11 native XInput polling via `libretro_host.dll` (`he_xinput_poll_mask`)
/// - Flutter `LogicalKeyboardKey.gameButton*` normalization fallback
class GamepadInputService {
  GamepadInputService._();
  static final GamepadInputService instance = GamepadInputService._();

  static const MethodChannel _bridgeChannel =
      MethodChannel('com.handheld.handheld_emulator/pc_bridge');
  static const EventChannel _gamepadEventsChannel =
      EventChannel('com.handheld.handheld_emulator/gamepad_events');

  /// Standard 16 canonical gamepad buttons: (id, shortLabel, RetroButton bit)
  static const List<(String, String, int)> standardButtons = [
    ('up', '↑', RetroButton.up),
    ('down', '↓', RetroButton.down),
    ('left', '←', RetroButton.left),
    ('right', '→', RetroButton.right),
    ('a', 'A', RetroButton.a),
    ('b', 'B', RetroButton.b),
    ('x', 'X', RetroButton.x),
    ('y', 'Y', RetroButton.y),
    ('l', 'L1', RetroButton.l),
    ('r', 'R1', RetroButton.r),
    ('l2', 'L2', RetroButton.l2),
    ('r2', 'R2', RetroButton.r2),
    ('select', 'SELECT', RetroButton.select),
    ('start', 'START', RetroButton.start),
    ('l3', 'L3', RetroButton.l3),
    ('r3', 'R3', RetroButton.r3),
  ];

  static String displayLabelForButton(String? button) {
    if (button == null || button.isEmpty) return '未綁定';
    for (final item in standardButtons) {
      if (item.$1 == button) return '手把 ${item.$2}';
    }
    return '手把 ${button.toUpperCase()}';
  }

  /// Normalizes Flutter `LogicalKeyboardKey.gameButton*` into our canonical button IDs
  /// (covers Logitech F310 XInput/DirectInput, Xbox, DualSense, 8BitDo, etc.).
  static String? buttonFromFlutterKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.gameButtonA || key == LogicalKeyboardKey.gameButton1) {
      return 'a';
    }
    if (key == LogicalKeyboardKey.gameButtonB || key == LogicalKeyboardKey.gameButton2) {
      return 'b';
    }
    if (key == LogicalKeyboardKey.gameButtonX || key == LogicalKeyboardKey.gameButton3) {
      return 'x';
    }
    if (key == LogicalKeyboardKey.gameButtonY || key == LogicalKeyboardKey.gameButton4) {
      return 'y';
    }
    if (key == LogicalKeyboardKey.gameButtonLeft1 || key == LogicalKeyboardKey.gameButton5) {
      return 'l';
    }
    if (key == LogicalKeyboardKey.gameButtonRight1 || key == LogicalKeyboardKey.gameButton6) {
      return 'r';
    }
    if (key == LogicalKeyboardKey.gameButtonLeft2 || key == LogicalKeyboardKey.gameButton7) {
      return 'l2';
    }
    if (key == LogicalKeyboardKey.gameButtonRight2 || key == LogicalKeyboardKey.gameButton8) {
      return 'r2';
    }
    if (key == LogicalKeyboardKey.gameButtonSelect || key == LogicalKeyboardKey.gameButton9) {
      return 'select';
    }
    if (key == LogicalKeyboardKey.gameButtonStart || key == LogicalKeyboardKey.gameButton10) {
      return 'start';
    }
    if (key == LogicalKeyboardKey.gameButtonThumbLeft || key == LogicalKeyboardKey.gameButton11) {
      return 'l3';
    }
    if (key == LogicalKeyboardKey.gameButtonThumbRight || key == LogicalKeyboardKey.gameButton12) {
      return 'r3';
    }
    return null;
  }

  final StreamController<GamepadButtonEvent> _controller =
      StreamController<GamepadButtonEvent>.broadcast();

  Stream<GamepadButtonEvent> get events => _controller.stream;

  final StreamController<GamepadAnalogEvent> _analogController =
      StreamController<GamepadAnalogEvent>.broadcast();

  /// Analog stick updates (Android `type: 'analog'` events, Windows XInput polling).
  Stream<GamepadAnalogEvent> get analogEvents => _analogController.stream;

  int _captureRefCount = 0;
  StreamSubscription<dynamic>? _androidSub;
  Timer? _windowsPollTimer;
  int _lastWindowsMask = 0;
  List<int> _lastWindowsSticks = const [0, 0, 0, 0];
  LibretroFfiService? _ffi;

  Future<void> acquireCapture({LibretroFfiService? ffi}) async {
    if (ffi != null) _ffi = ffi;
    _captureRefCount++;
    if (_captureRefCount == 1) {
      _startNativeListeners();
      if (Platform.isAndroid) {
        try {
          await _bridgeChannel.invokeMethod<bool>('setGamepadCapture', {'enabled': true});
        } catch (_) {}
      }
    }
  }

  Future<void> releaseCapture() async {
    if (_captureRefCount <= 0) return;
    _captureRefCount--;
    if (_captureRefCount == 0) {
      _stopNativeListeners();
      if (Platform.isAndroid) {
        try {
          await _bridgeChannel.invokeMethod<bool>('setGamepadCapture', {'enabled': false});
        } catch (_) {}
      }
    }
  }

  void _startNativeListeners() {
    if (Platform.isAndroid && _androidSub == null) {
      try {
        _androidSub = _gamepadEventsChannel.receiveBroadcastStream().listen(
          (dynamic raw) {
            if (raw is Map) {
              if (raw['type'] == 'analog') {
                int asInt(Object? v) => v is num ? v.toInt() : 0;
                _analogController.add(GamepadAnalogEvent(
                  lx: asInt(raw['lx']),
                  ly: asInt(raw['ly']),
                  rx: asInt(raw['rx']),
                  ry: asInt(raw['ry']),
                  deviceId: asInt(raw['deviceId']),
                  deviceName: raw['deviceName']?.toString() ?? 'Gamepad',
                ));
                return;
              }
              final button = raw['button']?.toString() ?? '';
              final down = raw['down'] == true;
              final label = raw['label']?.toString() ?? button.toUpperCase();
              final devName = raw['deviceName']?.toString() ?? 'Gamepad';
              if (button.isNotEmpty) {
                _controller.add(GamepadButtonEvent(
                  button: button,
                  down: down,
                  label: label,
                  deviceName: devName,
                ));
              }
            }
          },
          onError: (_) {},
        );
      } catch (_) {}
    }

    if (Platform.isWindows && _windowsPollTimer == null) {
      _lastWindowsMask = 0;
      _lastWindowsSticks = const [0, 0, 0, 0];
      _windowsPollTimer = Timer.periodic(const Duration(milliseconds: 16), (_) {
        final ffi = _ffi;
        if (ffi == null) return;
        if (!ffi.isNativeAvailable) {
          ffi.init();
        }
        if (!ffi.isNativeAvailable) return;
        final dynamic state = ffi.pollXInputState(0);
        if (state == null) return;
        final int mask = state.mask as int;
        final int lx = state.lx as int;
        final int ly = state.ly as int;
        final int rx = state.rx as int;
        final int ry = state.ry as int;
        if (lx != _lastWindowsSticks[0] ||
            ly != _lastWindowsSticks[1] ||
            rx != _lastWindowsSticks[2] ||
            ry != _lastWindowsSticks[3]) {
          _lastWindowsSticks = [lx, ly, rx, ry];
          _analogController.add(GamepadAnalogEvent(
            lx: lx,
            ly: ly,
            rx: rx,
            ry: ry,
            deviceName: 'XInput Gamepad',
          ));
        }
        if (mask == _lastWindowsMask) return;
        final changed = mask ^ _lastWindowsMask;
        _lastWindowsMask = mask;
        for (final item in standardButtons) {
          final bitMask = 1 << item.$3;
          if ((changed & bitMask) != 0) {
            final down = (mask & bitMask) != 0;
            _controller.add(GamepadButtonEvent(
              button: item.$1,
              down: down,
              label: 'XINPUT_${item.$2}',
              deviceName: 'XInput Gamepad',
            ));
          }
        }
      });
    }
  }

  void _stopNativeListeners() {
    _androidSub?.cancel();
    _androidSub = null;
    _windowsPollTimer?.cancel();
    _windowsPollTimer = null;
    _lastWindowsMask = 0;
    _lastWindowsSticks = const [0, 0, 0, 0];
  }
}

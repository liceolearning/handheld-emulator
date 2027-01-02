import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/console_system.dart';
import '../models/emulator_models.dart';
import '../services/app_controller.dart';
import '../services/atomic_file.dart';
import '../services/gamepad_input_service.dart';
import '../services/libretro_ffi_service.dart';
import '../services/netplay_service.dart';
import '../widgets/virtual_keyboard_overlay.dart';
import 'netplay_screen.dart';
import 'tools_screens.dart';

class GamePlayScreen extends StatefulWidget {
  const GamePlayScreen({
    super.key,
    required this.controller,
    required this.game,
    this.allowDemoFallback = false,
  });

  final AppController controller;
  final GameEntry game;
  final bool allowDemoFallback;

  @override
  State<GamePlayScreen> createState() => _GamePlayScreenState();
}

class _GamePlayScreenState extends State<GamePlayScreen> with WidgetsBindingObserver {
  final FocusNode _keyboardFocus = FocusNode();
  StreamSubscription<GamepadButtonEvent>? _gamepadSub;
  StreamSubscription<GamepadAnalogEvent>? _analogSub;
  Timer? _frameTimer;
  Timer? _turboTimer;
  bool _timersStarted = false;
  bool _isAppBackgrounded = false;
  // Latest analog stick state per physical device id (libretro range -32767..32767).
  final Map<int, GamepadAnalogEvent> _analogByDevice = {};

  /// Consoles whose cores expect RETRO_DEVICE_ANALOG on port 0 (sticks matter).
  static const Set<String> _analogConsoles = {
    'ps1',
    'n64',
    'saturn',
    'psp',
    'dc',
    'prboom',
  };
  static const int _retroDeviceAnalog = 5;
  static const int _stickDpadThreshold = 14000;
  Timer? _sramAutoSaveTimer;
  bool _exiting = false;
  bool _sramFlushedOnExit = false;

  bool _isPaused = false;
  bool _isMuted = false;
  bool _isRewinding = false;
  bool _showFps = false;
  bool _showVirtualKeyboard = false;
  bool _showMouseCursor = false;
  Offset _mouseCursorNorm = const Offset(0.82, 0.80);
  bool _mouseClicking = false;
  bool _swapDualScreen = false;
  int _speedMultiplier = 1; // 1x, 2x, 4x
  int _inputPort = 0; // 0..3 -> 1P..4P
  int _activeDiscIndex = 0;
  VideoFilterMode _filter = VideoFilterMode.nearest;
  ScreenAspectMode _aspectMode = ScreenAspectMode.fitOriginal;

  // Native core state
  bool _usingNativeCore = false;
  String? _bootErrorMessage;
  ui.Image? _nativeFrameImage;
  int _joypadMask = 0;
  final Set<String> _heldActions = {}; // Active pressed gamepad actions (virtual + physical)
  bool _turboPhase = false;
  int _lastTurboIntervalMs = 65;

  // Built-in interactive retro test core state
  double _shipX = 0.5;
  double _shipY = 0.72;
  int _score = 0;
  int _tick = 0;
  double _starSeed = 1.0;
  final List<Map<String, dynamic>> _demoRewindRing = [];

  int _fpsCounter = 0;
  int _displayFps = 60;
  DateTime _lastFpsTick = DateTime.now();

  ConsoleSystem get _console => ConsoleCatalog.byId(widget.game.consoleId);

  bool get _isComputerOrDos =>
      _console.id == 'dos' ||
      _console.id == 'pc_win' ||
      _console.category == 'computer' ||
      _console.id == 'scummvm';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _showFps = widget.controller.settings.showFps;
    _filter = widget.controller.settings.videoFilter;
    _showVirtualKeyboard = _isComputerOrDos;
    _showMouseCursor = _isComputerOrDos;
    if (_console.isDualScreen) {
      _aspectMode = ScreenAspectMode.dualTopBottom;
    }
    if (!widget.game.isBuiltInDemo) {
      widget.controller.markGameLaunched(widget.game);
    }
    widget.controller.netplayService.onReceiveStateSync = _applyNetplayStateSync;
    widget.controller.applySystemOrientation();
    unawaited(GamepadInputService.instance.acquireCapture(ffi: widget.controller.ffiService));
    _gamepadSub = GamepadInputService.instance.events.listen((ev) {
      if (!mounted) return;
      // Button-up events must always get through (even while paused / backgrounded)
      // so a button released during the menu never stays stuck after resume.
      if (ev.down && (_isPaused || _isAppBackgrounded)) return;
      _handleGamepadButton(ev.button, ev.down);
    });
    _analogSub = GamepadInputService.instance.analogEvents.listen((ev) {
      if (!mounted) return;
      if (ev.lx == 0 && ev.ly == 0 && ev.rx == 0 && ev.ry == 0) {
        _analogByDevice.remove(ev.deviceId);
      } else {
        _analogByDevice[ev.deviceId] = ev;
      }
    });
    _bootEngine();
  }

  Future<void> _applyNetplayStateSync(Uint8List bytes) async {
    if (!_usingNativeCore || bytes.isEmpty) return;
    final tmp = File('${widget.controller.savesDir.path}/_netplay_sync.state');
    await tmp.writeAsBytes(bytes, flush: true);
    widget.controller.ffiService.loadState(tmp.path);
  }

  void _nudgeMouseCursor(double dx, double dy) {
    final nextX = (_mouseCursorNorm.dx + dx / 360.0).clamp(0.0, 1.0);
    final nextY = (_mouseCursorNorm.dy + dy / 260.0).clamp(0.0, 1.0);
    _mouseCursorNorm = Offset(nextX, nextY);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      if (state != AppLifecycleState.detached) {
        _enterBackground();
      }
      if (_usingNativeCore) {
        widget.controller.ffiService.setAudioPaused(true);
      }
      if (_bootErrorMessage == null) {
        // Synchronously flush SRAM to a temp file and atomically replace before OS kills process.
        unawaited(_flushSram(syncToCloud: true));
      }
    } else if (state == AppLifecycleState.resumed) {
      _leaveBackground();
    }
  }

  /// Stops the emulation/turbo timers and audio while the app is not in the foreground,
  /// and releases every held input so nothing stays stuck across the transition.
  void _enterBackground() {
    if (_isAppBackgrounded) return;
    _isAppBackgrounded = true;
    _frameTimer?.cancel();
    _frameTimer = null;
    _turboTimer?.cancel();
    _turboTimer = null;
    _releaseAllActiveInputs();
    if (_usingNativeCore) {
      widget.controller.ffiService.setAudioPaused(true);
    }
  }

  void _leaveBackground() {
    if (!_isAppBackgrounded) return;
    _isAppBackgrounded = false;
    if (_exiting || !mounted) return;
    if (_timersStarted) _startFrameAndTurboTimers();
    if (_usingNativeCore) {
      // Keep audio paused when the quick menu is open.
      widget.controller.ffiService.setAudioPaused(_isPaused);
    }
  }

  /// Releases every held input source: joypad mask, held actions/turbo, running macros,
  /// keyboard keys, mouse buttons, analog sticks and on-screen pointer state.
  void _releaseAllActiveInputs() {
    _joypadMask = 0;
    _heldActions.clear();
    _macroRunToken++; // cancels any in-flight macro sequence
    _analogByDevice.clear();
    _mouseClicking = false;
    if (_isRewinding) _isRewinding = false;
    if (_usingNativeCore) {
      final ffi = widget.controller.ffiService;
      for (var port = 0; port < 4; port++) {
        ffi.setJoypadMask(port, 0);
      }
      if (_isAnalogConsole) {
        for (var port = 0; port < 4; port++) {
          ffi.setAnalog(port, 0, 0, 0);
          ffi.setAnalog(port, 1, 0, 0);
        }
      }
      ffi.clearKeyboard();
      ffi.setMouse(left: 0, right: 0, middle: 0);
    }
  }

  bool get _isAnalogConsole => _analogConsoles.contains(widget.game.consoleId);

  void _toggleMute() {
    setState(() => _isMuted = !_isMuted);
    widget.controller.ffiService.setAudioMuted(_isMuted);
  }

  void _bootEngine() {
    if (widget.game.isBuiltInDemo) {
      _startTimers();
      return;
    }

    final diag = widget.controller.diagnoseGame(widget.game);
    if (diag.hasBlockingIssue) {
      if (!widget.allowDemoFallback) {
        _bootErrorMessage = diag.reasons.join('\n\n');
      }
      _startTimers();
      return;
    }

    final ffi = widget.controller.ffiService;
    final corePath = diag.resolvedCorePath!;

    final loadedCore = ffi.loadCore(
      corePath,
      widget.controller.biosDir.path,
      widget.controller.savesDir.path,
    );
    if (!loadedCore) {
      _bootErrorMessage =
          '合規核心載入失敗：\n${ffi.lastError}\n\n可能原因：此核心與裝置 CPU 架構不相容、核心檔案損毀，或缺乏相依動態庫。';
      _startTimers();
      return;
    }

    final coreSpec = widget.controller.resolveSelectedCoreSpec(widget.game);
    final effectiveRomPath = coreSpec.supportsNoGame
        ? ''
        : widget.controller.prepareRomPathForCore(widget.game, ffi.coreExtensions);
    final loadedGame = ffi.loadGame(
      effectiveRomPath,
      ipsPatchPath: widget.game.ipsPatchPath,
    );
    if (!loadedGame) {
      final biosNote = _console.requiresBios
          ? '\n\n提醒：${_console.shortName} 通常需要自備主機 BIOS（${_console.biosHints.join("、")}），請確認已匯入 BIOS 並檢查 ROM 副檔名是否正確。'
          : '\n\n可能原因：ROM 檔案損毀、解壓縮格式不符，或與所選主機分類不匹配。';
      _bootErrorMessage = '核心拒絕載入此 ROM：\n${ffi.lastError}$biosNote';
      _startTimers();
      return;
    }

    _usingNativeCore = true;
    ffi.setAudioMuted(_isMuted);
    ffi.setAudioPaused(false);
    if (_isAnalogConsole) {
      ffi.setControllerDevice(0, _retroDeviceAnalog);
    }
    ffi.setRewindMemoryLimitMb(Platform.isAndroid ? 64 : 128);
    ffi.configureRewind(enabled: widget.controller.settings.enableRewind);
    final sramFile = widget.controller.getLocalSaveFile(
      widget.game.consoleId,
      widget.game.romHash,
      SaveSlotRecord.sramSlot,
    );
    if (sramFile.existsSync()) {
      ffi.loadSram(sramFile.path);
    }
    _applyGameCheats();
    _startTimers();
  }

  void _startFrameAndTurboTimers() {
    final profile = widget.controller.resolveControlProfile(widget.game.romHash);
    _lastTurboIntervalMs = profile.turboIntervalMs;
    _turboTimer?.cancel();
    _turboTimer = Timer.periodic(
      Duration(milliseconds: _lastTurboIntervalMs.clamp(35, 150)),
      (_) => _turboPhase = !_turboPhase,
    );
    _frameTimer?.cancel();
    _frameTimer = Timer.periodic(const Duration(milliseconds: 16), (_) => _onTick());
  }

  void _startTimers() {
    _timersStarted = true;
    // If the app is currently backgrounded, timers are (re)started on resume.
    if (!_isAppBackgrounded) _startFrameAndTurboTimers();
    _sramAutoSaveTimer?.cancel();
    _sramAutoSaveTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!_isPaused && _bootErrorMessage == null && !_exiting) {
        unawaited(_flushSram(syncToCloud: false));
      }
    });
  }

  void _applyGameCheats() {
    if (!_usingNativeCore) return;
    final list = widget.controller.cheatsForGame(widget.game.romHash);
    widget.controller.ffiService.applyCheats(
      list.map((c) => (code: c.code, enabled: c.enabled)).toList(),
    );
  }

  void _onTick() {
    if (!mounted) return;
    if (_usingNativeCore) {
      widget.controller.ffiService.setAudioPaused(_isPaused);
    }
    if (_isPaused || _isAppBackgrounded) return;
    if (_bootErrorMessage != null) return;

    final profile = widget.controller.resolveControlProfile(widget.game.romHash);
    if (profile.turboIntervalMs != _lastTurboIntervalMs) {
      _lastTurboIntervalMs = profile.turboIntervalMs;
      _turboTimer?.cancel();
      _turboTimer = Timer.periodic(
        Duration(milliseconds: _lastTurboIntervalMs.clamp(35, 150)),
        (_) => _turboPhase = !_turboPhase,
      );
    }

    final cfg = widget.controller.getPadConfig(widget.game.consoleId);
    final ffi = widget.controller.ffiService;

    // Combine Single/Turbo (from both ControlMappingProfile and VirtualPadConfig)
    // and dispatch any Gamepad -> Virtual Keyboard / Virtual Mouse mappings!
    var effectiveMask = _joypadMask;
    final analogConsole = _isAnalogConsole;
    final lx = _aggregateStickAxis((e) => e.lx);
    final ly = _aggregateStickAxis((e) => e.ly);
    final rx = _aggregateStickAxis((e) => e.rx);
    final ry = _aggregateStickAxis((e) => e.ry);
    if (!analogConsole) {
      // Non-analog consoles: left stick behaves as a D-pad.
      if (lx < -_stickDpadThreshold) effectiveMask |= 1 << RetroButton.left;
      if (lx > _stickDpadThreshold) effectiveMask |= 1 << RetroButton.right;
      if (ly < -_stickDpadThreshold) effectiveMask |= 1 << RetroButton.up;
      if (ly > _stickDpadThreshold) effectiveMask |= 1 << RetroButton.down;
    }
    var mouseDx = 0;
    var mouseDy = 0;

    for (final actionKey in _heldActions) {
      final target = profile.targetForAction(actionKey);
      final isTurbo = profile.isTurbo(actionKey);
      final activeNow = !isTurbo || _turboPhase;

      if (target.type == ButtonOutputTargetType.keyboard) {
        if (isTurbo) {
          ffi.sendKey(
            activeNow,
            target.retroKeyCode,
            character: target.retroKeyCode < 128 ? target.retroKeyCode : 0,
          );
        }
      } else if (target.type == ButtonOutputTargetType.mouse) {
        switch (target.mouseAction) {
          case 'moveUp':
            mouseDy -= 6;
          case 'moveDown':
            mouseDy += 6;
          case 'moveLeft':
            mouseDx -= 6;
          case 'moveRight':
            mouseDx += 6;
          case 'left':
            if (isTurbo) ffi.setMouse(left: activeNow ? 1 : 0);
          case 'right':
            if (isTurbo) ffi.setMouse(right: activeNow ? 1 : 0);
          case 'middle':
            if (isTurbo) ffi.setMouse(middle: activeNow ? 1 : 0);
        }
      }
    }
    if (mouseDx != 0 || mouseDy != 0) {
      ffi.setMouse(dx: mouseDx, dy: mouseDy);
      _nudgeMouseCursor(mouseDx.toDouble(), mouseDy.toDouble());
    }

    // Apply Turbo pulsing on joypad mask
    if (!_turboPhase) {
      for (final b in cfg.turboButtons) {
        effectiveMask &= ~(1 << b);
      }
      for (final actionKey in profile.turboActions) {
        for (final def in ControlMappingProfile.actionDefs) {
          if (def.$1 == actionKey && def.$3 != null) {
            effectiveMask &= ~(1 << def.$3!);
          }
        }
      }
    }

    // Netplay real-time input sync (1P..4P)
    final net = widget.controller.netplayService;
    if (net.isConnected) {
      net.sendLocalInputMask(effectiveMask);
    }

    if (_usingNativeCore) {
      if (_isRewinding) {
        ffi.rewindStepBack();
      } else {
        if (net.isConnected) {
          final myPort = net.role == NetplayRole.client ? net.assignedPort : 0;
          ffi.setJoypadMask(myPort, effectiveMask);
          for (final entry in net.remoteJoypadMasks.entries) {
            if (entry.key != myPort) {
              ffi.setJoypadMask(entry.key, entry.value);
            }
          }
        } else {
          ffi.setJoypadMask(_inputPort, effectiveMask);
        }
        if (analogConsole) {
          final analogPort = net.isConnected
              ? (net.role == NetplayRole.client ? net.assignedPort : 0)
              : _inputPort;
          ffi.setAnalog(analogPort, 0, lx, ly);
          ffi.setAnalog(analogPort, 1, rx, ry);
        }
        for (var i = 0; i < _speedMultiplier; i++) {
          ffi.runFrame();
        }
      }
      final rgba = ffi.copyRgbaFrame();
      final w = ffi.videoWidth;
      final h = ffi.videoHeight;
      if (rgba != null && w > 0 && h > 0) {
        ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, (img) {
          if (!mounted) {
            img.dispose();
            return;
          }
          final old = _nativeFrameImage;
          setState(() => _nativeFrameImage = img);
          old?.dispose();
        });
      }
    } else {
      if (_isRewinding) {
        if (_demoRewindRing.isNotEmpty) {
          final snap = _demoRewindRing.removeLast();
          _shipX = (snap['x'] as num).toDouble();
          _shipY = (snap['y'] as num).toDouble();
          _score = snap['score'] as int;
          _tick = snap['tick'] as int;
        }
      } else {
        for (var step = 0; step < _speedMultiplier; step++) {
          _tick++;
          const speed = 0.015;
          if ((effectiveMask & (1 << RetroButton.left)) != 0) _shipX -= speed;
          if ((effectiveMask & (1 << RetroButton.right)) != 0) _shipX += speed;
          if ((effectiveMask & (1 << RetroButton.up)) != 0) _shipY -= speed;
          if ((effectiveMask & (1 << RetroButton.down)) != 0) _shipY += speed;
          if ((effectiveMask & (1 << RetroButton.a)) != 0) _score += 10;
          if ((effectiveMask & (1 << RetroButton.b)) != 0) _starSeed += 0.1;
          _shipX = _shipX.clamp(0.08, 0.92);
          _shipY = _shipY.clamp(0.12, 0.88);
          if (widget.controller.settings.enableRewind && _tick % 3 == 0) {
            _demoRewindRing.add({
              'x': _shipX,
              'y': _shipY,
              'score': _score,
              'tick': _tick,
            });
            if (_demoRewindRing.length > 180) _demoRewindRing.removeAt(0);
          }
        }
      }
      setState(() {});
    }

    _fpsCounter++;
    final now = DateTime.now();
    if (now.difference(_lastFpsTick).inMilliseconds >= 1000) {
      _displayFps = _fpsCounter;
      _fpsCounter = 0;
      _lastFpsTick = now;
    }
  }

  /// Picks, per axis, the value with the largest magnitude across all physical devices.
  int _aggregateStickAxis(int Function(GamepadAnalogEvent) pick) {
    var best = 0;
    for (final e in _analogByDevice.values) {
      final v = pick(e);
      if (v.abs() > best.abs()) best = v;
    }
    return best;
  }

  /// Dispatches a gamepad button press/release (from either virtual pad or physical controller),
  /// automatically honoring any Virtual Keyboard or Virtual Mouse target mapping.
  void _setButton(int bit, bool pressed) {
    final actionKey = ControlMappingProfile.actionKeyForRetroButton(bit);
    final profile = widget.controller.resolveControlProfile(widget.game.romHash);
    final target = actionKey != null
        ? profile.targetForAction(actionKey)
        : const GamepadOutputTarget.joypad();

    if (pressed) {
      if (actionKey != null) _heldActions.add(actionKey);
      if (widget.controller.settings.vibrateFeedback) {
        HapticFeedback.lightImpact();
      }
    } else {
      if (actionKey != null) _heldActions.remove(actionKey);
    }

    if (target.type == ButtonOutputTargetType.keyboard) {
      widget.controller.ffiService.sendKey(
        pressed,
        target.retroKeyCode,
        character: target.retroKeyCode < 128 ? target.retroKeyCode : 0,
      );
      return;
    }

    if (target.type == ButtonOutputTargetType.mouse) {
      switch (target.mouseAction) {
        case 'left':
          widget.controller.ffiService.setMouse(left: pressed ? 1 : 0);
        case 'right':
          widget.controller.ffiService.setMouse(right: pressed ? 1 : 0);
        case 'middle':
          widget.controller.ffiService.setMouse(middle: pressed ? 1 : 0);
      }
      return;
    }

    if (target.type == ButtonOutputTargetType.macro) {
      if (pressed && target.macroButtonIds.isNotEmpty) {
        unawaited(_triggerRawButtonSequence(target.macroButtonIds, target.macroIntervalMs));
      }
      return;
    }

    // Default joypad output
    if (pressed) {
      _joypadMask |= (1 << bit);
    } else {
      _joypadMask &= ~(1 << bit);
    }
  }

  int _macroRunToken = 0;

  Future<void> _triggerRawButtonSequence(List<int> buttonIds, int intervalMs) async {
    final token = ++_macroRunToken;
    final stepDelay = intervalMs.clamp(25, 300);
    for (final btn in buttonIds) {
      if (!mounted || token != _macroRunToken) return;
      _joypadMask |= (1 << btn);
      await Future<void>.delayed(Duration(milliseconds: stepDelay));
      _joypadMask &= ~(1 << btn);
      if (!mounted || token != _macroRunToken) return;
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
  }

  Future<void> _triggerMacro(MacroCombo macro) async {
    await _triggerRawButtonSequence(macro.buttonIds, macro.intervalMs);
  }

  Uint8List? _writeSramAtomicallySync() {
    if (_bootErrorMessage != null) return null;
    final target = widget.controller.getLocalSaveFile(
      widget.game.consoleId,
      widget.game.romHash,
      SaveSlotRecord.sramSlot,
    );
    target.parent.createSync(recursive: true);
    final tmp = File('${target.path}.tmp.${DateTime.now().microsecondsSinceEpoch}');
    try {
      if (_usingNativeCore) {
        final ok = widget.controller.ffiService.saveSram(tmp.path);
        if (!ok || !tmp.existsSync() || tmp.lengthSync() == 0) {
          if (tmp.existsSync()) tmp.deleteSync();
          return null;
        }
      } else {
        final demoBytes = Uint8List.fromList(utf8.encode(jsonEncode({
          'x': _shipX,
          'y': _shipY,
          'score': _score,
          'tick': _tick,
          'savedAt': DateTime.now().toIso8601String(),
        })));
        tmp.writeAsBytesSync(demoBytes, flush: true);
      }
      final bytes = tmp.readAsBytesSync();
      try {
        AtomicFile.replaceSync(tmp, target);
      } catch (_) {
        target.writeAsBytesSync(bytes, flush: true);
        if (tmp.existsSync()) tmp.deleteSync();
      }
      return bytes;
    } catch (_) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      return null;
    }
  }

  Future<void> _flushSram({required bool syncToCloud}) async {
    final bytes = _writeSramAtomicallySync();
    if (bytes == null || bytes.isEmpty) return;
    try {
      await widget.controller.saveDualCopy(
        game: widget.game,
        slotIndex: SaveSlotRecord.sramSlot,
        stateBytes: bytes,
        syncToCloud: syncToCloud,
      );
    } catch (_) {}
  }

  Future<void> _saveAndExit() async {
    if (_exiting) return;
    _exiting = true;
    if (_bootErrorMessage == null) {
      final bytes = _writeSramAtomicallySync();
      _sramFlushedOnExit = true;
      if (bytes != null && bytes.isNotEmpty) {
        // Persist local metadata & trigger mirror/Drive sync without freezing Back navigation on network I/O
        unawaited(
          widget.controller.saveDualCopy(
            game: widget.game,
            slotIndex: SaveSlotRecord.sramSlot,
            stateBytes: bytes,
            syncToCloud: true,
          ),
        );
      }
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _saveToSlot(int slotIndex) async {
    if (_bootErrorMessage != null) return;
    Uint8List stateBytes;
    if (_usingNativeCore) {
      final target = widget.controller
          .getLocalSaveFile(widget.game.consoleId, widget.game.romHash, slotIndex);
      await target.parent.create(recursive: true);
      final tmp = File('${target.path}.tmp.${DateTime.now().microsecondsSinceEpoch}');
      try {
        final ok = slotIndex == SaveSlotRecord.sramSlot
            ? widget.controller.ffiService.saveSram(tmp.path)
            : widget.controller.ffiService.saveState(tmp.path);
        if (!ok || !await tmp.exists() || await tmp.length() == 0) {
          if (await tmp.exists()) await tmp.delete();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('此核心暫不支援即時存檔或寫入失敗')),
            );
          }
          return;
        }
        stateBytes = await tmp.readAsBytes();
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {
        try {
          if (await tmp.exists()) await tmp.delete();
        } catch (_) {}
        return;
      }
    } else {
      stateBytes = Uint8List.fromList(utf8.encode(jsonEncode({
        'x': _shipX,
        'y': _shipY,
        'score': _score,
        'tick': _tick,
        'savedAt': DateTime.now().toIso8601String(),
      })));
    }

    await widget.controller.saveDualCopy(
      game: widget.game,
      slotIndex: slotIndex,
      stateBytes: stateBytes,
    );
    if (mounted) {
      final slotName = slotIndex == SaveSlotRecord.quickSlot
          ? widget.controller.strings.t('quick_slot_label')
          : slotIndex == SaveSlotRecord.sramSlot
              ? widget.controller.strings.t('sram_label')
              : '#$slotIndex';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text('${widget.controller.strings.t('saved_ok')} ($slotName)'),
        ),
      );
    }
  }

  Future<void> _loadFromSlot(int slotIndex) async {
    if (_bootErrorMessage != null) return;
    final localFile = widget.controller
        .getLocalSaveFile(widget.game.consoleId, widget.game.romHash, slotIndex);
    if (!await localFile.exists()) {
      if (mounted) {
        final msg = slotIndex == SaveSlotRecord.quickSlot
            ? '尚未建立快速暫存檔，請先點「暫存」保存進度'
            : '槽位 #$slotIndex 尚未有存檔';
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
      return;
    }

    if (_usingNativeCore) {
      final ok = slotIndex == SaveSlotRecord.sramSlot
          ? widget.controller.ffiService.loadSram(localFile.path)
          : widget.controller.ffiService.loadState(localFile.path);
      if (!ok) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('讀取存檔失敗（可能核心版本不符或存檔已損毀）')),
          );
        }
        return;
      }
    } else {
      final data = jsonDecode(await localFile.readAsString()) as Map<String, dynamic>;
      setState(() {
        _shipX = (data['x'] as num).toDouble();
        _shipY = (data['y'] as num).toDouble();
        _score = data['score'] as int;
        _tick = data['tick'] as int;
      });
    }
    if (mounted) {
      final slotName = slotIndex == SaveSlotRecord.quickSlot
          ? widget.controller.strings.t('quick_slot_label')
          : '#$slotIndex';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text('${widget.controller.strings.t('loaded_ok')} ($slotName)'),
        ),
      );
    }
  }

  Future<void> _quickSave() => _saveToSlot(SaveSlotRecord.quickSlot);
  Future<void> _quickLoad() => _loadFromSlot(SaveSlotRecord.quickSlot);

  void _openQuickMenu() {
    _releaseAllActiveInputs();
    setState(() => _isPaused = true);
    final s = widget.controller.strings;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: DraggableScrollableSheet(
          initialChildSize: 0.75,
          minChildSize: 0.45,
          maxChildSize: 0.92,
          expand: false,
          builder: (_, scrollCtrl) => ListView(
            controller: scrollCtrl,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(s.t('menu_title'), style: Theme.of(context).textTheme.titleLarge),
                        Text(
                          '${widget.game.title} · ${_usingNativeCore ? widget.controller.ffiService.coreName : "內建互動測試引擎"}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      setState(() => _isPaused = false);
                    },
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(s.t('act_resume')),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              GridView.count(
                crossAxisCount: MediaQuery.of(context).size.width > 640 ? 4 : 3,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 1.15,
                children: [
                  _menuTile(Icons.save_rounded, s.t('act_quick_save'), () {
                    Navigator.pop(ctx);
                    _quickSave();
                    setState(() => _isPaused = false);
                  }),
                  _menuTile(Icons.restore_rounded, s.t('act_quick_load'), () {
                    Navigator.pop(ctx);
                    _quickLoad();
                    setState(() => _isPaused = false);
                  }),
                  _menuTile(Icons.cloud_done_rounded, s.t('act_save_slots'), () {
                    Navigator.pop(ctx);
                    _openSaveSlotsDialog();
                  }),
                  _menuTile(
                    Icons.fast_forward_rounded,
                    '${s.t('act_fast_forward')} (${_speedMultiplier}x)',
                    () {
                      setState(() {
                        _speedMultiplier = _speedMultiplier == 1
                            ? 2
                            : _speedMultiplier == 2
                                ? 4
                                : 1;
                      });
                      Navigator.pop(ctx);
                      setState(() => _isPaused = false);
                    },
                  ),
                  _menuTile(Icons.screen_rotation_rounded, s.t('orientation_mode'), () {
                    Navigator.pop(ctx);
                    _openOrientationPicker();
                  }),
                  _menuTile(
                    Icons.keyboard_alt_rounded,
                    _showVirtualKeyboard ? '隱藏虛擬鍵盤' : '顯示虛擬鍵盤',
                    () {
                      setState(() => _showVirtualKeyboard = !_showVirtualKeyboard);
                      Navigator.pop(ctx);
                      setState(() => _isPaused = false);
                    },
                  ),
                  _menuTile(Icons.keyboard_rounded, s.t('per_game_controls'), () async {
                    Navigator.pop(ctx);
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ControlMappingScreen(
                          controller: widget.controller,
                          game: widget.game,
                        ),
                      ),
                    );
                    if (mounted) setState(() => _isPaused = false);
                  }),
                  _menuTile(Icons.tune_rounded, s.t('act_pad_editor'), () async {
                    Navigator.pop(ctx);
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => VirtualPadEditorScreen(
                          controller: widget.controller,
                          consoleId: widget.game.consoleId,
                        ),
                      ),
                    );
                    if (mounted) setState(() => _isPaused = false);
                  }),
                  _menuTile(Icons.auto_fix_high_rounded, s.t('act_shaders'), () {
                    Navigator.pop(ctx);
                    _openFilterPicker();
                  }),
                  _menuTile(Icons.aspect_ratio_rounded, s.t('act_screen_layout'), () {
                    Navigator.pop(ctx);
                    _openAspectPicker();
                  }),
                  _menuTile(Icons.code_rounded, s.t('act_cheats'), () {
                    Navigator.pop(ctx);
                    _openCheatsDialog();
                  }),
                  _menuTile(Icons.speed_rounded, '${s.t('act_fps')}: ${_showFps ? "ON" : "OFF"}', () {
                    setState(() => _showFps = !_showFps);
                    Navigator.pop(ctx);
                    setState(() => _isPaused = false);
                  }),
                  _menuTile(Icons.people_alt_rounded, '${s.t('act_input_port')} (${_inputPort + 1}P)', () {
                    setState(() => _inputPort = (_inputPort + 1) % 4);
                    Navigator.pop(ctx);
                    setState(() => _isPaused = false);
                  }),
                  if (_console.isDualScreen)
                    _menuTile(Icons.swap_vert_rounded, s.t('act_swap_screen'), () {
                      setState(() => _swapDualScreen = !_swapDualScreen);
                      Navigator.pop(ctx);
                      setState(() => _isPaused = false);
                    }),
                  if (_console.supportsMultiDisc)
                    _menuTile(Icons.disc_full_rounded, '${s.t('act_disc_swap')} (D${_activeDiscIndex + 1})', () {
                      final total = math.max(2, widget.controller.ffiService.discCount);
                      final next = (_activeDiscIndex + 1) % total;
                      widget.controller.ffiService.swapDisc(next);
                      setState(() => _activeDiscIndex = next);
                      Navigator.pop(ctx);
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('已切換至光碟 #${next + 1}')),
                      );
                      setState(() => _isPaused = false);
                    }),
                  _menuTile(Icons.healing_rounded, s.t('act_ips_patch'), () async {
                    Navigator.pop(ctx);
                    final files = await FilePicker.pickFiles(
                      type: FileType.custom,
                      allowedExtensions: ['ips'],
                    );
                    if (files.isNotEmpty && files.first.path != null) {
                      await widget.controller
                          .attachIpsPatch(widget.game, File(files.first.path!));
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已綁定 IPS 補丁，下次載入 ROM 自動套用')),
                        );
                      }
                    }
                    if (mounted) setState(() => _isPaused = false);
                  }),
                  _menuTile(Icons.restart_alt_rounded, s.t('act_reset'), () {
                    if (_usingNativeCore) {
                      widget.controller.ffiService.resetGame();
                    } else {
                      _shipX = 0.5;
                      _shipY = 0.72;
                      _score = 0;
                      _tick = 0;
                    }
                    Navigator.pop(ctx);
                    setState(() => _isPaused = false);
                  }),
                  _menuTile(Icons.hub_rounded, '多人聯網', () {
                    Navigator.pop(ctx);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => NetplayScreen(
                          controller: widget.controller,
                          initialGame: widget.game,
                        ),
                      ),
                    ).then((_) {
                      if (mounted) setState(() => _isPaused = false);
                    });
                  }),
                  if (widget.controller.netplayService.role == NetplayRole.host &&
                      _usingNativeCore)
                    _menuTile(Icons.sync_rounded, '同步進度全房', () async {
                      Navigator.pop(ctx);
                      final tmp = File('${widget.controller.savesDir.path}/_netplay_push.state');
                      if (widget.controller.ffiService.saveState(tmp.path) &&
                          await tmp.exists()) {
                        final bytes = await tmp.readAsBytes();
                        widget.controller.netplayService.broadcastStateSync(bytes);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('已將目前遊戲進度推送給房間內全部玩家')),
                          );
                        }
                      }
                      if (mounted) setState(() => _isPaused = false);
                    }),
                  _menuTile(Icons.exit_to_app_rounded, s.t('act_exit'), () {
                    Navigator.pop(ctx);
                    _saveAndExit();
                  }, isDanger: true),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openOrientationPicker() {
    showDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(widget.controller.strings.t('orientation_mode')),
        children: ScreenOrientationMode.values.map((m) {
          final current = widget.controller.settings.orientationMode == m;
          return SimpleDialogOption(
            onPressed: () async {
              await widget.controller.setOrientationMode(m);
              if (ctx.mounted) Navigator.pop(ctx);
              if (mounted) setState(() => _isPaused = false);
            },
            child: Row(
              children: [
                Icon(
                  current ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(m.label)),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _menuTile(IconData icon, String label, VoidCallback onTap, {bool isDanger = false}) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: isDanger
              ? cs.errorContainer.withValues(alpha: 0.45)
              : cs.surfaceContainerHighest.withValues(alpha: 0.65),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: isDanger ? cs.error : cs.primary, size: 22),
            const SizedBox(height: 5),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }

  void _openSaveSlotsDialog() {
    final s = widget.controller.strings;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${s.t('act_save_slots')} (${s.t('dual_copy_badge')})'),
        content: SizedBox(
          width: 420,
          height: 380,
          child: AnimatedBuilder(
            animation: widget.controller,
            builder: (_, _) {
              final existing = {
                for (final r in widget.controller.savesForGame(widget.game.romHash))
                  r.slotIndex: r,
              };
              final slotList = [SaveSlotRecord.quickSlot, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
              return ListView.builder(
                itemCount: slotList.length,
                itemBuilder: (_, i) {
                  final slot = slotList[i];
                  final rec = existing[slot];
                  final label = slot == SaveSlotRecord.quickSlot
                      ? s.t('quick_slot_label')
                      : '${s.t('slot_label')} #$slot';
                  return Card(
                    child: ListTile(
                      title: Text(label),
                      subtitle: Text(
                        rec == null
                            ? '空白槽位'
                            : '本機：${rec.localUpdatedAt.toLocal().toString().substring(0, 16)}\n'
                              '雲端：${rec.syncStatus == SyncStatus.synced ? "已備份雲端" : "本機已存"}',
                      ),
                      isThreeLine: rec != null,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: s.t('save_here'),
                            icon: const Icon(Icons.save_outlined),
                            onPressed: () async => _saveToSlot(slot),
                          ),
                          if (rec != null) ...[
                            IconButton(
                              tooltip: s.t('load_here'),
                              icon: const Icon(Icons.play_circle_outline),
                              onPressed: () async {
                                Navigator.pop(ctx);
                                await _loadFromSlot(slot);
                                if (mounted) setState(() => _isPaused = false);
                              },
                            ),
                            IconButton(
                              tooltip: '刪除本機存檔',
                              icon: const Icon(Icons.delete_outline_rounded, color: Colors.redAccent),
                              onPressed: () async {
                                await widget.controller.deleteSaveSlot(rec);
                              },
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              setState(() => _isPaused = false);
            },
            child: Text(s.t('close')),
          ),
        ],
      ),
    );
  }

  void _openFilterPicker() {
    showDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(widget.controller.strings.t('act_shaders')),
        children: VideoFilterMode.values.map((m) {
          return SimpleDialogOption(
            onPressed: () {
              setState(() {
                _filter = m;
                _isPaused = false;
              });
              Navigator.pop(ctx);
            },
            child: Row(
              children: [
                Icon(
                  _filter == m ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Text(m.label),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  void _openAspectPicker() {
    showDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(widget.controller.strings.t('act_screen_layout')),
        children: ScreenAspectMode.values.map((m) {
          return SimpleDialogOption(
            onPressed: () {
              setState(() {
                _aspectMode = m;
                _isPaused = false;
              });
              Navigator.pop(ctx);
            },
            child: Row(
              children: [
                Icon(
                  _aspectMode == m ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Text(m.label),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  void _openCheatsDialog() {
    final s = widget.controller.strings;
    final nameCtrl = TextEditingController();
    final codeCtrl = TextEditingController();

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s.t('cheats_title')),
        content: SizedBox(
          width: 420,
          height: 360,
          child: AnimatedBuilder(
            animation: widget.controller,
            builder: (_, _) {
              final list = widget.controller.cheatsForGame(widget.game.romHash);
              return Column(
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: InputDecoration(labelText: s.t('cheat_name')),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: codeCtrl,
                          decoration: InputDecoration(labelText: s.t('cheat_code')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: () async {
                          if (nameCtrl.text.trim().isNotEmpty &&
                              codeCtrl.text.trim().isNotEmpty) {
                            await widget.controller.addCheat(
                              widget.game.romHash,
                              nameCtrl.text.trim(),
                              codeCtrl.text.trim(),
                            );
                            nameCtrl.clear();
                            codeCtrl.clear();
                            _applyGameCheats();
                          }
                        },
                        child: Text(s.t('cheat_add')),
                      ),
                    ],
                  ),
                  const Divider(height: 20),
                  Expanded(
                    child: list.isEmpty
                        ? Center(child: Text(s.t('cheat_empty')))
                        : ListView.builder(
                            itemCount: list.length,
                            itemBuilder: (_, i) {
                              final c = list[i];
                              return SwitchListTile(
                                title: Text(c.name),
                                subtitle: Text(c.code),
                                value: c.enabled,
                                onChanged: (_) async {
                                  await widget.controller.toggleCheat(c);
                                  _applyGameCheats();
                                },
                              );
                            },
                          ),
                  ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              setState(() => _isPaused = false);
            },
            child: Text(s.t('close')),
          ),
        ],
      ),
    );
  }

  void _dispatchMappedAction(String action, bool isDown) {
    switch (action) {
      case 'menu':
        if (isDown) _openQuickMenu();
      case 'quickSave':
        if (isDown) _quickSave();
      case 'quickLoad':
        if (isDown) _quickLoad();
      case 'rewind':
        setState(() => _isRewinding = isDown);
      case 'fastForward':
        setState(() => _speedMultiplier = isDown ? 3 : 1);
      default:
        for (final def in ControlMappingProfile.actionDefs) {
          if (def.$1 == action && def.$3 != null) {
            _setButton(def.$3!, isDown);
            break;
          }
        }
    }
  }

  void _handleGamepadButton(String button, bool isDown) {
    final profile = widget.controller.resolveControlProfile(widget.game.romHash);
    final action = profile.matchActionForGamepadButton(button) ?? button;
    _dispatchMappedAction(action, isDown);
  }

  /// Resolves physical keyboard & Bluetooth/USB gamepad input using the game's
  /// per-game override profile if enabled, otherwise the shared global profile.
  /// For DOS / Retro PC cores, physical keyboard typing forwards directly into the core
  /// (with F12 opening the Quick Menu) so Windows 11 & OTG keyboards work naturally.
  void _handleHardwareKey(KeyEvent event) {
    final isDown = event is KeyDownEvent;
    final isUp = event is KeyUpEvent;
    if (!isDown && !isUp) return;

    final padBtn = GamepadInputService.buttonFromFlutterKey(event.logicalKey);
    if (padBtn != null) {
      _handleGamepadButton(padBtn, isDown);
      return;
    }

    if (_isComputerOrDos) {
      if (event.logicalKey == LogicalKeyboardKey.f12) {
        if (isDown) _openQuickMenu();
        return;
      }
      final mapped = RetroKey.fromFlutterKey(event.logicalKey);
      if (mapped != null) {
        widget.controller.ffiService.sendKey(
          isDown,
          mapped.$1,
          character: isDown ? mapped.$2 : 0,
        );
        return;
      }
    }

    final profile = widget.controller.resolveControlProfile(widget.game.romHash);
    final action = profile.matchActionForKeyId(event.logicalKey.keyId);
    if (action == null) return;
    _dispatchMappedAction(action, isDown);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _gamepadSub?.cancel();
    _analogSub?.cancel();
    unawaited(GamepadInputService.instance.releaseCapture());
    widget.controller.netplayService.onReceiveStateSync = null;
    _frameTimer?.cancel();
    _turboTimer?.cancel();
    _sramAutoSaveTimer?.cancel();
    if (!_sramFlushedOnExit && _bootErrorMessage == null) {
      _writeSramAtomicallySync();
      _sramFlushedOnExit = true;
    }
    _nativeFrameImage?.dispose();
    _keyboardFocus.dispose();
    if (_usingNativeCore) {
      widget.controller.ffiService.setAudioPaused(true);
      widget.controller.ffiService.unloadGame();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.controller.getPadConfig(widget.game.consoleId);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _saveAndExit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: KeyboardListener(
          focusNode: _keyboardFocus,
          autofocus: true,
          onKeyEvent: _handleHardwareKey,
          child: SafeArea(
            child: _bootErrorMessage != null
                ? _buildBootErrorPanel(context)
                : OrientationBuilder(
                    builder: (context, orientation) {
                      if (orientation == Orientation.portrait) {
                        return _buildPortraitHandheldLayout(cfg);
                      }
                      return _buildLandscapeFullscreenLayout(cfg);
                    },
                  ),
          ),
        ),
      ),
    );
  }

  /// Clear diagnostic screen when core or ROM fails to boot (Requirement #6)
  Widget _buildBootErrorPanel(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.error_outline_rounded, color: Colors.red, size: 28),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '遊戲啟動失敗（原因診斷）',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(_bootErrorMessage!, style: const TextStyle(height: 1.5)),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.pushReplacement(
                          context,
                          MaterialPageRoute(
                            builder: (_) => CoreBiosManagerScreen(
                              controller: widget.controller,
                              highlightConsoleId: widget.game.consoleId,
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.download_rounded),
                      label: const Text('前往核心／BIOS 管理'),
                    ),
                    OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('返回遊戲清單'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVirtualKeyboardWidget() {
    return VirtualKeyboardOverlay(
      onKeyEvent: (down, keyCode, charCode) {
        widget.controller.ffiService.sendKey(down, keyCode, character: charCode);
      },
      onMouseMove: (dx, dy) {
        widget.controller.ffiService.setMouse(dx: dx, dy: dy);
        setState(() {
          _showMouseCursor = true;
          _nudgeMouseCursor(dx.toDouble(), dy.toDouble());
        });
      },
      onMouseButton: ({int left = -1, int right = -1, int middle = -1}) {
        widget.controller.ffiService.setMouse(left: left, right: right, middle: middle);
        if (left >= 0) {
          setState(() => _mouseClicking = left == 1);
        }
      },
      onHide: () => setState(() => _showVirtualKeyboard = false),
    );
  }

  /// Dedicated ergonomic Portrait layout (手機豎立即豎屏：上螢幕無遮擋、中快捷列、下掌機按鍵或 DOS 虛擬鍵盤)
  Widget _buildPortraitHandheldLayout(VirtualPadConfig cfg) {
    final s = widget.controller.strings;
    return Column(
      children: [
        // Top half: unobstructed game viewport
        Expanded(
          flex: 5,
          child: Stack(
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: _console.isDualScreen ? 4 / 6 : 4 / 3,
                  child: _buildViewport(),
                ),
              ),
              _buildHudOverlay(),
            ],
          ),
        ),

        // Middle Quick Action Strip: Quick Save, Quick Load, Keyboard, Mouse Cursor, Rewind, Speed, Sound, Menu
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          color: const Color(0xFF141820),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _quickStripBtn(Icons.save_rounded, s.t('quick_save_short'), Colors.lightBlueAccent, _quickSave),
                const SizedBox(width: 6),
                _quickStripBtn(Icons.restore_rounded, s.t('quick_load_short'), Colors.greenAccent, _quickLoad),
                const SizedBox(width: 6),
                _quickStripBtn(
                  Icons.keyboard_rounded,
                  _showVirtualKeyboard ? '隱鍵盤' : '鍵盤',
                  _showVirtualKeyboard ? Colors.orangeAccent : Colors.purpleAccent,
                  () => setState(() => _showVirtualKeyboard = !_showVirtualKeyboard),
                ),
                const SizedBox(width: 6),
                _quickStripBtn(
                  Icons.mouse_rounded,
                  _showMouseCursor ? '隱鼠標' : '鼠標',
                  _showMouseCursor ? Colors.yellowAccent : Colors.white70,
                  () => setState(() => _showMouseCursor = !_showMouseCursor),
                ),
                const SizedBox(width: 6),
                _quickStripBtn(
                  _isMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                  _isMuted ? '靜音' : '聲音',
                  _isMuted ? Colors.redAccent : Colors.lightGreenAccent,
                  _toggleMute,
                ),
                const SizedBox(width: 6),
                _quickStripBtn(Icons.menu_rounded, '選單', Colors.white, _openQuickMenu),
              ],
            ),
          ),
        ),

        // Bottom half: DOS Virtual Keyboard OR Handheld Virtual Pad
        if (_showVirtualKeyboard)
          _buildVirtualKeyboardWidget()
        else if (cfg.showOverlay)
          Expanded(
            flex: 5,
            child: Container(
              color: const Color(0xFF0E1117),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: _buildPortraitGamepadDeck(cfg),
            ),
          ),
      ],
    );
  }

  /// Landscape fullscreen layout (手機橫放即橫屏：全寬畫面＋頂部鼠標／鍵盤／暫存／讀取／選單＋半透明按鍵或底部虛擬鍵盤)
  Widget _buildLandscapeFullscreenLayout(VirtualPadConfig cfg) {
    final s = widget.controller.strings;
    return Stack(
      children: [
        Center(
          child: _aspectMode == ScreenAspectMode.fillScreen
              ? _buildViewport()
              : AspectRatio(
                  aspectRatio: _aspectMode == ScreenAspectMode.dualSideBySide
                      ? 8 / 3
                      : (_console.isDualScreen ? 4 / 6 : 4 / 3),
                  child: _buildViewport(),
                ),
        ),
        _buildHudOverlay(),
        Positioned(
          top: 6,
          right: 10,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _quickStripBtn(
                  _isMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                  _isMuted ? '靜音' : '聲音',
                  _isMuted ? Colors.redAccent : Colors.lightGreenAccent,
                  _toggleMute,
                ),
                const SizedBox(width: 6),
                _quickStripBtn(
                  Icons.mouse_rounded,
                  _showMouseCursor ? '隱鼠標' : '鼠標',
                  _showMouseCursor ? Colors.yellowAccent : Colors.white70,
                  () => setState(() => _showMouseCursor = !_showMouseCursor),
                ),
                const SizedBox(width: 6),
                _quickStripBtn(
                  Icons.keyboard_rounded,
                  _showVirtualKeyboard ? '隱鍵盤' : '鍵盤',
                  _showVirtualKeyboard ? Colors.orangeAccent : Colors.purpleAccent,
                  () => setState(() => _showVirtualKeyboard = !_showVirtualKeyboard),
                ),
                const SizedBox(width: 6),
                _quickStripBtn(Icons.save_rounded, s.t('quick_save_short'), Colors.lightBlueAccent, _quickSave),
                const SizedBox(width: 6),
                _quickStripBtn(Icons.restore_rounded, s.t('quick_load_short'), Colors.greenAccent, _quickLoad),
                const SizedBox(width: 6),
                IconButton.filled(
                  tooltip: s.t('menu_title'),
                  icon: const Icon(Icons.menu_rounded, size: 20),
                  onPressed: _openQuickMenu,
                ),
              ],
            ),
          ),
        ),
        if (_showVirtualKeyboard)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _buildVirtualKeyboardWidget(),
          )
        else if (cfg.showOverlay)
          _buildLandscapeVirtualPadOverlay(cfg),
      ],
    );
  }

  Widget _quickStripBtn(IconData icon, String label, Color color, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: _quickStripChip(icon, label, color),
    );
  }

  Widget _quickStripChip(IconData icon, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 17),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _buildHudOverlay() {
    return Positioned(
      top: 8,
      left: 12,
      child: Row(
        children: [
          if (_showFps)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '$_displayFps FPS · ${_speedMultiplier}x',
                style: const TextStyle(
                  color: Colors.greenAccent,
                  fontFamily: 'monospace',
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          if (_isRewinding) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                '⏪ 倒帶中',
                style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 12),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildViewport() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final vw = constraints.maxWidth > 0 ? constraints.maxWidth : 320.0;
        final vh = constraints.maxHeight > 0 ? constraints.maxHeight : 240.0;

        Widget content = ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (_usingNativeCore && _nativeFrameImage != null)
                RawImage(
                  image: _nativeFrameImage,
                  fit: BoxFit.contain,
                  filterQuality: _filter == VideoFilterMode.nearest
                      ? FilterQuality.none
                      : FilterQuality.medium,
                )
              else
                CustomPaint(
                  painter: _DemoRetroScreenPainter(
                    shipX: _shipX,
                    shipY: _shipY,
                    score: _score,
                    tick: _tick,
                    starSeed: _starSeed,
                    consoleName: _console.shortName,
                    accentColor: _console.accentColor,
                    swapDual: _swapDualScreen,
                    isDual: _console.isDualScreen,
                  ),
                ),
              if (_filter == VideoFilterMode.crtScanlines || _filter == VideoFilterMode.lcdGrid)
                IgnorePointer(
                  child: CustomPaint(
                    painter: _FilterOverlayPainter(mode: _filter),
                  ),
                ),
              if (_showMouseCursor)
                IgnorePointer(
                  child: CustomPaint(
                    painter: _RetroCursorPainter(
                      normPos: _mouseCursorNorm,
                      clicking: _mouseClicking,
                    ),
                  ),
                ),
              if (_showMouseCursor)
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      GestureDetector(
                        onTapDown: (_) {
                          widget.controller.ffiService.setMouse(left: 1);
                          setState(() => _mouseClicking = true);
                        },
                        onTapUp: (_) {
                          widget.controller.ffiService.setMouse(left: 0);
                          setState(() => _mouseClicking = false);
                        },
                        onTapCancel: () {
                          widget.controller.ffiService.setMouse(left: 0);
                          setState(() => _mouseClicking = false);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.yellowAccent.withValues(alpha: 0.7)),
                          ),
                          child: const Text(
                            '左鍵',
                            style: TextStyle(
                              color: Colors.yellowAccent,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        onTapDown: (_) => widget.controller.ffiService.setMouse(right: 1),
                        onTapUp: (_) => widget.controller.ffiService.setMouse(right: 0),
                        onTapCancel: () => widget.controller.ffiService.setMouse(right: 0),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white54),
                          ),
                          child: const Text(
                            '右鍵',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );

        if (!_showMouseCursor) return content;

        return MouseRegion(
          cursor: SystemMouseCursors.basic,
          onHover: (e) {
            final nx = (e.localPosition.dx / vw).clamp(0.0, 1.0);
            final ny = (e.localPosition.dy / vh).clamp(0.0, 1.0);
            final dx = ((nx - _mouseCursorNorm.dx) * 360).round();
            final dy = ((ny - _mouseCursorNorm.dy) * 260).round();
            if (dx != 0 || dy != 0) {
              widget.controller.ffiService.setMouse(dx: dx, dy: dy);
            }
            setState(() => _mouseCursorNorm = Offset(nx, ny));
          },
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanUpdate: (d) {
              final dx = (d.delta.dx * 1.4).round();
              final dy = (d.delta.dy * 1.4).round();
              widget.controller.ffiService.setMouse(dx: dx, dy: dy);
              setState(() {
                _mouseCursorNorm = Offset(
                  (_mouseCursorNorm.dx + d.delta.dx / vw).clamp(0.0, 1.0),
                  (_mouseCursorNorm.dy + d.delta.dy / vh).clamp(0.0, 1.0),
                );
              });
            },
            onTap: () async {
              widget.controller.ffiService.setMouse(left: 1);
              setState(() => _mouseClicking = true);
              await Future<void>.delayed(const Duration(milliseconds: 55));
              widget.controller.ffiService.setMouse(left: 0);
              if (mounted) setState(() => _mouseClicking = false);
            },
            onLongPress: () async {
              widget.controller.ffiService.setMouse(right: 1);
              await Future<void>.delayed(const Duration(milliseconds: 65));
              widget.controller.ffiService.setMouse(right: 0);
            },
            child: content,
          ),
        );
      },
    );
  }

  Widget _padCircleButton(VirtualPadConfig cfg, String text, int bit, {double size = 48}) {
    final skin = cfg.skin;
    return Listener(
      onPointerDown: (_) => _setButton(bit, true),
      onPointerUp: (_) => _setButton(bit, false),
      onPointerCancel: (_) => _setButton(bit, false),
      child: Container(
        width: size * cfg.scale,
        height: size * cfg.scale,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: skin.baseColor.withValues(alpha: cfg.opacity),
          shape: BoxShape.circle,
          border: Border.all(
            color: skin.accentColor.withValues(alpha: (cfg.opacity + 0.25).clamp(0, 1)),
            width: 1.8,
          ),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: skin.accentColor,
            fontWeight: FontWeight.bold,
            fontSize: 15 * cfg.scale,
          ),
        ),
      ),
    );
  }

  Widget _buildPortraitGamepadDeck(VirtualPadConfig cfg) {
    return Column(
      children: [
        // Shoulder buttons L & R
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _padCircleButton(cfg, 'L', RetroButton.l, size: 42),
            _padCircleButton(cfg, 'R', RetroButton.r, size: 42),
          ],
        ),
        const Spacer(),
        // D-Pad left, ABXY right
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            SizedBox(
              width: 144 * cfg.scale,
              height: 144 * cfg.scale,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Align(alignment: Alignment.topCenter, child: _padCircleButton(cfg, '↑', RetroButton.up, size: 44)),
                  Align(alignment: Alignment.bottomCenter, child: _padCircleButton(cfg, '↓', RetroButton.down, size: 44)),
                  Align(alignment: Alignment.centerLeft, child: _padCircleButton(cfg, '←', RetroButton.left, size: 44)),
                  Align(alignment: Alignment.centerRight, child: _padCircleButton(cfg, '→', RetroButton.right, size: 44)),
                ],
              ),
            ),
            SizedBox(
              width: 144 * cfg.scale,
              height: 144 * cfg.scale,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Align(alignment: Alignment.topCenter, child: _padCircleButton(cfg, 'X', RetroButton.x, size: 44)),
                  Align(alignment: Alignment.bottomCenter, child: _padCircleButton(cfg, 'B', RetroButton.b, size: 44)),
                  Align(alignment: Alignment.centerLeft, child: _padCircleButton(cfg, 'Y', RetroButton.y, size: 44)),
                  Align(alignment: Alignment.centerRight, child: _padCircleButton(cfg, 'A', RetroButton.a, size: 44)),
                ],
              ),
            ),
          ],
        ),
        const Spacer(),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 6,
          children: [
            _padCircleButton(cfg, 'SEL', RetroButton.select, size: 38),
            _padCircleButton(cfg, 'STA', RetroButton.start, size: 38),
            ...cfg.macros.take(3).map(
                  (m) => ActionChip(
                    avatar: const Icon(Icons.flash_on_rounded, size: 15),
                    label: Text(m.name, style: const TextStyle(fontSize: 12)),
                    onPressed: () => _triggerMacro(m),
                  ),
                ),
          ],
        ),
      ],
    );
  }

  Widget _buildLandscapeVirtualPadOverlay(VirtualPadConfig cfg) {
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        final h = c.maxHeight;
        return Stack(
          children: [
            Positioned(top: 56, left: 16, child: _padCircleButton(cfg, 'L', RetroButton.l, size: 46)),
            Positioned(top: 56, right: 16, child: _padCircleButton(cfg, 'R', RetroButton.r, size: 46)),
            Positioned(
              left: (cfg.dpadOffset.dx * w).clamp(8, math.max(8, w - 160)),
              top: (cfg.dpadOffset.dy * h).clamp(90, math.max(90, h - 160)),
              child: SizedBox(
                width: 148 * cfg.scale,
                height: 148 * cfg.scale,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Align(alignment: Alignment.topCenter, child: _padCircleButton(cfg, '↑', RetroButton.up, size: 46)),
                    Align(alignment: Alignment.bottomCenter, child: _padCircleButton(cfg, '↓', RetroButton.down, size: 46)),
                    Align(alignment: Alignment.centerLeft, child: _padCircleButton(cfg, '←', RetroButton.left, size: 46)),
                    Align(alignment: Alignment.centerRight, child: _padCircleButton(cfg, '→', RetroButton.right, size: 46)),
                  ],
                ),
              ),
            ),
            Positioned(
              left: (cfg.abxyOffset.dx * w).clamp(8, math.max(8, w - 160)),
              top: (cfg.abxyOffset.dy * h).clamp(90, math.max(90, h - 160)),
              child: SizedBox(
                width: 148 * cfg.scale,
                height: 148 * cfg.scale,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Align(alignment: Alignment.topCenter, child: _padCircleButton(cfg, 'X', RetroButton.x, size: 46)),
                    Align(alignment: Alignment.bottomCenter, child: _padCircleButton(cfg, 'B', RetroButton.b, size: 46)),
                    Align(alignment: Alignment.centerLeft, child: _padCircleButton(cfg, 'Y', RetroButton.y, size: 46)),
                    Align(alignment: Alignment.centerRight, child: _padCircleButton(cfg, 'A', RetroButton.a, size: 46)),
                  ],
                ),
              ),
            ),
            Positioned(
              bottom: 12,
              left: 0,
              right: 0,
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 10,
                children: [
                  _padCircleButton(cfg, 'SEL', RetroButton.select, size: 40),
                  _padCircleButton(cfg, 'STA', RetroButton.start, size: 40),
                  ...cfg.macros.take(3).map(
                        (m) => ActionChip(
                          avatar: const Icon(Icons.flash_on_rounded, size: 15),
                          label: Text(m.name, style: const TextStyle(fontSize: 12)),
                          onPressed: () => _triggerMacro(m),
                        ),
                      ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _DemoRetroScreenPainter extends CustomPainter {
  _DemoRetroScreenPainter({
    required this.shipX,
    required this.shipY,
    required this.score,
    required this.tick,
    required this.starSeed,
    required this.consoleName,
    required this.accentColor,
    required this.swapDual,
    required this.isDual,
  });

  final double shipX;
  final double shipY;
  final int score;
  final int tick;
  final double starSeed;
  final String consoleName;
  final Color accentColor;
  final bool swapDual;
  final bool isDual;

  @override
  void paint(Canvas canvas, Size size) {
    final bg = Paint()..color = const Color(0xFF0A0F1F);
    canvas.drawRect(Offset.zero & size, bg);

    final starPaint = Paint()..color = Colors.white70;
    for (var i = 0; i < 36; i++) {
      final sx = ((math.sin(i * 12.9898 + starSeed) * 43758.5453) % 1.0).abs() * size.width;
      final sy = ((i * 29 + tick * (1 + (i % 3))) % math.max(1, size.height.toInt())).toDouble();
      canvas.drawRect(Rect.fromLTWH(sx, sy, 3, 3), starPaint);
    }

    if (isDual) {
      final divider = Paint()
        ..color = Colors.white24
        ..strokeWidth = 2;
      canvas.drawLine(Offset(0, size.height / 2), Offset(size.width, size.height / 2), divider);
    }

    final cx = shipX * size.width;
    final cy = (swapDual ? (1.0 - shipY) : shipY) * size.height;
    final shipPaint = Paint()..color = accentColor;
    final path = Path()
      ..moveTo(cx, cy - 16)
      ..lineTo(cx - 14, cy + 12)
      ..lineTo(cx, cy + 6)
      ..lineTo(cx + 14, cy + 12)
      ..close();
    canvas.drawPath(path, shipPaint);

    final tp = TextPainter(
      text: TextSpan(
        text: '[$consoleName 互動測試畫面]  SCORE: $score\n'
            '橫放自動橫屏 · 豎立自動豎屏 · 支援快速暫存／讀取與倒帶',
        style: const TextStyle(color: Colors.white70, fontSize: 12, height: 1.5),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: math.max(100, size.width - 24));
    tp.paint(canvas, Offset((size.width - tp.width) / 2, 16));
  }

  @override
  bool shouldRepaint(covariant _DemoRetroScreenPainter old) => true;
}

class _FilterOverlayPainter extends CustomPainter {
  _FilterOverlayPainter({required this.mode});
  final VideoFilterMode mode;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.black.withValues(alpha: mode == VideoFilterMode.crtScanlines ? 0.25 : 0.16)
      ..strokeWidth = 1;

    for (double y = 0; y < size.height; y += 4) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
    if (mode == VideoFilterMode.lcdGrid) {
      for (double x = 0; x < size.width; x += 4) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _FilterOverlayPainter old) => old.mode != mode;
}

class _RetroCursorPainter extends CustomPainter {
  _RetroCursorPainter({required this.normPos, required this.clicking});
  final Offset normPos;
  final bool clicking;

  @override
  void paint(Canvas canvas, Size size) {
    final x = normPos.dx * size.width;
    final y = normPos.dy * size.height;

    final arrow = Path()
      ..moveTo(x, y)
      ..lineTo(x, y + 20)
      ..lineTo(x + 5.5, y + 15.5)
      ..lineTo(x + 9.5, y + 23)
      ..lineTo(x + 12.5, y + 21.5)
      ..lineTo(x + 8.5, y + 14)
      ..lineTo(x + 15, y + 14)
      ..close();

    final fill = Paint()
      ..color = clicking ? Colors.yellowAccent : Colors.white
      ..style = PaintingStyle.fill;
    final border = Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(arrow, border);
    canvas.drawPath(arrow, fill);
  }

  @override
  bool shouldRepaint(covariant _RetroCursorPainter old) =>
      old.normPos != normPos || old.clicking != clicking;
}

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../l10n/app_strings.dart';
import '../services/libretro_ffi_service.dart';

enum SyncStatus {
  synced,
  localOnly,
  cloudOnly,
  conflict,
  uploading,
}

enum ScreenOrientationMode {
  autoSensor('autoSensor', '自動感應（橫放橫屏／豎立豎屏）'),
  landscapeOnly('landscapeOnly', '鎖定橫屏'),
  portraitOnly('portraitOnly', '鎖定豎屏');

  const ScreenOrientationMode(this.id, this.label);
  final String id;
  final String label;

  static ScreenOrientationMode fromId(String? id) {
    return ScreenOrientationMode.values.firstWhere(
      (m) => m.id == id,
      orElse: () => ScreenOrientationMode.autoSensor,
    );
  }
}

enum GamepadSkin {
  classicDark('classicDark', '經典黑', Color(0xFF1F2937), Color(0xFF60A5FA)),
  minimalLight('minimalLight', '極簡白', Color(0xFFE5E7EB), Color(0xFF2563EB)),
  retroGray('retroGray', '復古掌機灰', Color(0xFF9CA3AF), Color(0xFF991B1B)),
  neonCyan('neonCyan', '霓虹青', Color(0xFF0F172A), Color(0xFF22D3EE));

  const GamepadSkin(this.id, this.label, this.baseColor, this.accentColor);
  final String id;
  final String label;
  final Color baseColor;
  final Color accentColor;

  static GamepadSkin fromId(String? id) {
    return GamepadSkin.values.firstWhere(
      (s) => s.id == id,
      orElse: () => GamepadSkin.classicDark,
    );
  }
}

enum VideoFilterMode {
  nearest('nearest', '原始像素 (Sharp)'),
  linear('linear', '平滑反鋸齒 (Bilinear)'),
  crtScanlines('crtScanlines', '復古 CRT 掃描線'),
  lcdGrid('lcdGrid', '掌機 LCD 點陣格');

  const VideoFilterMode(this.id, this.label);
  final String id;
  final String label;

  static VideoFilterMode fromId(String? id) {
    return VideoFilterMode.values.firstWhere(
      (f) => f.id == id,
      orElse: () => VideoFilterMode.nearest,
    );
  }
}

enum ScreenAspectMode {
  fitOriginal('fitOriginal', '原始比例 (4:3 / 3:2)'),
  fillScreen('fillScreen', '填滿螢幕'),
  dualTopBottom('dualTopBottom', '上下雙螢幕'),
  dualSideBySide('dualSideBySide', '並排雙螢幕');

  const ScreenAspectMode(this.id, this.label);
  final String id;
  final String label;
}

enum ButtonOutputTargetType {
  joypad,
  keyboard,
  mouse,
  macro,
}

class GamepadOutputTarget {
  const GamepadOutputTarget({
    this.type = ButtonOutputTargetType.joypad,
    this.retroKeyCode = 0,
    this.mouseAction = '',
    this.macroName = '',
    this.macroButtonIds = const [],
    this.macroIntervalMs = 60,
  });

  const GamepadOutputTarget.joypad()
      : type = ButtonOutputTargetType.joypad,
        retroKeyCode = 0,
        mouseAction = '',
        macroName = '',
        macroButtonIds = const [],
        macroIntervalMs = 60;

  const GamepadOutputTarget.keyboard(this.retroKeyCode)
      : type = ButtonOutputTargetType.keyboard,
        mouseAction = '',
        macroName = '',
        macroButtonIds = const [],
        macroIntervalMs = 60;

  const GamepadOutputTarget.mouse(this.mouseAction)
      : type = ButtonOutputTargetType.mouse,
        retroKeyCode = 0,
        macroName = '',
        macroButtonIds = const [],
        macroIntervalMs = 60;

  const GamepadOutputTarget.macro({
    required this.macroName,
    required this.macroButtonIds,
    this.macroIntervalMs = 60,
  })  : type = ButtonOutputTargetType.macro,
        retroKeyCode = 0,
        mouseAction = '';

  final ButtonOutputTargetType type;
  final int retroKeyCode;
  final String mouseAction; // left, right, middle, moveUp, moveDown, moveLeft, moveRight
  final String macroName;
  final List<int> macroButtonIds;
  final int macroIntervalMs;

  static const List<(String, String)> mouseActions = [
    ('left', '滑鼠左鍵'),
    ('right', '滑鼠右鍵'),
    ('middle', '滑鼠中鍵'),
    ('moveUp', '滑鼠游標上移'),
    ('moveDown', '滑鼠游標下移'),
    ('moveLeft', '滑鼠游標左移'),
    ('moveRight', '滑鼠游標右移'),
  ];

  String get displayLabel {
    switch (type) {
      case ButtonOutputTargetType.joypad:
        return '預設手把';
      case ButtonOutputTargetType.keyboard:
        return '鍵盤 ${RetroKey.labelForCode(retroKeyCode)}';
      case ButtonOutputTargetType.mouse:
        for (final item in mouseActions) {
          if (item.$1 == mouseAction) return item.$2;
        }
        return '滑鼠';
      case ButtonOutputTargetType.macro:
        final seq = macroButtonIds.map((b) => RetroButton.labels[b] ?? '$b').join('→');
        return macroName.isNotEmpty ? '一鍵大招：$macroName' : '一鍵大招 ($seq)';
    }
  }

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'retroKeyCode': retroKeyCode,
        'mouseAction': mouseAction,
        'macroName': macroName,
        'macroButtonIds': macroButtonIds,
        'macroIntervalMs': macroIntervalMs,
      };

  factory GamepadOutputTarget.fromJson(Map<String, dynamic> j) {
    final t = ButtonOutputTargetType.values.firstWhere(
      (e) => e.name == j['type'],
      orElse: () => ButtonOutputTargetType.joypad,
    );
    return GamepadOutputTarget(
      type: t,
      retroKeyCode: (j['retroKeyCode'] as int?) ?? 0,
      mouseAction: (j['mouseAction'] as String?) ?? '',
      macroName: (j['macroName'] as String?) ?? '',
      macroButtonIds: ((j['macroButtonIds'] as List?) ?? const []).cast<int>(),
      macroIntervalMs: (j['macroIntervalMs'] as int?) ?? 60,
    );
  }
}

/// Maps logical keyboard & physical Bluetooth/USB gamepad buttons to emulator actions,
/// supports mapping gamepad buttons to Virtual Keyboard, Virtual Mouse, or One-Tap Macro (一鍵大招),
/// and supports per-button Single (單發) vs Turbo (連發) firing modes.
class ControlMappingProfile {
  ControlMappingProfile({
    this.useCustomOverride = false,
    Map<String, int>? actionToKeyId,
    Map<String, String>? actionToGamepadButton,
    Map<String, GamepadOutputTarget>? outputTargets,
    Set<String>? turboActions,
    this.turboIntervalMs = 65,
  })  : actionToKeyId = actionToKeyId ?? Map<String, int>.from(defaultBindings),
        actionToGamepadButton =
            actionToGamepadButton ?? Map<String, String>.from(defaultGamepadBindings),
        outputTargets = outputTargets ?? <String, GamepadOutputTarget>{},
        turboActions = turboActions ?? <String>{};

  bool useCustomOverride;
  // actionKey (e.g. 'up', 'a', 'quickSave', 'quickLoad') -> LogicalKeyboardKey.keyId
  final Map<String, int> actionToKeyId;
  // actionKey (e.g. 'a', 'b', 'r', 'l2') -> canonical physical gamepad button id ('a', 'b', 'r', 'l2'...)
  final Map<String, String> actionToGamepadButton;
  // actionKey -> output target (default joypad, keyboard key, mouse action, or one-tap macro)
  final Map<String, GamepadOutputTarget> outputTargets;
  // actionKeys set to Turbo (連發); absent keys are Single (單發)
  final Set<String> turboActions;
  int turboIntervalMs;

  static const List<(String, String, int?)> actionDefs = [
    ('up', '方向 上 (↑)', RetroButton.up),
    ('down', '方向 下 (↓)', RetroButton.down),
    ('left', '方向 左 (←)', RetroButton.left),
    ('right', '方向 右 (→)', RetroButton.right),
    ('a', '按鍵 A（確認）', RetroButton.a),
    ('b', '按鍵 B（取消）', RetroButton.b),
    ('x', '按鍵 X', RetroButton.x),
    ('y', '按鍵 Y', RetroButton.y),
    ('l', '左肩鍵 L1', RetroButton.l),
    ('r', '右肩鍵 R1', RetroButton.r),
    ('l2', '左扳機 L2', RetroButton.l2),
    ('r2', '右扳機 R2', RetroButton.r2),
    ('start', 'START 開始', RetroButton.start),
    ('select', 'SELECT 選擇', RetroButton.select),
    ('quickSave', '快速暫存檔熱鍵', null),
    ('quickLoad', '快速讀取檔熱鍵', null),
    ('rewind', '按住倒帶熱鍵', null),
    ('fastForward', '遊戲加速熱鍵', null),
    ('menu', '開啟選單熱鍵', null),
  ];

  static String? actionKeyForRetroButton(int bit) {
    for (final def in actionDefs) {
      if (def.$3 == bit) return def.$1;
    }
    return null;
  }

  GamepadOutputTarget targetForAction(String actionKey) =>
      outputTargets[actionKey] ?? const GamepadOutputTarget.joypad();

  bool isTurbo(String actionKey) => turboActions.contains(actionKey);

  static Map<String, int> get defaultBindings => {
        'up': LogicalKeyboardKey.arrowUp.keyId,
        'down': LogicalKeyboardKey.arrowDown.keyId,
        'left': LogicalKeyboardKey.arrowLeft.keyId,
        'right': LogicalKeyboardKey.arrowRight.keyId,
        'a': LogicalKeyboardKey.keyX.keyId,
        'b': LogicalKeyboardKey.keyZ.keyId,
        'x': LogicalKeyboardKey.keyS.keyId,
        'y': LogicalKeyboardKey.keyA.keyId,
        'l': LogicalKeyboardKey.keyQ.keyId,
        'r': LogicalKeyboardKey.keyE.keyId,
        'l2': LogicalKeyboardKey.digit1.keyId,
        'r2': LogicalKeyboardKey.digit2.keyId,
        'start': LogicalKeyboardKey.enter.keyId,
        'select': LogicalKeyboardKey.shiftRight.keyId,
        'quickSave': LogicalKeyboardKey.f1.keyId,
        'quickLoad': LogicalKeyboardKey.f2.keyId,
        'rewind': LogicalKeyboardKey.backspace.keyId,
        'fastForward': LogicalKeyboardKey.tab.keyId,
        'menu': LogicalKeyboardKey.escape.keyId,
      };

  /// Out-of-the-box 1:1 physical gamepad bindings for Logitech F310, Xbox, DualSense, 8BitDo, etc.
  static Map<String, String> get defaultGamepadBindings => {
        'up': 'up',
        'down': 'down',
        'left': 'left',
        'right': 'right',
        'a': 'a',
        'b': 'b',
        'x': 'x',
        'y': 'y',
        'l': 'l',
        'r': 'r',
        'l2': 'l2',
        'r2': 'r2',
        'start': 'start',
        'select': 'select',
      };

  static String keyLabelForId(int? keyId) {
    if (keyId == null) return '未綁定';
    final key = LogicalKeyboardKey.findKeyByKeyId(keyId);
    if (key == null) return 'Key 0x${keyId.toRadixString(16)}';
    if (key.keyLabel.trim().isNotEmpty) return key.keyLabel.toUpperCase();
    return key.debugName ?? 'Key 0x${keyId.toRadixString(16)}';
  }

  String? matchActionForKeyId(int keyId) {
    for (final e in actionToKeyId.entries) {
      if (e.value == keyId) return e.key;
    }
    return null;
  }

  String? matchActionForGamepadButton(String button) {
    for (final e in actionToGamepadButton.entries) {
      if (e.value == button) return e.key;
    }
    return null;
  }

  ControlMappingProfile copy({bool? useCustomOverride}) => ControlMappingProfile(
        useCustomOverride: useCustomOverride ?? this.useCustomOverride,
        actionToKeyId: Map<String, int>.from(actionToKeyId),
        actionToGamepadButton: Map<String, String>.from(actionToGamepadButton),
        outputTargets: Map<String, GamepadOutputTarget>.from(outputTargets),
        turboActions: Set<String>.from(turboActions),
        turboIntervalMs: turboIntervalMs,
      );

  Map<String, dynamic> toJson() => {
        'useCustomOverride': useCustomOverride,
        'actionToKeyId': actionToKeyId,
        'actionToGamepadButton': actionToGamepadButton,
        'outputTargets': outputTargets.map((k, v) => MapEntry(k, v.toJson())),
        'turboActions': turboActions.toList(),
        'turboIntervalMs': turboIntervalMs,
      };

  factory ControlMappingProfile.fromJson(Map<String, dynamic> j) {
    final raw = (j['actionToKeyId'] as Map?) ?? const {};
    final map = Map<String, int>.from(defaultBindings);
    for (final e in raw.entries) {
      if (e.value is int) {
        map[e.key.toString()] = e.value as int;
      }
    }
    final rawPad = (j['actionToGamepadButton'] as Map?) ?? const {};
    final padMap = Map<String, String>.from(defaultGamepadBindings);
    for (final e in rawPad.entries) {
      if (e.value is String && (e.value as String).isNotEmpty) {
        padMap[e.key.toString()] = e.value as String;
      }
    }
    final rawTargets = (j['outputTargets'] as Map?) ?? const {};
    final targets = <String, GamepadOutputTarget>{};
    for (final e in rawTargets.entries) {
      if (e.value is Map) {
        targets[e.key.toString()] =
            GamepadOutputTarget.fromJson(Map<String, dynamic>.from(e.value as Map));
      }
    }
    final turbos = ((j['turboActions'] as List?) ?? const []).map((e) => '$e').toSet();
    return ControlMappingProfile(
      useCustomOverride: (j['useCustomOverride'] as bool?) ?? false,
      actionToKeyId: map,
      actionToGamepadButton: padMap,
      outputTargets: targets,
      turboActions: turbos,
      turboIntervalMs: (j['turboIntervalMs'] as int?) ?? 65,
    );
  }
}

class GameEntry {
  GameEntry({
    required this.id,
    required this.title,
    required this.consoleId,
    required this.romPath,
    required this.romHash,
    this.isFavorite = false,
    this.lastPlayedAt,
    this.playTimeSeconds = 0,
    this.ipsPatchPath,
    this.selectedCoreId,
    this.customCorePath,
    this.skipCorePicker = false,
    this.isBuiltInDemo = false,
    this.coverPath,
    this.coverUrl,
  });

  final String id;
  String title;
  final String consoleId;
  String romPath;
  final String romHash;
  bool isFavorite;
  DateTime? lastPlayedAt;
  int playTimeSeconds;
  String? ipsPatchPath;
  String? selectedCoreId; // Chosen compliant CoreSpec.id for this ROM
  String? customCorePath; // Optional local imported .so/.dll path override
  bool skipCorePicker; // If true, skips pre-launch picker until long-press reset
  final bool isBuiltInDemo;
  String? coverPath; // Local cached or user-picked thumbnail image path
  String? coverUrl; // Optional remote network image URL

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'consoleId': consoleId,
        'romPath': romPath,
        'romHash': romHash,
        'isFavorite': isFavorite,
        'lastPlayedAt': lastPlayedAt?.toIso8601String(),
        'playTimeSeconds': playTimeSeconds,
        'ipsPatchPath': ipsPatchPath,
        'selectedCoreId': selectedCoreId,
        'customCorePath': customCorePath,
        'skipCorePicker': skipCorePicker,
        'isBuiltInDemo': isBuiltInDemo,
        'coverPath': coverPath,
        'coverUrl': coverUrl,
      };

  factory GameEntry.fromJson(Map<String, dynamic> j) => GameEntry(
        id: j['id'] as String,
        title: j['title'] as String,
        consoleId: j['consoleId'] as String,
        romPath: j['romPath'] as String,
        romHash: j['romHash'] as String,
        isFavorite: (j['isFavorite'] as bool?) ?? false,
        lastPlayedAt: j['lastPlayedAt'] != null
            ? DateTime.tryParse(j['lastPlayedAt'] as String)
            : null,
        playTimeSeconds: (j['playTimeSeconds'] as int?) ?? 0,
        ipsPatchPath: j['ipsPatchPath'] as String?,
        selectedCoreId: j['selectedCoreId'] as String?,
        customCorePath: j['customCorePath'] as String?,
        skipCorePicker: (j['skipCorePicker'] as bool?) ?? false,
        isBuiltInDemo: (j['isBuiltInDemo'] as bool?) ?? false,
        coverPath: j['coverPath'] as String?,
        coverUrl: j['coverUrl'] as String?,
      );
}

class SaveSlotRecord {
  static const int sramSlot = 0;
  static const int quickSlot = 99;

  SaveSlotRecord({
    required this.gameHash,
    required this.consoleId,
    required this.gameTitle,
    required this.slotIndex, // 0 = SRAM, 1..10 = Save States, 99 = Quick Save
    required this.localPath,
    required this.localUpdatedAt,
    required this.localSha256,
    this.thumbnailPath,
    this.cloudFileId,
    this.cloudUpdatedAt,
    this.cloudSha256,
    this.syncStatus = SyncStatus.localOnly,
  });

  final String gameHash;
  final String consoleId;
  String gameTitle;
  final int slotIndex;
  final String localPath;
  DateTime localUpdatedAt;
  String localSha256;
  String? thumbnailPath;
  String? cloudFileId;
  DateTime? cloudUpdatedAt;
  String? cloudSha256;
  SyncStatus syncStatus;

  String get slotFileName {
    if (slotIndex == sramSlot) return 'sram.srm';
    if (slotIndex == quickSlot) return 'quick.state';
    return 'slot_${slotIndex.toString().padLeft(2, '0')}.state';
  }

  Map<String, dynamic> toJson() => {
        'gameHash': gameHash,
        'consoleId': consoleId,
        'gameTitle': gameTitle,
        'slotIndex': slotIndex,
        'localPath': localPath,
        'localUpdatedAt': localUpdatedAt.toIso8601String(),
        'localSha256': localSha256,
        'thumbnailPath': thumbnailPath,
        'cloudFileId': cloudFileId,
        'cloudUpdatedAt': cloudUpdatedAt?.toIso8601String(),
        'cloudSha256': cloudSha256,
        'syncStatus': syncStatus.name,
      };

  factory SaveSlotRecord.fromJson(Map<String, dynamic> j) => SaveSlotRecord(
        gameHash: j['gameHash'] as String,
        consoleId: j['consoleId'] as String,
        gameTitle: j['gameTitle'] as String,
        slotIndex: j['slotIndex'] as int,
        localPath: j['localPath'] as String,
        localUpdatedAt: DateTime.parse(j['localUpdatedAt'] as String),
        localSha256: j['localSha256'] as String,
        thumbnailPath: j['thumbnailPath'] as String?,
        cloudFileId: j['cloudFileId'] as String?,
        cloudUpdatedAt: j['cloudUpdatedAt'] != null
            ? DateTime.tryParse(j['cloudUpdatedAt'] as String)
            : null,
        cloudSha256: j['cloudSha256'] as String?,
        syncStatus: SyncStatus.values.firstWhere(
          (e) => e.name == j['syncStatus'],
          orElse: () => SyncStatus.localOnly,
        ),
      );
}

class CheatEntry {
  CheatEntry({
    required this.id,
    required this.gameHash,
    required this.name,
    required this.code,
    this.enabled = true,
  });

  final String id;
  final String gameHash;
  String name;
  String code;
  bool enabled;

  Map<String, dynamic> toJson() => {
        'id': id,
        'gameHash': gameHash,
        'name': name,
        'code': code,
        'enabled': enabled,
      };

  factory CheatEntry.fromJson(Map<String, dynamic> j) => CheatEntry(
        id: j['id'] as String,
        gameHash: j['gameHash'] as String,
        name: j['name'] as String,
        code: j['code'] as String,
        enabled: (j['enabled'] as bool?) ?? true,
      );
}

class MacroCombo {
  MacroCombo({
    required this.id,
    required this.name,
    required this.buttonIds,
    this.intervalMs = 60,
  });

  final String id;
  String name;
  List<int> buttonIds;
  int intervalMs;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'buttonIds': buttonIds,
        'intervalMs': intervalMs,
      };

  factory MacroCombo.fromJson(Map<String, dynamic> j) => MacroCombo(
        id: j['id'] as String,
        name: j['name'] as String,
        buttonIds: (j['buttonIds'] as List).cast<int>(),
        intervalMs: (j['intervalMs'] as int?) ?? 60,
      );
}

class VirtualPadConfig {
  VirtualPadConfig({
    this.showOverlay = true,
    this.opacity = 0.65,
    this.scale = 1.0,
    this.skin = GamepadSkin.classicDark,
    this.dpadOffset = const Offset(0.08, 0.56),
    this.abxyOffset = const Offset(0.76, 0.54),
    this.turboButtons = const <int>{},
    this.macros = const [],
  });

  bool showOverlay;
  double opacity;
  double scale;
  GamepadSkin skin;
  Offset dpadOffset;
  Offset abxyOffset;
  Set<int> turboButtons;
  List<MacroCombo> macros;

  Map<String, dynamic> toJson() => {
        'showOverlay': showOverlay,
        'opacity': opacity,
        'scale': scale,
        'skin': skin.id,
        'dpadDx': dpadOffset.dx,
        'dpadDy': dpadOffset.dy,
        'abxyDx': abxyOffset.dx,
        'abxyDy': abxyOffset.dy,
        'turboButtons': turboButtons.toList(),
        'macros': macros.map((m) => m.toJson()).toList(),
      };

  factory VirtualPadConfig.fromJson(Map<String, dynamic> j) => VirtualPadConfig(
        showOverlay: (j['showOverlay'] as bool?) ?? true,
        opacity: ((j['opacity'] as num?) ?? 0.65).toDouble(),
        scale: ((j['scale'] as num?) ?? 1.0).toDouble(),
        skin: GamepadSkin.fromId(j['skin'] as String?),
        dpadOffset: Offset(
          ((j['dpadDx'] as num?) ?? 0.08).toDouble(),
          ((j['dpadDy'] as num?) ?? 0.56).toDouble(),
        ),
        abxyOffset: Offset(
          ((j['abxyDx'] as num?) ?? 0.76).toDouble(),
          ((j['abxyDy'] as num?) ?? 0.54).toDouble(),
        ),
        turboButtons: ((j['turboButtons'] as List?) ?? const []).cast<int>().toSet(),
        macros: ((j['macros'] as List?) ?? const [])
            .map((e) => MacroCombo.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class LaunchDiagnosis {
  const LaunchDiagnosis({
    required this.missingRom,
    required this.missingCore,
    required this.nativeHostMissing,
    required this.missingBiosWarning,
    required this.reasons,
    this.resolvedCorePath,
  });

  final bool missingRom;
  final bool missingCore;
  final bool nativeHostMissing;
  final bool missingBiosWarning;
  final List<String> reasons;
  final String? resolvedCorePath;

  bool get hasBlockingIssue => missingRom || missingCore || nativeHostMissing;
  bool get canRunNative => !hasBlockingIssue;
}

class PcTranslationConfig {
  PcTranslationConfig({
    this.resolution = '1280x720',
    this.graphicsDriver = 'Turnip (Adreno)',
    this.dxWrapper = 'DXVK 2.x',
    this.box64Preset = 'Intermediate',
    this.audioDriver = 'PulseAudio',
    this.preferredPackage = 'com.winlator',
    this.customPackage = '',
  });

  String resolution;
  String graphicsDriver;
  String dxWrapper;
  String box64Preset;
  String audioDriver;
  String preferredPackage;
  String customPackage;

  static const List<String> resolutions = ['800x600', '1280x720', '1600x900', '1920x1080'];
  static const List<String> drivers = ['Turnip (Adreno)', 'VirGL (Universal)'];
  static const List<String> dxWrappers = ['DXVK 2.x', 'WineD3D', 'VKD3D-Proton'];
  static const List<String> box64Presets = ['Compatibility', 'Intermediate', 'Performance'];
  static const List<String> audioDrivers = ['PulseAudio', 'ALSA'];

  String get effectivePackage =>
      customPackage.trim().isNotEmpty ? customPackage.trim() : preferredPackage;

  Map<String, dynamic> toJson() => {
        'resolution': resolution,
        'graphicsDriver': graphicsDriver,
        'dxWrapper': dxWrapper,
        'box64Preset': box64Preset,
        'audioDriver': audioDriver,
        'preferredPackage': preferredPackage,
        'customPackage': customPackage,
      };

  factory PcTranslationConfig.fromJson(Map<String, dynamic> j) => PcTranslationConfig(
        resolution: (j['resolution'] as String?) ?? '1280x720',
        graphicsDriver: (j['graphicsDriver'] as String?) ?? 'Turnip (Adreno)',
        dxWrapper: (j['dxWrapper'] as String?) ?? 'DXVK 2.x',
        box64Preset: (j['box64Preset'] as String?) ?? 'Intermediate',
        audioDriver: (j['audioDriver'] as String?) ?? 'PulseAudio',
        preferredPackage: (j['preferredPackage'] as String?) ?? 'com.winlator',
        customPackage: (j['customPackage'] as String?) ?? '',
      );
}

class AppSettings {
  AppSettings({
    this.themeMode = ThemeMode.dark,
    this.language = AppLanguage.zhTW,
    this.orientationMode = ScreenOrientationMode.autoSensor,
    this.autoSyncDrive = true,
    this.enableRewind = true,
    this.vibrateFeedback = true,
    this.showFps = false,
    this.videoFilter = VideoFilterMode.nearest,
    this.oauthClientId = '',
    this.oauthClientSecret = '',
    this.cloudSyncFolderPath = '',
    this.customRomsDirPath = '',
    this.customRomsTreeUri = '',
  });

  ThemeMode themeMode;
  AppLanguage language;
  ScreenOrientationMode orientationMode;
  bool autoSyncDrive;
  bool enableRewind;
  bool vibrateFeedback;
  bool showFps;
  VideoFilterMode videoFilter;
  String oauthClientId;
  String oauthClientSecret;
  String cloudSyncFolderPath;
  String customRomsDirPath;
  String customRomsTreeUri;
}

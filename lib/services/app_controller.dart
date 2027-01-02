import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_strings.dart';
import '../models/console_system.dart';
import '../models/emulator_models.dart';
import 'atomic_file.dart';
import 'secure_store.dart';
import 'core_download_service.dart';
import 'free_games_service.dart';
import 'google_drive_sync_service.dart';
import 'lan_transfer_service.dart';
import 'libretro_ffi_service.dart';
import 'netplay_service.dart';
import 'pc_translation_service.dart';

/// Represents a `.exe`, `.com`, or `.bat` file found during folder scanning that passed
/// the non-game exclusion filter and awaits explicit user confirmation before being added.
class PendingExecutableCandidate {
  const PendingExecutableCandidate({
    required this.file,
    required this.consoleId,
    required this.relativePath,
    required this.sizeBytes,
  });

  final File file;
  final String consoleId; // 'pc_win' or 'dos'
  final String relativePath;
  final int sizeBytes;
}

class AppController extends ChangeNotifier {
  AppController();

  final LibretroFfiService ffiService = LibretroFfiService();
  final GoogleDriveSyncService driveService = GoogleDriveSyncService();
  final LanTransferService lanService = LanTransferService();
  final CoreDownloadService coreDownloadService = CoreDownloadService();
  final PcTranslationService pcTranslationService = PcTranslationService();
  final NetplayService netplayService = NetplayService();
  final FreeGameDownloadService freeGameService = FreeGameDownloadService();

  AppSettings settings = AppSettings();
  AppStrings get strings => AppStrings(settings.language);
  PcTranslationConfig pcConfig = PcTranslationConfig();

  List<GameEntry> games = [];
  List<SaveSlotRecord> saveSlots = [];
  List<CheatEntry> cheats = [];
  Map<String, VirtualPadConfig> padConfigs = {};
  Map<String, String> installedCoresById = {}; // coreSpec.id -> core file path
  Map<String, String> bundledCoresById = {}; // coreSpec.id -> libcore_<id>.so inside APK/AAB
  Set<String> disabledBundledCoreIds = {}; // Bundled Android cores removed by user
  Set<String> installedAndroidPcPackages = {}; // Detected installed Wine+Box64+DXVK APKs
  Map<String, String> consoleCoverPaths = {}; // consoleId -> local cached cover image path
  Map<String, String> consoleCoverUrls = {}; // consoleId -> optional remote cover image URL

  // Global shared keyboard/gamepad profile + optional per-game overrides (keyed by game.romHash)
  ControlMappingProfile globalControlProfile = ControlMappingProfile();
  Map<String, ControlMappingProfile> gameControlProfiles = {};

  Directory? appDataDir;
  Directory get defaultRomsDir => Directory(p.join(appDataDir!.path, 'roms'));

  /// Decodes Android SAF `content://.../tree/primary%3A...` URIs into a
  /// clean storage path (e.g. `/storage/emulated/0/Games`) so custom folder
  /// settings never revert to defaultRomsDir after SAF approval.
  static String decodeAndroidTreeUri(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (!trimmed.startsWith('content://') && !trimmed.startsWith('/tree/')) {
      return trimmed;
    }
    final treeIdx = trimmed.indexOf('/tree/');
    if (treeIdx < 0) return trimmed;
    var encoded = trimmed.substring(treeIdx + 6);
    final docIdx = encoded.indexOf('/document/');
    if (docIdx >= 0) encoded = encoded.substring(0, docIdx);
    final decoded = Uri.decodeComponent(encoded);
    final colon = decoded.indexOf(':');
    if (colon < 0) return trimmed;
    final vol = decoded.substring(0, colon);
    final rel = decoded.substring(colon + 1);
    if (vol.toLowerCase() == 'primary') {
      return rel.isEmpty ? '/storage/emulated/0' : '/storage/emulated/0/$rel';
    }
    return rel.isEmpty ? '/storage/$vol' : '/storage/$vol/$rel';
  }

  /// Display path shown in Settings & Custom Folder dialog (never jumps back to default).
  String get displayRomsDirPath {
    final custom = settings.customRomsDirPath.trim();
    if (custom.isNotEmpty) {
      return decodeAndroidTreeUri(custom);
    }
    final tree = settings.customRomsTreeUri.trim();
    if (tree.isNotEmpty) return decodeAndroidTreeUri(tree);
    return defaultRomsDir.path;
  }

  Directory get romsDir {
    final custom = settings.customRomsDirPath.trim();
    if (custom.isNotEmpty) {
      final resolved = decodeAndroidTreeUri(custom);
      if (!resolved.startsWith('content://') && !resolved.startsWith('/tree/')) {
        return Directory(resolved);
      }
    }
    return defaultRomsDir;
  }

  Directory get savesDir => Directory(p.join(appDataDir!.path, 'saves'));
  Directory get biosDir => Directory(p.join(appDataDir!.path, 'bios'));
  Directory get coresDir => Directory(p.join(appDataDir!.path, 'cores'));
  Directory get screenshotsDir => Directory(p.join(appDataDir!.path, 'screenshots'));
  Directory get coversDir => Directory(p.join(appDataDir!.path, 'covers'));
  Directory get consoleCoversDir => Directory(p.join(appDataDir!.path, 'console_covers'));

  bool isInitialized = false;
  bool isSyncing = false;
  String? lastSyncBanner;

  Future<void> initialize({Directory? overrideAppDataDir}) async {
    if (isInitialized) return;
    final prefs = await SharedPreferences.getInstance();

    final themeIndex = prefs.getInt('theme_mode') ?? ThemeMode.dark.index;
    final savedCustom = prefs.getString('custom_roms_dir_path') ?? '';
    final savedTree = prefs.getString('custom_roms_tree_uri') ?? '';
    settings = AppSettings(
      themeMode: ThemeMode.values[themeIndex.clamp(0, ThemeMode.values.length - 1)],
      language: AppLanguage.fromCode(prefs.getString('language')),
      orientationMode: ScreenOrientationMode.fromId(prefs.getString('orientation_mode')),
      autoSyncDrive: prefs.getBool('auto_sync_drive') ?? true,
      enableRewind: prefs.getBool('enable_rewind') ?? true,
      vibrateFeedback: prefs.getBool('vibrate_feedback') ?? true,
      showFps: prefs.getBool('show_fps') ?? false,
      videoFilter: VideoFilterMode.fromId(prefs.getString('video_filter')),
      oauthClientId: prefs.getString('oauth_client_id') ?? '',
      oauthClientSecret: await SecureStore.readMigrating(prefs, 'oauth_client_secret') ?? '',
      cloudSyncFolderPath: prefs.getString('cloud_sync_folder_path') ?? '',
      customRomsDirPath: savedCustom.startsWith('content://')
          ? decodeAndroidTreeUri(savedCustom)
          : savedCustom,
      customRomsTreeUri: savedTree.isNotEmpty
          ? savedTree
          : (savedCustom.startsWith('content://') ? savedCustom : ''),
    );

    if (overrideAppDataDir != null) {
      appDataDir = overrideAppDataDir;
    } else {
      try {
        appDataDir = await getApplicationSupportDirectory();
      } catch (_) {
        try {
          appDataDir = await getApplicationDocumentsDirectory();
        } catch (_) {
          appDataDir = await Directory.systemTemp.createTemp('handheld_emulator_');
        }
      }
    }
    for (final d in [defaultRomsDir, savesDir, biosDir, coresDir, screenshotsDir]) {
      await d.create(recursive: true);
    }

    _loadJsonList(prefs.getString('games_json'), (m) => GameEntry.fromJson(m), games);
    _loadJsonList(prefs.getString('saves_json'), (m) => SaveSlotRecord.fromJson(m), saveSlots);
    _loadJsonList(prefs.getString('cheats_json'), (m) => CheatEntry.fromJson(m), cheats);

    final coresByIdJson = prefs.getString('cores_by_id_json');
    if (coresByIdJson != null) {
      installedCoresById = (jsonDecode(coresByIdJson) as Map<String, dynamic>)
          .map((k, v) => MapEntry(k, v.toString()));
    }
    // Backward-compatible migration from v1.1.0 `cores_json` (consoleId -> path)
    final legacyCoresJson = prefs.getString('cores_json');
    if (legacyCoresJson != null && installedCoresById.isEmpty) {
      final legacy = (jsonDecode(legacyCoresJson) as Map<String, dynamic>)
          .map((k, v) => MapEntry(k, v.toString()));
      for (final e in legacy.entries) {
        final sys = ConsoleCatalog.byId(e.key);
        installedCoresById.putIfAbsent(sys.defaultCore.id, () => e.value);
      }
    }

    final padsJson = prefs.getString('pads_json');
    if (padsJson != null) {
      padConfigs = (jsonDecode(padsJson) as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, VirtualPadConfig.fromJson(v as Map<String, dynamic>)),
      );
    }

    final globalCtrlJson = prefs.getString('global_control_profile_json');
    if (globalCtrlJson != null) {
      try {
        globalControlProfile =
            ControlMappingProfile.fromJson(jsonDecode(globalCtrlJson) as Map<String, dynamic>);
      } catch (_) {}
    }

    final gameCtrlsJson = prefs.getString('game_control_profiles_json');
    if (gameCtrlsJson != null) {
      try {
        gameControlProfiles = (jsonDecode(gameCtrlsJson) as Map<String, dynamic>).map(
          (k, v) => MapEntry(k, ControlMappingProfile.fromJson(v as Map<String, dynamic>)),
        );
      } catch (_) {}
    }

    final pcConfigJson = prefs.getString('pc_translation_config_json');
    if (pcConfigJson != null) {
      try {
        pcConfig =
            PcTranslationConfig.fromJson(jsonDecode(pcConfigJson) as Map<String, dynamic>);
      } catch (_) {}
    }

    final disabledBundledJson = prefs.getString('disabled_bundled_cores_json');
    if (disabledBundledJson != null) {
      try {
        disabledBundledCoreIds = (jsonDecode(disabledBundledJson) as List)
            .map((e) => e.toString())
            .toSet();
      } catch (_) {}
    }

    final consoleCoverPathsJson = prefs.getString('console_cover_paths_json');
    if (consoleCoverPathsJson != null) {
      try {
        consoleCoverPaths = (jsonDecode(consoleCoverPathsJson) as Map<String, dynamic>)
            .map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {}
    }

    final consoleCoverUrlsJson = prefs.getString('console_cover_urls_json');
    if (consoleCoverUrlsJson != null) {
      try {
        consoleCoverUrls = (jsonDecode(consoleCoverUrlsJson) as Map<String, dynamic>)
            .map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {}
    }

    await driveService.loadSavedSession();
    final rawBundled = await pcTranslationService.discoverBundledAndroidCores();
    if (kGooglePlayBuild) {
      final disallowedIds = {
        for (final sys in ConsoleCatalog.all)
          for (final c in sys.availableCores)
            if (!CoreDownloadService.isCoreAllowedInCurrentBuild(c)) c.id,
      };
      rawBundled.removeWhere((id, _) => disallowedIds.contains(id));
    }
    bundledCoresById = Map<String, String>.from(rawBundled);
    if (!kGooglePlayBuild) {
      await refreshInstalledPcRuntimes();
    }
    ffiService.init();
    await applySystemOrientation();

    isInitialized = true;
    notifyListeners();
  }

  void _loadJsonList<T>(
    String? raw,
    T Function(Map<String, dynamic>) parser,
    List<T> target,
  ) {
    if (raw == null || raw.isEmpty) return;
    try {
      final list = jsonDecode(raw) as List;
      target
        ..clear()
        ..addAll(list.map((e) => parser(e as Map<String, dynamic>)));
    } catch (_) {}
  }

  Future<void> _saveSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('theme_mode', settings.themeMode.index);
    await prefs.setString('language', settings.language.code);
    await prefs.setString('orientation_mode', settings.orientationMode.id);
    await prefs.setBool('auto_sync_drive', settings.autoSyncDrive);
    await prefs.setBool('enable_rewind', settings.enableRewind);
    await prefs.setBool('vibrate_feedback', settings.vibrateFeedback);
    await prefs.setBool('show_fps', settings.showFps);
    await prefs.setString('video_filter', settings.videoFilter.id);
    await prefs.setString('oauth_client_id', settings.oauthClientId);
    await SecureStore.writeSecret(prefs, 'oauth_client_secret', settings.oauthClientSecret);
    await prefs.setString('cloud_sync_folder_path', settings.cloudSyncFolderPath);
    await prefs.setString('custom_roms_dir_path', settings.customRomsDirPath);
    await prefs.setString('custom_roms_tree_uri', settings.customRomsTreeUri);
  }

  Future<void> _saveMetadata() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('games_json', jsonEncode(games.map((e) => e.toJson()).toList()));
    await prefs.setString('saves_json', jsonEncode(saveSlots.map((e) => e.toJson()).toList()));
    await prefs.setString('cheats_json', jsonEncode(cheats.map((e) => e.toJson()).toList()));
    await prefs.setString('cores_by_id_json', jsonEncode(installedCoresById));
    await prefs.setString('disabled_bundled_cores_json', jsonEncode(disabledBundledCoreIds.toList()));
    await prefs.setString('console_cover_paths_json', jsonEncode(consoleCoverPaths));
    await prefs.setString('console_cover_urls_json', jsonEncode(consoleCoverUrls));
    await prefs.setString(
      'pads_json',
      jsonEncode(padConfigs.map((k, v) => MapEntry(k, v.toJson()))),
    );
    await prefs.setString(
      'global_control_profile_json',
      jsonEncode(globalControlProfile.toJson()),
    );
    await prefs.setString(
      'game_control_profiles_json',
      jsonEncode(gameControlProfiles.map((k, v) => MapEntry(k, v.toJson()))),
    );
    await prefs.setString(
      'pc_translation_config_json',
      jsonEncode(pcConfig.toJson()),
    );
  }

  // --- Appearance, Language & Auto Orientation ---
  Future<void> setThemeMode(ThemeMode mode) async {
    settings.themeMode = mode;
    await _saveSettings();
    notifyListeners();
  }

  Future<void> setLanguage(AppLanguage lang) async {
    settings.language = lang;
    await _saveSettings();
    notifyListeners();
  }

  Future<void> setOrientationMode(ScreenOrientationMode mode) async {
    settings.orientationMode = mode;
    await _saveSettings();
    await applySystemOrientation();
    notifyListeners();
  }

  Future<void> applySystemOrientation() async {
    try {
      if (Platform.isAndroid) {
        // Use Android ActivityInfo.SCREEN_ORIENTATION_SENSOR directly so turning the phone
        // sideways rotates to landscape even when system Portrait Lock is turned ON.
        await pcTranslationService.setNativeAndroidOrientation(settings.orientationMode.id);
        return;
      }
      switch (settings.orientationMode) {
        case ScreenOrientationMode.autoSensor:
          await SystemChrome.setPreferredOrientations([
            DeviceOrientation.portraitUp,
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
        case ScreenOrientationMode.landscapeOnly:
          await SystemChrome.setPreferredOrientations([
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ]);
        case ScreenOrientationMode.portraitOnly:
          await SystemChrome.setPreferredOrientations([
            DeviceOrientation.portraitUp,
          ]);
      }
    } catch (_) {
      // Ignore in headless test environments
    }
  }

  Future<void> updateEmulationSettings({
    bool? autoSyncDrive,
    bool? enableRewind,
    bool? vibrateFeedback,
    bool? showFps,
    VideoFilterMode? videoFilter,
  }) async {
    if (autoSyncDrive != null) settings.autoSyncDrive = autoSyncDrive;
    if (enableRewind != null) settings.enableRewind = enableRewind;
    if (vibrateFeedback != null) settings.vibrateFeedback = vibrateFeedback;
    if (showFps != null) settings.showFps = showFps;
    if (videoFilter != null) settings.videoFilter = videoFilter;
    await _saveSettings();
    notifyListeners();
  }

  Future<void> updateOAuthConfig(String clientId, String clientSecret) async {
    settings.oauthClientId = clientId.trim();
    settings.oauthClientSecret = clientSecret.trim();
    await _saveSettings();
    notifyListeners();
  }

  /// Parses a Google Cloud `client_secret_*.json` file so users don't have to copy-paste strings.
  Future<({bool ok, String message})> importGoogleOAuthJsonFile(File jsonFile) async {
    try {
      final raw = await jsonFile.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return (ok: false, message: 'JSON 格式不正確，請選擇從 Google Cloud 下載的用戶端憑證 JSON。');
      }
      final section = (decoded['installed'] as Map?) ??
          (decoded['web'] as Map?) ??
          decoded;
      final clientId = (section['client_id'] ?? '').toString().trim();
      final clientSecret = (section['client_secret'] ?? '').toString().trim();
      if (clientId.isEmpty) {
        return (ok: false, message: '檔案中找不到 client_id，請確認這是 Google OAuth 憑證 JSON 檔。');
      }
      await updateOAuthConfig(clientId, clientSecret);
      return (
        ok: true,
        message: '已自動匯入 Google OAuth 用戶端設定！現在可以直接點擊登入 Google 雲端硬碟。',
      );
    } catch (e) {
      return (ok: false, message: '讀取 JSON 失敗：$e');
    }
  }

  Future<void> setCloudSyncFolder(String folderPath) async {
    settings.cloudSyncFolderPath = folderPath.trim();
    await _saveSettings();
    notifyListeners();
  }

  Future<void> updatePcConfig(PcTranslationConfig config) async {
    pcConfig = config;
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> refreshInstalledPcRuntimes() async {
    final pkgs = await pcTranslationService.detectInstalledAndroidRuntimes(
      customPackage: pcConfig.customPackage,
    );
    installedAndroidPcPackages = pkgs.toSet();
    notifyListeners();
  }

  // --- Multi-Core Helpers & Per-ROM Core Binding / Reset ---
  bool isBundledCore(String coreId) =>
      bundledCoresById.containsKey(coreId) && !disabledBundledCoreIds.contains(coreId);

  File? getDownloadedCoreFile(String coreId) {
    final path = installedCoresById[coreId];
    if (path != null && File(path).existsSync() && File(path).lengthSync() > 0) {
      return File(path);
    }
    return null;
  }

  bool isCoreInstalled(String coreId) {
    if (CoreDownloadService.isCoreBlocked(coreId)) return false;
    if (isBundledCore(coreId)) return true;
    final pcSys = ConsoleCatalog.byId('pc_win');
    for (final c in pcSys.availableCores) {
      if (c.id == coreId && c.isApkInstallerCore) {
        if (Platform.isWindows && c.id == 'wine_box64_dxvk') return true;
        if (Platform.isAndroid && c.androidPackageName != null) {
          return installedAndroidPcPackages.contains(c.androidPackageName);
        }
      }
    }
    final path = installedCoresById[coreId];
    return path != null && File(path).existsSync() && File(path).lengthSync() > 0;
  }

  bool hasAnyCoreForConsole(ConsoleSystem sys) {
    if (sys.isPcTranslationLayer) {
      return Platform.isWindows ||
          installedAndroidPcPackages.isNotEmpty ||
          sys.availableCores.any((c) => isCoreInstalled(c.id));
    }
    return sys.availableCores.any((c) => isCoreInstalled(c.id));
  }

  CoreSpec resolveSelectedCoreSpec(GameEntry game) {
    final sys = ConsoleCatalog.byId(game.consoleId);
    if (game.selectedCoreId != null && !CoreDownloadService.isCoreBlocked(game.selectedCoreId!)) {
      return sys.coreById(game.selectedCoreId);
    }
    // Prefer an already-installed or bundled core for this console if available
    for (final c in sys.availableCores) {
      if (isCoreInstalled(c.id)) return c;
    }
    return sys.defaultCore;
  }

  String? resolveCorePathForGame(GameEntry game) {
    if (game.customCorePath != null &&
        game.customCorePath!.isNotEmpty &&
        File(game.customCorePath!).existsSync()) {
      return game.customCorePath;
    }
    final spec = resolveSelectedCoreSpec(game);
    if (isBundledCore(spec.id)) {
      final bundled = bundledCoresById[spec.id];
      if (bundled != null && bundled.isNotEmpty) {
        return bundled;
      }
    }
    final path = installedCoresById[spec.id];
    if (path != null && File(path).existsSync() && File(path).lengthSync() > 0) {
      return path;
    }
    return null;
  }

  Future<void> setGameCoreSelection(
    GameEntry game, {
    String? coreId,
    String? customCorePath,
    bool? skipCorePicker,
  }) async {
    if (coreId != null) {
      game.selectedCoreId = coreId;
      game.customCorePath = null;
    }
    if (customCorePath != null) {
      game.customCorePath = customCorePath;
    }
    if (skipCorePicker != null) {
      game.skipCorePicker = skipCorePicker;
    }
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> resetGameCoreSelection(GameEntry game) async {
    game.selectedCoreId = null;
    game.customCorePath = null;
    game.skipCorePicker = false;
    await _saveMetadata();
    notifyListeners();
  }

  // --- Launch Health Diagnostics ---
  LaunchDiagnosis diagnoseGame(GameEntry game) {
    if (game.isBuiltInDemo) {
      return const LaunchDiagnosis(
        missingRom: false,
        missingCore: false,
        nativeHostMissing: false,
        missingBiosWarning: false,
        reasons: [],
      );
    }

    final sys = ConsoleCatalog.byId(game.consoleId);

    // PC Translation Layer games run natively on Win11 or via Android Wine+Box64+DXVK bridge
    if (sys.isPcTranslationLayer) {
      final exeFile = File(game.romPath);
      final missingExe = !exeFile.existsSync() || exeFile.lengthSync() == 0;
      return LaunchDiagnosis(
        missingRom: missingExe,
        missingCore: false,
        nativeHostMissing: false,
        missingBiosWarning: false,
        reasons: [
          if (missingExe)
            '【找不到 PC 執行檔】路徑：${game.romPath}。請重新匯入 .exe / .bat 執行檔。',
        ],
      );
    }

    final coreSpec = resolveSelectedCoreSpec(game);
    final reasons = <String>[];

    // 1. Check ROM existence (unless core explicitly supports running without ROM, e.g. 2048)
    var missingRom = false;
    if (!coreSpec.supportsNoGame) {
      final romFile = File(game.romPath);
      final romExists = romFile.existsSync() && romFile.lengthSync() > 0;
      missingRom = !romExists;
      if (missingRom) {
        reasons.add(
          '【無 ROM 檔案】找不到遊戲 ROM（路徑：${game.romPath}）。原因：原始 ROM 可能已被手動刪除、移動或尚未匯入，請重新匯入 ROM 檔案。',
        );
      }
    }

    // 2. Check Libretro core existence
    final corePath = resolveCorePathForGame(game);
    final missingCore = corePath == null;
    if (missingCore) {
      reasons.add(
        '【無合規核心】尚未安裝「${coreSpec.displayName}」（${coreSpec.id}，授權：${coreSpec.license}）。'
        '原因：請點擊下方「手動下載核心」或改選其他已安裝的合規核心，或從本機匯入 .so／.dll 檔案。',
      );
    }

    // 3. Native C++ host check
    final nativeMissing = !ffiService.isNativeAvailable;
    if (nativeMissing) {
      reasons.add(
        '【原生宿主未載入】無法載入 libretro_host 原生引擎（原因：${ffiService.lastError}）。',
      );
    }

    // 4. Optional BIOS warning (non-blocking)
    var missingBiosWarning = false;
    if (sys.requiresBios) {
      final hasAnyBios = biosDir.existsSync() &&
          biosDir.listSync().whereType<File>().isNotEmpty;
      if (!hasAnyBios) {
        missingBiosWarning = true;
        reasons.add(
          '【BIOS 提醒】${sys.shortName} 主機通常需要自備 BIOS（參考檔名：${sys.biosHints.join("、")}），若進入遊戲黑屏請先匯入 BIOS。',
        );
      }
    }

    return LaunchDiagnosis(
      missingRom: missingRom,
      missingCore: missingCore,
      nativeHostMissing: nativeMissing,
      missingBiosWarning: missingBiosWarning,
      reasons: reasons,
      resolvedCorePath: corePath,
    );
  }

  // --- Games, Rename, Delete ROM, Cores, BIOS ---
  GameEntry createDemoGame({String consoleId = 'gba'}) => GameEntry(
        id: 'builtin_demo_$consoleId',
        title: '掌機模擬器 · 互動測試卡帶 ($consoleId)',
        consoleId: consoleId,
        romPath: 'builtin://demo',
        romHash: 'demo_${consoleId}_v1',
        isBuiltInDemo: true,
      );

  /// Returns games sorted with the most recently launched game always at the very top.
  List<GameEntry> get sortedGamesByRecent {
    final copy = List<GameEntry>.from(games);
    copy.sort((a, b) {
      if (a.lastPlayedAt != null && b.lastPlayedAt != null) {
        return b.lastPlayedAt!.compareTo(a.lastPlayedAt!);
      }
      if (a.lastPlayedAt != null) return -1;
      if (b.lastPlayedAt != null) return 1;
      return 0;
    });
    return copy;
  }

  Future<void> markGameLaunched(GameEntry game) async {
    game.lastPlayedAt = DateTime.now();
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> setCustomRomsDirectory(String folderPath, {String? treeUri}) async {
    final trimmed = folderPath.trim();
    final trimmedTree = (treeUri ?? '').trim();
    if (trimmed.isEmpty && trimmedTree.isEmpty) {
      settings.customRomsDirPath = '';
      settings.customRomsTreeUri = '';
    } else if (trimmed.startsWith('content://')) {
      settings.customRomsTreeUri = trimmed;
      settings.customRomsDirPath = decodeAndroidTreeUri(trimmed);
    } else {
      settings.customRomsDirPath = trimmed;
      settings.customRomsTreeUri = trimmedTree;
    }
    await _saveSettings();
    notifyListeners();
  }

  static const List<String> _romIndexExtPriority = [
    'm3u',
    'cue',
    'gdi',
    'ccd',
    'toc',
    'pbp',
    'chd',
    'iso',
    'img',
    'bin',
    'conf',
    'bat',
    'exe',
    'com',
  ];

  static const Set<String> _dosTsrDrivers = {
    'dosjp.com',
    'dosv.com',
    'dosvfont.com',
    'jfont.com',
    'dispv.com',
    'chej.com',
    'vtext.com',
    'fontx.com',
    'dosvsv.com',
    'et3.com',
    'et24.com',
    'kc.com',
  };

  static const Set<String> _dosUtilityNames = {
    'setup.exe',
    'setup.com',
    'setup.bat',
    'install.exe',
    'install.com',
    'install.bat',
    'setsound.exe',
    'setsound.com',
    'config.exe',
    'config.com',
    'config.bat',
    'sound.exe',
    'sndsetup.exe',
    'mouse.com',
    'mouse.exe',
    'ctmouse.exe',
    'ctmouse.com',
    'dos4gw.exe',
    'dos32a.exe',
    'cwsdpmi.exe',
    'himem.sys',
    'emm386.exe',
    'smartdrv.exe',
    'command.com',
    'uninst.exe',
    'uninstall.exe',
    'readme.exe',
    'readme.com',
  };

  static bool _isDosTsrDriver(String fileNameLower) =>
      _dosTsrDrivers.contains(fileNameLower);

  static bool _isDosUtility(String fileNameLower) =>
      _dosUtilityNames.contains(fileNameLower) ||
      fileNameLower == 'he_boot.bat' ||
      fileNameLower.startsWith('he_game.') ||
      fileNameLower.startsWith('he_tsr.') ||
      fileNameLower.startsWith('_he_') ||
      fileNameLower.startsWith('uninst') ||
      fileNameLower.startsWith('setup') ||
      fileNameLower.startsWith('install');

  /// Smart DOS / DOS/V launcher picker for extracted `.zip` archives.
  ///
  /// Fixes two classic DOS/V issues:
  /// 1. Picking `DOSJP.COM` alphabetically (stops at `C:\>` after TSR install).
  /// 2. Launching the game `.EXE` without loading `DOSJP.COM` first (renders `XXXXXXXX`).
  ///
  /// If a DOS/V TSR driver (e.g. `DOSJP.COM`) coexists with a main game executable
  /// and no `.bat` invokes both, generates strict 8.3 `HE_BOOT.BAT` (CRLF) in that
  /// directory to load the TSR first and then launch the game automatically.
  static String? resolveDosExtractedBootPath(
    List<File> files,
    Set<String> allowedExts, {
    String? gameTitleHint,
  }) {
    final existing = files.where((f) => f.existsSync() && f.lengthSync() > 0).toList();
    if (existing.isEmpty) return null;

    bool isAllowed(String ext) => allowedExts.isEmpty || allowedExts.contains(ext);

    // 1. Existing .conf file (highest priority if core allows conf)
    if (isAllowed('conf')) {
      final confs = existing
          .where((f) => p.extension(f.path).toLowerCase() == '.conf')
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      if (confs.isNotEmpty) return confs.first.path;
    }

    // Detect any DOS/V CJK TSR driver (e.g. DOSJP.COM)
    final tsrFiles = existing.where((f) {
      final base = p.basename(f.path).toLowerCase();
      return _isDosTsrDriver(base);
    }).toList();

    // Collect candidate game .bat files (excluding setup/install/_he_*/he_boot.bat)
    final batFiles = existing.where((f) {
      final base = p.basename(f.path).toLowerCase();
      return base.endsWith('.bat') && !_isDosUtility(base);
    }).toList();

    // Collect candidate main game executables (.exe / .com, excluding TSRs & utilities)
    final gameExes = existing.where((f) {
      final base = p.basename(f.path).toLowerCase();
      final ext = p.extension(base).replaceFirst('.', '');
      if (ext != 'exe' && ext != 'com') return false;
      if (_isDosTsrDriver(base) || _isDosUtility(base)) return false;
      return true;
    }).toList();

    final titleNorm = (gameTitleHint ?? '')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), '');

    int scoreEntry(File f) {
      final base = p.basename(f.path).toLowerCase();
      final stem = p.basenameWithoutExtension(base);
      final parentNorm = p.basename(f.parent.path).toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
      var score = 0;
      if (stem == 'play' || stem == 'start' || stem == 'go' || stem == 'run' || stem == 'game') {
        score += 40;
      }
      if (parentNorm.isNotEmpty && stem == parentNorm) {
        score += 50;
      }
      if (titleNorm.isNotEmpty && (stem == titleNorm || titleNorm.contains(stem) || stem.contains(titleNorm))) {
        score += 35;
      }
      if (base.endsWith('.bat')) score += 20;
      if (base.endsWith('.exe')) score += 10;
      return score;
    }

    batFiles.sort((a, b) {
      final sc = scoreEntry(b).compareTo(scoreEntry(a));
      return sc != 0 ? sc : a.path.compareTo(b.path);
    });
    gameExes.sort((a, b) {
      final sc = scoreEntry(b).compareTo(scoreEntry(a));
      if (sc != 0) return sc;
      // Prefer larger main executable over tiny helper stubs
      return b.lengthSync().compareTo(a.lengthSync());
    });

    // 2. If a DOS/V TSR driver exists (e.g. DOSJP.COM):
    if (tsrFiles.isNotEmpty && isAllowed('bat')) {
      final tsr = tsrFiles.first;
      final tsrDir = tsr.parent.path;
      final tsrBase = p.basename(tsr.path);
      final tsrStemLower = p.basenameWithoutExtension(tsrBase).toLowerCase();

      // Check if an existing .bat in the same directory already invokes the TSR driver
      for (final bat in batFiles) {
        if (bat.parent.path == tsrDir) {
          try {
            final content = bat.readAsStringSync().toLowerCase();
            if (content.contains(tsrStemLower)) {
              return bat.path;
            }
          } catch (_) {}
        }
      }

      // Otherwise pick the best launch target in the same directory (prefer .bat, else main .exe/.com)
      final sameDirBat = batFiles.where((f) => f.parent.path == tsrDir).toList();
      final sameDirExe = gameExes.where((f) => f.parent.path == tsrDir).toList();
      final launchTarget = sameDirBat.isNotEmpty
          ? sameDirBat.first
          : (sameDirExe.isNotEmpty ? sameDirExe.first : null);

      if (launchTarget != null) {
        final safeTsr = _ensureDos83LauncherTarget(tsr, fallbackStem: 'HE_TSR');
        final safeTarget = _ensureDos83LauncherTarget(launchTarget, fallbackStem: 'HE_GAME');
        final isBatTarget = safeTarget.toLowerCase().endsWith('.bat');
        // Clean up any legacy non-8.3 launcher from v2.4.5 if present
        final legacyBat = File(p.join(tsrDir, '_he_dosv_boot.bat'));
        if (legacyBat.existsSync()) {
          try {
            legacyBat.deleteSync();
          } catch (_) {}
        }
        // Strict MS-DOS 8.3 uppercase ASCII filename (7 + 3 chars) and pure ASCII content
        final autoBat = File(p.join(tsrDir, 'HE_BOOT.BAT'));
        final script = '@echo off\r\n'
            '$safeTsr\r\n'
            '${isBatTarget ? 'call $safeTarget' : safeTarget}\r\n';
        autoBat.writeAsBytesSync(ascii.encode(script), flush: true);
        return autoBat.path;
      }
    }

    // 3. No DOS/V TSR auto-wrap needed: prefer .bat -> main .exe -> .com
    if (isAllowed('bat') && batFiles.isNotEmpty) {
      return batFiles.first.path;
    }
    for (final exe in gameExes) {
      final ext = p.extension(exe.path).toLowerCase().replaceFirst('.', '');
      if (isAllowed(ext)) return exe.path;
    }
    return _pickPreferredExtractedRom(existing, allowedExts);
  }

  static final RegExp _dos83CharRe = RegExp(r"^[A-Za-z0-9_!#$%&'()\-\@^`{}~]+$");

  /// Returns true iff [fileName] is a strict MS-DOS 8.3 pure-ASCII filename
  /// without spaces or non-ASCII (e.g. CJK) characters.
  static bool isValidDos83Name(String fileName) {
    if (fileName.isEmpty || fileName.contains(' ')) return false;
    final dotIdx = fileName.indexOf('.');
    if (dotIdx == 0) return false;
    if (dotIdx < 0) {
      return fileName.length <= 8 && _dos83CharRe.hasMatch(fileName);
    }
    if (fileName.indexOf('.', dotIdx + 1) >= 0) return false; // multiple dots
    final stem = fileName.substring(0, dotIdx);
    final ext = fileName.substring(dotIdx + 1);
    return stem.isNotEmpty &&
        stem.length <= 8 &&
        ext.isNotEmpty &&
        ext.length <= 3 &&
        _dos83CharRe.hasMatch(stem) &&
        _dos83CharRe.hasMatch(ext);
  }

  static String _ensureDos83LauncherTarget(File target, {required String fallbackStem}) {
    final base = p.basename(target.path);
    if (isValidDos83Name(base)) {
      return base.toUpperCase();
    }
    final rawExt = p.extension(base).replaceFirst('.', '').toUpperCase();
    final safeExt = (rawExt.isNotEmpty && rawExt.length <= 3 && _dos83CharRe.hasMatch(rawExt))
        ? rawExt
        : 'EXE';
    final aliasName = '${fallbackStem.toUpperCase()}.$safeExt';
    final aliasFile = File(p.join(target.parent.path, aliasName));
    if (!aliasFile.existsSync() || aliasFile.lengthSync() != target.lengthSync()) {
      target.copySync(aliasFile.path);
    }
    return aliasName;
  }

  static bool _zipNeedsDosVAutoBoot(Archive archive) {
    var hasTsr = false;
    var hasGameExe = false;
    var hasBatInvokingTsr = false;
    final tsrStems = <String>[];

    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      final base = p.posix.basename(entry.name).toLowerCase();
      if (_isDosTsrDriver(base)) {
        hasTsr = true;
        tsrStems.add(p.posix.basenameWithoutExtension(base));
      } else if ((base.endsWith('.exe') || base.endsWith('.com')) && !_isDosUtility(base)) {
        hasGameExe = true;
      }
    }
    if (!hasTsr || !hasGameExe) return false;

    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      final base = p.posix.basename(entry.name).toLowerCase();
      if (base.endsWith('.bat') && !_isDosUtility(base)) {
        try {
          final text = utf8.decode(entry.content as List<int>, allowMalformed: true).toLowerCase();
          if (tsrStems.any((s) => text.contains(s))) {
            hasBatInvokingTsr = true;
            break;
          }
        } catch (_) {}
      }
    }
    return !hasBatInvokingTsr;
  }

  static String? _pickPreferredExtractedRom(List<File> files, Set<String> allowedExts) {
    final matching = files.where((f) {
      final ext = p.extension(f.path).toLowerCase().replaceFirst('.', '');
      return (allowedExts.isEmpty || allowedExts.contains(ext)) &&
          f.existsSync() &&
          f.lengthSync() > 0;
    }).toList();
    if (matching.isEmpty) return null;

    int rankFor(File f) {
      final ext = p.extension(f.path).toLowerCase().replaceFirst('.', '');
      final idx = _romIndexExtPriority.indexOf(ext);
      return idx >= 0 ? idx : _romIndexExtPriority.length + 1;
    }

    matching.sort((a, b) {
      final cmp = rankFor(a).compareTo(rankFor(b));
      if (cmp != 0) return cmp;
      return a.path.compareTo(b.path);
    });
    return matching.first.path;
  }

  /// Auto-extracts `.zip` ROM archives when the loaded Libretro core does NOT
  /// natively support `.zip` (for example PS1 `.cue` + multi-`.bin`, NDS `.nds`,
  /// DOSBox-SVN/core/X, GBA, SNES, etc.), OR when a DOS/V archive contains a
  /// Japanese TSR driver (`DOSJP.COM`) + game `.EXE` without a launcher `.BAT`.
  ///
  /// For DOS games, NEVER recursively deletes `zip_cache/<hash>` once extracted
  /// and does NOT invalidate cache when file sizes change (preserving in-place
  /// DOS game saves and config changes). Missing entries are repaired non-destructively.
  String prepareRomPathForCore(GameEntry game, String coreValidExtensions) {
    final romPath = game.romPath;
    if (romPath.isEmpty || !romPath.toLowerCase().endsWith('.zip')) {
      return romPath;
    }
    final exts = coreValidExtensions
        .toLowerCase()
        .split('|')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet();
    final zipFile = File(romPath);
    if (!zipFile.existsSync()) return romPath;

    final isDosGame = game.consoleId == 'dos';
    final cacheDir = Directory(p.join(appDataDir!.path, 'zip_cache', game.romHash));
    final cacheRoot = p.normalize(cacheDir.absolute.path);
    final manifestFile = File(p.join(cacheRoot, '.he_zip_manifest.json'));

    Archive? preDecodedArchive;
    if (exts.isEmpty || exts.contains('zip')) {
      if (!isDosGame) return romPath;
      // Fast-path: if an extracted DOS/V cache already exists with HE_BOOT.BAT, reuse it
      // without re-reading the entire .zip into memory.
      if (!(cacheDir.existsSync() && manifestFile.existsSync())) {
        try {
          final decoded = ZipDecoder().decodeBytes(zipFile.readAsBytesSync());
          if (!_zipNeedsDosVAutoBoot(decoded)) {
            return romPath;
          }
          preDecodedArchive = decoded;
        } catch (_) {
          return romPath;
        }
      }
    }

    try {
      String? pickBoot(List<File> files) {
        if (isDosGame) {
          return resolveDosExtractedBootPath(files, exts, gameTitleHint: game.title);
        }
        return _pickPreferredExtractedRom(files, exts);
      }

      // Check existing cache completeness against manifest
      if (cacheDir.existsSync() && manifestFile.existsSync()) {
        try {
          final manifest = jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
          final entries = (manifest['files'] as List?)?.whereType<Map>() ?? const [];
          if (entries.isNotEmpty) {
            var complete = true;
            final cachedFiles = <File>[];
            for (final item in entries) {
              final rel = item['rel']?.toString() ?? '';
              final expectedSize = (item['size'] as int?) ?? -1;
              final safeRel = sanitizeZipRelativePath(rel);
              if (safeRel == null) {
                complete = false;
                break;
              }
              final f = File(p.normalize(p.joinAll([cacheRoot, ...p.posix.split(safeRel)])));
              final sizeMismatch = !isDosGame && expectedSize >= 0 && f.lengthSync() != expectedSize;
              if (!p.isWithin(cacheRoot, f.path) || !f.existsSync() || sizeMismatch) {
                complete = false;
                break;
              }
              cachedFiles.add(f);
            }
            if (complete) {
              final preferred = pickBoot(cachedFiles);
              if (preferred != null) return preferred;
            }
          }
        } catch (_) {}
      }

      // Non-DOS games: cleanly re-extract ALL safe entries if cache is incomplete.
      // DOS games: NEVER wipe cacheDir recursively so in-place game saves (.SAV/.DAT/.CFG)
      // survive; only restore missing archive files non-destructively.
      if (!isDosGame && cacheDir.existsSync()) {
        try {
          cacheDir.deleteSync(recursive: true);
        } catch (_) {}
      }

      final archive = preDecodedArchive ?? ZipDecoder().decodeBytes(zipFile.readAsBytesSync());
      final extractedFiles = <File>[];
      final manifestEntries = <Map<String, dynamic>>[];

      cacheDir.createSync(recursive: true);
      for (final entry in archive.files) {
        if (!entry.isFile) continue;
        final safeRel = sanitizeZipRelativePath(entry.name);
        if (safeRel == null) continue;
        final outFile = File(p.normalize(p.joinAll([cacheRoot, ...p.posix.split(safeRel)])));
        if (!p.isWithin(cacheRoot, outFile.path)) continue;
        outFile.parent.createSync(recursive: true);
        final data = entry.content as List<int>;
        if (!isDosGame || !outFile.existsSync()) {
          outFile.writeAsBytesSync(data, flush: true);
        }
        extractedFiles.add(outFile);
        manifestEntries.add({'rel': safeRel, 'size': data.length});
      }

      if (manifestEntries.isNotEmpty) {
        manifestFile.writeAsStringSync(
          jsonEncode({'files': manifestEntries}),
          flush: true,
        );
      }

      final preferred = pickBoot(extractedFiles);
      if (preferred != null) return preferred;
    } catch (_) {
      // Fall back to original zip path if extraction fails
    }
    return romPath;
  }

  /// Deletes a single local save slot file + thumbnail and removes it from saveSlots.
  /// Leaves Google Drive cloud backups untouched unless deleted separately on Drive.
  Future<bool> deleteSaveSlot(SaveSlotRecord record) async {
    final localFile = File(record.localPath);
    if (await localFile.exists()) {
      try {
        await localFile.delete();
      } catch (_) {}
    }
    final thumbFile = File('${record.localPath}.png');
    if (await thumbFile.exists()) {
      try {
        await thumbFile.delete();
      } catch (_) {}
    }
    saveSlots.removeWhere(
      (s) => s.gameHash == record.gameHash && s.slotIndex == record.slotIndex,
    );
    await _saveMetadata();
    notifyListeners();
    return true;
  }

  /// Computes a fast, low-memory SHA-256 hash even for multi-GB PS2/Wii/PSP ISOs
  /// (safe on 4GB RAM devices like Realme C71).
  Future<String> _computeFileHashLowMem(File file) async {
    final len = await file.length();
    if (len <= 32 * 1024 * 1024) {
      final digest = await sha256.bind(file.openRead()).first;
      return digest.toString().substring(0, 16);
    }
    // For huge disc images (>32MB), hash first 4MB + last 4MB + exact file size for instant speed
    final raf = await file.open();
    try {
      final head = await raf.read(4 * 1024 * 1024);
      await raf.setPosition(len - 4 * 1024 * 1024);
      final tail = await raf.read(4 * 1024 * 1024);
      final sizeBytes = utf8.encode('$len');
      final digest = sha256.convert([...head, ...tail, ...sizeBytes]);
      return digest.toString().substring(0, 16);
    } finally {
      await raf.close();
    }
  }

  Future<GameEntry> importRomFile(
    File sourceFile, {
    String? forcedConsoleId,
    String? customTitle,
    bool copyToRomsDir = true,
  }) async {
    final ext = p.extension(sourceFile.path);
    final detected = forcedConsoleId ??
        ConsoleCatalog.detectByExtension(ext, filePath: sourceFile.path)?.id ??
        'gba';

    File targetFile = sourceFile;
    if (copyToRomsDir) {
      final resolved = await resolveWritableRomsDir(subFolder: detected);
      final destFile = File(p.join(resolved.dir.path, p.basename(sourceFile.path)));
      if (sourceFile.path != destFile.path) {
        await sourceFile.copy(destFile.path);
      }
      targetFile = destFile;
    }

    final hash = await _computeFileHashLowMem(targetFile);
    final title = (customTitle != null && customTitle.trim().isNotEmpty)
        ? customTitle.trim()
        : p.basenameWithoutExtension(targetFile.path);

    final existingIdx = games.indexWhere((g) => g.romHash == hash && g.consoleId == detected);
    if (existingIdx >= 0) {
      games[existingIdx].romPath = targetFile.path;
      if (customTitle != null && customTitle.trim().isNotEmpty) {
        games[existingIdx].title = customTitle.trim();
      }
      await _saveMetadata();
      notifyListeners();
      return games[existingIdx];
    }

    final entry = GameEntry(
      id: '${detected}_$hash',
      title: title,
      consoleId: detected,
      romPath: targetFile.path,
      romHash: hash,
    );
    games.insert(0, entry);
    await _saveMetadata();
    notifyListeners();
    return entry;
  }

  /// Resolves a verified writable ROM directory (optionally with [subFolder]),
  /// performing a real write probe so Android Scoped Storage or read-only Windows
  /// custom paths automatically fall back to [defaultRomsDir].
  Future<({Directory dir, bool usedFallback})> resolveWritableRomsDir({
    String? subFolder,
  }) async {
    final primary = subFolder == null || subFolder.isEmpty
        ? romsDir
        : Directory(p.join(romsDir.path, subFolder));
    if (await FreeGameDownloadService.isDirectoryWritable(primary)) {
      return (dir: primary, usedFallback: false);
    }
    final fallback = subFolder == null || subFolder.isEmpty
        ? defaultRomsDir
        : Directory(p.join(defaultRomsDir.path, subFolder));
    await fallback.create(recursive: true);
    return (dir: fallback, usedFallback: primary.path != fallback.path);
  }

  /// Downloads and installs a verified free copyright-free game directly into a
  /// verified writable ROM folder (auto-falling back to `defaultRomsDir` when the
  /// custom ROM folder is blocked by Android Scoped Storage or Windows permissions).
  Future<({bool ok, GameEntry? game, String message})> downloadAndInstallFreeGame(
    FreeGameSpec spec, {
    void Function(double progress, String status)? onProgress,
  }) async {
    final primaryDir = Directory(p.join(romsDir.path, spec.consoleId));
    final fallbackDir = Directory(p.join(defaultRomsDir.path, spec.consoleId));

    final dl = await freeGameService.downloadFreeGame(
      game: spec,
      targetConsoleRomDir: primaryDir,
      fallbackConsoleRomDir: fallbackDir,
      onProgress: onProgress,
    );
    if (!dl.ok || dl.romFile == null) {
      return (ok: false, game: null, message: dl.message);
    }

    final entry = await importRomFile(
      dl.romFile!,
      forcedConsoleId: spec.consoleId,
      customTitle: spec.title,
      copyToRomsDir: false,
    );
    return (ok: true, game: entry, message: dl.message);
  }

  /// Recursively scans a folder (including ALL subfolders and files).
  /// Dedicated console ROMs are auto-added; `.exe` / `.com` / `.bat` files are strictly
  /// filtered to exclude non-game system/installer/utility files, and surviving candidates
  /// are returned in [pendingExecutables] so only user-confirmed real games are added.
  Future<({
    int added,
    int scannedFiles,
    int skippedNonGames,
    List<PendingExecutableCandidate> pendingExecutables,
    String message,
  })> scanUriForRoms(
    Uri uri, {
    String? forcedConsoleId,
  }) async {
    if (Platform.isAndroid && uri.scheme == 'content') {
      final allExts = forcedConsoleId != null
          ? ConsoleCatalog.byId(forcedConsoleId).extensions
          : ConsoleCatalog.all.expand((c) => c.extensions).toSet().toList();
      final safDest = Directory(p.join(defaultRomsDir.path, 'scanned'));
      await safDest.create(recursive: true);
      final items = await pcTranslationService.scanAndroidSafTree(
        treeUri: uri.toString(),
        extensions: allExts,
        destDir: safDest.path,
      );
      var added = 0;
      var skippedNonGames = 0;
      final pending = <PendingExecutableCandidate>[];
      for (final item in items) {
        final localPath = item['localPath'] ?? '';
        final relPath = item['relativePath'] ?? localPath;
        if (localPath.isEmpty) continue;
        final ext = p.extension(localPath).toLowerCase().replaceFirst('.', '');
        if (ConsoleCatalog.uncertainExecutableExts.contains(ext)) {
          final candidateConsole = ConsoleCatalog.detectConfirmableExecutableConsole(ext, relPath);
          if (candidateConsole == null) {
            skippedNonGames++;
          } else {
            final f = File(localPath);
            pending.add(
              PendingExecutableCandidate(
                file: f,
                consoleId: forcedConsoleId ?? candidateConsole,
                relativePath: relPath,
                sizeBytes: f.existsSync() ? f.lengthSync() : 0,
              ),
            );
          }
          continue;
        }
        final match = forcedConsoleId != null
            ? ConsoleCatalog.byId(forcedConsoleId)
            : ConsoleCatalog.detectByExtension(
                ext,
                filePath: relPath,
                allowUncertainExecutables: false,
              );
        if (match != null && match.extensions.contains(ext)) {
          await importRomFile(
            File(localPath),
            forcedConsoleId: match.id,
            copyToRomsDir: false,
          );
          added++;
        }
      }
      final extra = pending.isNotEmpty
          ? '；另有 ${pending.length} 個 .exe/.com/.bat 候選檔待您確認是否為遊戲'
          : '';
      return (
        added: added,
        scannedFiles: items.length,
        skippedNonGames: skippedNonGames,
        pendingExecutables: pending,
        message: '已深度掃描全部子資料夾，自動加入 $added 款遊戲$extra',
      );
    }

    final path = uri.scheme == 'file' ? uri.toFilePath() : uri.path;
    final res = await scanDirectoryDetailed(Directory(path), forcedConsoleId: forcedConsoleId);
    return res;
  }

  Future<({
    int added,
    int scannedFiles,
    int skippedNonGames,
    List<PendingExecutableCandidate> pendingExecutables,
    String message,
  })> scanDirectoryDetailed(
    Directory dir, {
    String? forcedConsoleId,
  }) async {
    if (!await dir.exists()) {
      return (
        added: 0,
        scannedFiles: 0,
        skippedNonGames: 0,
        pendingExecutables: const <PendingExecutableCandidate>[],
        message: '找不到指定資料夾：${dir.path}',
      );
    }
    var added = 0;
    var scannedFiles = 0;
    var skippedNonGames = 0;
    final pending = <PendingExecutableCandidate>[];
    final queue = <Directory>[dir];

    while (queue.isNotEmpty) {
      final current = queue.removeLast();
      List<FileSystemEntity> entries;
      try {
        entries = await current.list(followLinks: false).toList();
      } catch (_) {
        continue; // Skip unreadable system folders without stopping the full scan
      }
      for (final entity in entries) {
        if (entity is Directory) {
          queue.add(entity);
        } else if (entity is File) {
          scannedFiles++;
          final ext = p.extension(entity.path).toLowerCase().replaceFirst('.', '');
          if (ConsoleCatalog.uncertainExecutableExts.contains(ext)) {
            final rel = p.relative(entity.path, from: dir.path).replaceAll('\\', '/');
            final candidateConsole =
                ConsoleCatalog.detectConfirmableExecutableConsole(ext, rel);
            if (candidateConsole == null) {
              skippedNonGames++;
            } else {
              var size = 0;
              try {
                size = await entity.length();
              } catch (_) {}
              pending.add(
                PendingExecutableCandidate(
                  file: entity,
                  consoleId: forcedConsoleId ?? candidateConsole,
                  relativePath: rel,
                  sizeBytes: size,
                ),
              );
            }
            continue;
          }
          final match = forcedConsoleId != null
              ? ConsoleCatalog.byId(forcedConsoleId)
              : ConsoleCatalog.detectByExtension(
                  ext,
                  filePath: entity.path,
                  allowUncertainExecutables: false,
                );
          if (match != null && match.extensions.contains(ext)) {
            await importRomFile(
              entity,
              forcedConsoleId: match.id,
              copyToRomsDir: false,
            );
            added++;
          }
        }
      }
    }
    pending.sort((a, b) => a.relativePath.compareTo(b.relativePath));
    final parts = <String>['已掃描 $scannedFiles 個檔案，自動加入 $added 款遊戲'];
    if (skippedNonGames > 0) parts.add('已自動排除 $skippedNonGames 個非遊戲執行檔');
    if (pending.isNotEmpty) {
      parts.add('${pending.length} 個 .exe/.com/.bat 待確認後才會加入');
    }
    return (
      added: added,
      scannedFiles: scannedFiles,
      skippedNonGames: skippedNonGames,
      pendingExecutables: pending,
      message: parts.join(' · '),
    );
  }

  /// Imports only the `.exe` / `.com` / `.bat` candidates that the user explicitly confirmed as games.
  Future<int> importConfirmedExecutables(List<PendingExecutableCandidate> confirmed) async {
    var count = 0;
    for (final item in confirmed) {
      if (!await item.file.exists()) continue;
      await importRomFile(
        item.file,
        forcedConsoleId: item.consoleId,
        copyToRomsDir: false,
      );
      count++;
    }
    return count;
  }

  Future<int> scanDirectoryForRoms(Directory dir, {String? forcedConsoleId}) async {
    final res = await scanDirectoryDetailed(dir, forcedConsoleId: forcedConsoleId);
    return res.added;
  }

  Future<void> toggleFavorite(GameEntry game) async {
    game.isFavorite = !game.isFavorite;
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> renameGame(GameEntry game, String newTitle) async {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty) return;
    game.title = trimmed;
    for (final s in saveSlots.where((x) => x.gameHash == game.romHash)) {
      s.gameTitle = trimmed;
    }
    await _saveMetadata();
    notifyListeners();
  }

  /// Renames the actual game ROM file on disk (preserving its file extension by default),
  /// updates [game.romPath], and optionally syncs [game.title] while keeping [game.romHash],
  /// local/cloud saves, core selection, and cover thumbnail intact.
  Future<({bool ok, String message})> renameGameFile(
    GameEntry game,
    String newFileNameRaw, {
    bool preserveExtension = true,
    bool alsoSyncTitle = true,
  }) async {
    if (game.isBuiltInDemo) {
      return (ok: false, message: '內建測試畫面沒有實體 ROM 檔案可改名');
    }
    final oldFile = File(game.romPath);
    if (!await oldFile.exists()) {
      return (ok: false, message: '找不到本機 ROM 檔案：${game.romPath}');
    }
    final trimmed = newFileNameRaw.trim();
    if (trimmed.isEmpty) {
      return (ok: false, message: '新檔案名稱不可為空白');
    }
    if (trimmed.contains('/') ||
        trimmed.contains('\\') ||
        RegExp(r'[<>:"|?*\x00-\x1F]').hasMatch(trimmed)) {
      return (ok: false, message: '檔案名稱不可包含 / \\ : * ? " < > | 等無效字元');
    }

    final oldExt = p.extension(oldFile.path);
    var targetBaseName = trimmed;
    if (preserveExtension && oldExt.isNotEmpty) {
      if (!targetBaseName.toLowerCase().endsWith(oldExt.toLowerCase())) {
        targetBaseName = '$targetBaseName$oldExt';
      }
    }

    final targetPath = p.join(oldFile.parent.path, targetBaseName);
    if (targetPath == oldFile.path) {
      return (ok: true, message: '檔案名稱未變更：$targetBaseName');
    }
    if (await File(targetPath).exists() &&
        targetPath.toLowerCase() != oldFile.path.toLowerCase()) {
      return (ok: false, message: '相同資料夾內已存在「$targetBaseName」，請換一個檔名');
    }

    try {
      await oldFile.rename(targetPath);
    } catch (e) {
      // Fallback for cross-volume or case-only renames on case-insensitive filesystems
      try {
        final tmpPath = '${oldFile.path}.he_rename_tmp';
        await oldFile.rename(tmpPath);
        await File(tmpPath).rename(targetPath);
      } catch (e2) {
        return (ok: false, message: '修改遊戲檔案名稱失敗：$e2');
      }
    }

    game.romPath = targetPath;
    if (alsoSyncTitle) {
      final newTitle = p.basenameWithoutExtension(targetBaseName).trim();
      if (newTitle.isNotEmpty) {
        game.title = newTitle;
        for (final s in saveSlots.where((x) => x.gameHash == game.romHash)) {
          s.gameTitle = newTitle;
        }
      }
    }
    await _saveMetadata();
    notifyListeners();
    return (ok: true, message: '已修改遊戲檔案名稱為：$targetBaseName');
  }

  Future<void> deleteGame(
    GameEntry game, {
    bool deleteRomFile = false,
    bool deleteLocalSaves = false,
  }) async {
    if (deleteRomFile && !game.isBuiltInDemo) {
      final f = File(game.romPath);
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    if (deleteLocalSaves) {
      final gameSaveDir = Directory(p.join(savesDir.path, game.consoleId, game.romHash));
      if (await gameSaveDir.exists()) {
        try {
          await gameSaveDir.delete(recursive: true);
        } catch (_) {}
      }
      saveSlots.removeWhere((s) => s.gameHash == game.romHash);
    }
    games.removeWhere((g) => g.id == game.id);
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> removeGame(GameEntry game) => deleteGame(game, deleteRomFile: false);

  /// One-tap removes ALL games from the library (both Android & Windows 11).
  /// Optionally deletes physical ROM files and/or local save files.
  Future<({int removedGames, int deletedRomFiles, int deletedSaves})> removeAllGames({
    bool deleteRomFiles = false,
    bool deleteLocalSaves = false,
  }) async {
    final snapshot = List<GameEntry>.from(games);
    var deletedRoms = 0;
    var deletedSaves = 0;
    for (final g in snapshot) {
      if (deleteRomFiles && !g.isBuiltInDemo) {
        final f = File(g.romPath);
        if (await f.exists()) {
          try {
            await f.delete();
            deletedRoms++;
          } catch (_) {}
        }
      }
      if (deleteLocalSaves) {
        final gameSaveDir = Directory(p.join(savesDir.path, g.consoleId, g.romHash));
        if (await gameSaveDir.exists()) {
          try {
            await gameSaveDir.delete(recursive: true);
            deletedSaves++;
          } catch (_) {}
        }
      }
    }
    if (deleteLocalSaves) {
      saveSlots.clear();
    }
    final removedCount = games.length;
    games.clear();
    await _saveMetadata();
    notifyListeners();
    return (
      removedGames: removedCount,
      deletedRomFiles: deletedRoms,
      deletedSaves: deletedSaves,
    );
  }

  Future<void> attachIpsPatch(GameEntry game, File ipsFile) async {
    final dest = File(p.join(romsDir.path, game.consoleId, p.basename(ipsFile.path)));
    await dest.parent.create(recursive: true);
    if (ipsFile.path != dest.path) {
      await ipsFile.copy(dest.path);
    }
    game.ipsPatchPath = dest.path;
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> importCoreFileForId(String coreId, File coreFile) async {
    final dest = File(p.join(coresDir.path, p.basename(coreFile.path)));
    await dest.parent.create(recursive: true);
    if (coreFile.path != dest.path) {
      await coreFile.copy(dest.path);
    }
    installedCoresById[coreId] = dest.path;
    disabledBundledCoreIds.remove(coreId);
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> importCoreFile(String consoleId, File coreFile) =>
      importCoreFileForId(ConsoleCatalog.byId(consoleId).defaultCore.id, coreFile);

  Future<CoreDownloadResult> downloadOfficialCoreSpec(
    CoreSpec core, {
    void Function(double progress, String status)? onProgress,
  }) async {
    final res = await coreDownloadService.downloadOfficialCoreSpec(
      core: core,
      coresDir: coresDir,
      onProgress: onProgress,
    );
    if (res.ok && res.extractedCoreFile != null) {
      installedCoresById[core.id] = res.extractedCoreFile!.path;
      disabledBundledCoreIds.remove(core.id);
      await _saveMetadata();
      if (res.requiresApkInstall && Platform.isAndroid) {
        final opened = await pcTranslationService.installDownloadedApk(
          res.extractedCoreFile!,
          expectedPackage: core.androidPackageName,
        );
        await refreshInstalledPcRuntimes();
        notifyListeners();
        return CoreDownloadResult(
          ok: true,
          extractedCoreFile: res.extractedCoreFile,
          requiresApkInstall: true,
          message: opened
              ? '已下載「${core.displayName}」並開啟系統安裝程式；完成安裝後請按右上角重新整理即可就緒。'
              : '已下載「${core.displayName}」，請點「安裝核心 APK」或開啟系統權限以完成安裝。',
        );
      }
      notifyListeners();
    }
    return res;
  }

  Future<CoreDownloadResult> downloadOfficialCore(
    ConsoleSystem sys, {
    void Function(double progress, String status)? onProgress,
  }) =>
      downloadOfficialCoreSpec(sys.defaultCore, onProgress: onProgress);

  Future<void> removeCoreById(String coreId) async {
    final existingPath = installedCoresById.remove(coreId);
    if (existingPath != null) {
      final f = File(existingPath);
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    if (bundledCoresById.containsKey(coreId)) {
      disabledBundledCoreIds.add(coreId);
    }
    await _saveMetadata();
    notifyListeners();
  }

  /// One-tap removes ALL downloaded/imported compliant cores on Android & Windows 11.
  /// When [alsoDisableBundled] is true, also unloads APK-bundled Android cores (restorable anytime).
  Future<({int removedDownloaded, int disabledBundled, String message})> removeAllCompliantCores({
    bool alsoDisableBundled = true,
  }) async {
    var removedCount = 0;
    for (final path in installedCoresById.values.toList()) {
      final f = File(path);
      if (await f.exists()) {
        try {
          await f.delete();
          removedCount++;
        } catch (_) {}
      }
    }
    installedCoresById.clear();

    // Also sweep any leftover core files inside coresDir
    if (await coresDir.exists()) {
      try {
        await for (final entity in coresDir.list(followLinks: false)) {
          try {
            await entity.delete(recursive: true);
            removedCount++;
          } catch (_) {}
        }
      } catch (_) {}
    }

    var disabledCount = 0;
    if (alsoDisableBundled && bundledCoresById.isNotEmpty) {
      for (final id in bundledCoresById.keys) {
        if (disabledBundledCoreIds.add(id)) {
          disabledCount++;
        }
      }
    }

    await _saveMetadata();
    notifyListeners();
    final msg = disabledCount > 0
        ? '已一鍵移除全部合規核心（刪除 $removedCount 個已下載檔、停用 $disabledCount 個 APK 內建核心）'
        : '已一鍵移除全部已下載合規核心（共清除 $removedCount 個檔案）';
    return (
      removedDownloaded: removedCount,
      disabledBundled: disabledCount,
      message: msg,
    );
  }

  Future<void> restoreBundledCores() async {
    disabledBundledCoreIds.clear();
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> importBiosFile(File biosFile) async {
    final dest = File(p.join(biosDir.path, p.basename(biosFile.path)));
    await dest.parent.create(recursive: true);
    if (biosFile.path != dest.path) {
      await biosFile.copy(dest.path);
    }
    notifyListeners();
  }

  // --- Global & Per-Game Keyboard / Gamepad Control Profiles (Requirement #4) ---
  ControlMappingProfile resolveControlProfile(String gameHash) {
    final custom = gameControlProfiles[gameHash];
    if (custom != null && custom.useCustomOverride) {
      return custom;
    }
    return globalControlProfile;
  }

  ControlMappingProfile getGameControlProfileOrDefault(String gameHash) {
    return gameControlProfiles[gameHash] ??
        globalControlProfile.copy(useCustomOverride: false);
  }

  Future<void> saveGlobalControlProfile(ControlMappingProfile profile) async {
    globalControlProfile = profile.copy(useCustomOverride: false);
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> saveGameControlProfile(String gameHash, ControlMappingProfile profile) async {
    gameControlProfiles[gameHash] = profile.copy();
    await _saveMetadata();
    notifyListeners();
  }

  // --- Virtual Pad & Macros ---
  VirtualPadConfig getPadConfig(String consoleId) {
    return padConfigs.putIfAbsent(consoleId, () => VirtualPadConfig());
  }

  Future<void> savePadConfig(String consoleId, VirtualPadConfig config) async {
    padConfigs[consoleId] = config;
    await _saveMetadata();
    notifyListeners();
  }

  // --- Cheats ---
  List<CheatEntry> cheatsForGame(String gameHash) =>
      cheats.where((c) => c.gameHash == gameHash).toList();

  Future<void> addCheat(String gameHash, String name, String code) async {
    cheats.add(CheatEntry(
      id: 'cht_${DateTime.now().millisecondsSinceEpoch}',
      gameHash: gameHash,
      name: name,
      code: code,
    ));
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> toggleCheat(CheatEntry cheat) async {
    cheat.enabled = !cheat.enabled;
    await _saveMetadata();
    notifyListeners();
  }

  Future<void> removeCheat(CheatEntry cheat) async {
    cheats.removeWhere((c) => c.id == cheat.id);
    await _saveMetadata();
    notifyListeners();
  }

  // --- Dual-Copy Save Engine (Local + Google Drive) ---
  File getLocalSaveFile(String consoleId, String gameHash, int slotIndex) {
    final fileName = slotIndex == SaveSlotRecord.sramSlot
        ? 'sram.srm'
        : slotIndex == SaveSlotRecord.quickSlot
            ? 'quick.state'
            : 'slot_${slotIndex.toString().padLeft(2, '0')}.state';
    return File(p.join(savesDir.path, consoleId, gameHash, fileName));
  }

  List<SaveSlotRecord> savesForGame(String gameHash) =>
      saveSlots.where((s) => s.gameHash == gameHash).toList()
        ..sort((a, b) => a.slotIndex.compareTo(b.slotIndex));

  /// Writes [bytes] to a temporary file next to [target] and atomically replaces [target]
  /// so a crash or power loss mid-write never corrupts an existing save file.
  static Future<void> writeBytesAtomically(File target, List<int> bytes) async {
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp.${DateTime.now().microsecondsSinceEpoch}');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await AtomicFile.replace(tmp, target);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<SaveSlotRecord> saveDualCopy({
    required GameEntry game,
    required int slotIndex,
    required Uint8List stateBytes,
    Uint8List? thumbnailPng,
    bool syncToCloud = true,
  }) async {
    final localFile = getLocalSaveFile(game.consoleId, game.romHash, slotIndex);
    await writeBytesAtomically(localFile, stateBytes);

    String? thumbPath;
    if (thumbnailPng != null && thumbnailPng.isNotEmpty) {
      final thumbFile = File('${localFile.path}.png');
      await writeBytesAtomically(thumbFile, thumbnailPng);
      thumbPath = thumbFile.path;
    }

    final hash = sha256.convert(stateBytes).toString();
    final now = DateTime.now();

    final idx = saveSlots.indexWhere(
      (s) => s.gameHash == game.romHash && s.slotIndex == slotIndex,
    );
    late SaveSlotRecord record;
    if (idx >= 0) {
      record = saveSlots[idx]
        ..gameTitle = game.title
        ..localUpdatedAt = now
        ..localSha256 = hash
        ..thumbnailPath = thumbPath ?? saveSlots[idx].thumbnailPath
        ..syncStatus = SyncStatus.localOnly;
    } else {
      record = SaveSlotRecord(
        gameHash: game.romHash,
        consoleId: game.consoleId,
        gameTitle: game.title,
        slotIndex: slotIndex,
        localPath: localFile.path,
        localUpdatedAt: now,
        localSha256: hash,
        thumbnailPath: thumbPath,
        syncStatus: SyncStatus.localOnly,
      );
      saveSlots.add(record);
    }

    await _saveMetadata();
    notifyListeners();

    if (syncToCloud && settings.cloudSyncFolderPath.trim().isNotEmpty) {
      await mirrorRecordToSyncFolder(record);
    }

    if (syncToCloud && settings.autoSyncDrive && driveService.isSignedIn) {
      await uploadRecordToDrive(record);
    }
    return record;
  }

  /// Zero-OAuth Method 2: Automatically mirror a second copy of a save file to a
  /// user-selected cloud-synced folder (e.g. Windows Google Drive `G:\我的雲端硬碟\...`
  /// or Android FolderSync / DriveSync folder).
  Future<bool> mirrorRecordToSyncFolder(SaveSlotRecord record) async {
    final rootPath = settings.cloudSyncFolderPath.trim();
    if (rootPath.isEmpty) return false;
    final src = File(record.localPath);
    if (!await src.exists()) return false;

    try {
      final dest = File(
        p.join(rootPath, record.consoleId, record.gameHash, record.slotFileName),
      );
      await dest.parent.create(recursive: true);
      await src.copy(dest.path);

      final thumbSrc = File('${record.localPath}.png');
      if (await thumbSrc.exists()) {
        await thumbSrc.copy('${dest.path}.png');
      }

      if (record.syncStatus == SyncStatus.localOnly) {
        record.syncStatus = SyncStatus.synced;
      }
      lastSyncBanner = '已雙份備份 ${record.gameTitle} (${record.slotFileName}) 至同步資料夾';
      await _saveMetadata();
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Two-way mirror between local `savesDir` and `settings.cloudSyncFolderPath`.
  Future<({int copied, String message})> syncAllWithMirrorFolder() async {
    final rootPath = settings.cloudSyncFolderPath.trim();
    if (rootPath.isEmpty) {
      return (copied: 0, message: '尚未設定同步資料夾。');
    }
    final mirrorDir = Directory(rootPath);
    if (!await mirrorDir.exists()) {
      try {
        await mirrorDir.create(recursive: true);
      } catch (e) {
        return (copied: 0, message: '無法存取同步資料夾：$e');
      }
    }

    var copied = 0;

    // 1. Push local saves to mirror folder if missing or newer
    for (final rec in List<SaveSlotRecord>.from(saveSlots)) {
      final localFile = File(rec.localPath);
      if (!await localFile.exists()) continue;
      final remoteFile = File(
        p.join(rootPath, rec.consoleId, rec.gameHash, rec.slotFileName),
      );
      var shouldPush = !await remoteFile.exists();
      if (!shouldPush) {
        final localMod = await localFile.lastModified();
        final remoteMod = await remoteFile.lastModified();
        shouldPush = localMod.isAfter(remoteMod);
      }
      if (shouldPush) {
        if (await mirrorRecordToSyncFolder(rec)) copied++;
      } else if (rec.syncStatus == SyncStatus.localOnly) {
        rec.syncStatus = SyncStatus.synced;
      }
    }

    // 2. Pull newer or missing saves from mirror folder into local savesDir
    await for (final entity in mirrorDir.list(recursive: true)) {
      if (entity is! File) continue;
      final rel = p.relative(entity.path, from: rootPath);
      final parts = p.split(rel);
      if (parts.length != 3) continue;
      final consoleId = parts[0];
      final gameHash = parts[1];
      final fileName = parts[2];
      final slotIndex = _slotIndexFromFileName(fileName);
      if (slotIndex == null) continue;

      final localFile = getLocalSaveFile(consoleId, gameHash, slotIndex);
      var shouldPull = !await localFile.exists();
      if (!shouldPull) {
        final localMod = await localFile.lastModified();
        final remoteMod = await entity.lastModified();
        shouldPull = remoteMod.isAfter(localMod);
      }
      if (shouldPull) {
        await localFile.parent.create(recursive: true);
        await entity.copy(localFile.path);
        final bytes = await localFile.readAsBytes();
        final hash = sha256.convert(bytes).toString();
        final existingIdx = saveSlots.indexWhere(
          (s) => s.gameHash == gameHash && s.slotIndex == slotIndex,
        );
        if (existingIdx >= 0) {
          saveSlots[existingIdx]
            ..localUpdatedAt = await localFile.lastModified()
            ..localSha256 = hash
            ..syncStatus = SyncStatus.synced;
        } else {
          final matchedGame = games.where((g) => g.romHash == gameHash).firstOrNull;
          saveSlots.add(
            SaveSlotRecord(
              gameHash: gameHash,
              consoleId: consoleId,
              gameTitle: matchedGame?.title ?? '$consoleId ($gameHash)',
              slotIndex: slotIndex,
              localPath: localFile.path,
              localUpdatedAt: await localFile.lastModified(),
              localSha256: hash,
              syncStatus: SyncStatus.synced,
            ),
          );
        }
        copied++;
      }
    }

    lastSyncBanner = '同步資料夾雙向備份完成（已更新 $copied 筆存檔）';
    await _saveMetadata();
    notifyListeners();
    return (copied: copied, message: lastSyncBanner!);
  }

  static int? _slotIndexFromFileName(String fileName) {
    if (fileName == 'sram.srm') return SaveSlotRecord.sramSlot;
    if (fileName == 'quick.state') return SaveSlotRecord.quickSlot;
    final match = RegExp(r'^slot_(\d+)\.state$').firstMatch(fileName);
    if (match != null) return int.tryParse(match.group(1)!);
    return null;
  }

  /// Zero-OAuth Method 1 (Export): Packs all local saves + metadata into a portable ZIP.
  /// Users can save it directly into Android/Windows Google Drive via the system file picker
  /// with ZERO Google Cloud OAuth setup.
  Future<Uint8List> exportAllSavesToZipBytes() async {
    final archive = Archive();
    if (await savesDir.exists()) {
      await for (final entity in savesDir.list(recursive: true)) {
        if (entity is! File) continue;
        final rel = p.relative(entity.path, from: savesDir.path);
        final posixRel = p.posix.joinAll(p.split(rel));
        final bytes = await entity.readAsBytes();
        archive.addFile(ArchiveFile(posixRel, bytes.length, bytes));
      }
    }

    final metaList = saveSlots.map((s) {
      final map = s.toJson();
      map['relativePath'] = p.posix.join(s.consoleId, s.gameHash, s.slotFileName);
      return map;
    }).toList();
    final metaBytes = utf8.encode(jsonEncode({'version': 1, 'slots': metaList}));
    archive.addFile(ArchiveFile('saves_meta.json', metaBytes.length, metaBytes));

    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  /// Validates and normalizes a ZIP entry path against ZIP-slip on both POSIX and Windows
  /// (converts `\` to `/`, rejects drive letters like `C:`, UNC paths, absolute paths, and `..`).
  /// Returns `null` when the entry is unsafe.
  static String? sanitizeZipRelativePath(String rawName) {
    if (rawName.isEmpty || rawName.contains('\x00')) return null;
    final slashified = rawName.replaceAll('\\', '/').trim();
    if (slashified.isEmpty || slashified.startsWith('/')) return null;
    if (RegExp(r'^[A-Za-z]:').hasMatch(slashified)) return null;
    final rawParts = slashified.split('/');
    for (final seg in rawParts) {
      if (seg == '..' || seg.contains(':')) return null;
    }
    final normalized = p.posix.normalize(slashified);
    if (normalized.isEmpty ||
        normalized == '.' ||
        normalized == '..' ||
        normalized.startsWith('/') ||
        normalized.startsWith('../')) {
      return null;
    }
    return normalized;
  }

  /// Zero-OAuth Method 1 (Import / Restore): Restores saves from a previously exported ZIP.
  Future<({int importedFiles, String message})> importSavesFromZipFile(File zipFile) async {
    try {
      final bytes = await zipFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);
      await savesDir.create(recursive: true);
      final savesRoot = p.normalize(savesDir.absolute.path);

      var importedFiles = 0;
      List<dynamic>? metaSlots;

      for (final item in archive) {
        if (!item.isFile) continue;
        final normalized = sanitizeZipRelativePath(item.name);
        if (normalized == null) continue;

        final content = item.content as List<int>;
        if (normalized == 'saves_meta.json') {
          try {
            final parsed = jsonDecode(utf8.decode(content));
            if (parsed is Map && parsed['slots'] is List) {
              metaSlots = parsed['slots'] as List<dynamic>;
            }
          } catch (_) {}
          continue;
        }

        final parts = p.posix.split(normalized);
        final outFile = File(p.normalize(p.joinAll([savesRoot, ...parts])));
        if (!p.isWithin(savesRoot, outFile.path)) continue;
        await writeBytesAtomically(outFile, content);
        importedFiles++;
      }

      if (metaSlots != null) {
        for (final raw in metaSlots) {
          if (raw is! Map) continue;
          try {
            final rec = SaveSlotRecord.fromJson(Map<String, dynamic>.from(raw));
            final targetFile = getLocalSaveFile(rec.consoleId, rec.gameHash, rec.slotIndex);
            if (!await targetFile.exists()) continue;
            final fileBytes = await targetFile.readAsBytes();
            final hash = sha256.convert(fileBytes).toString();
            final thumbFile = File('${targetFile.path}.png');
            final existingIdx = saveSlots.indexWhere(
              (s) => s.gameHash == rec.gameHash && s.slotIndex == rec.slotIndex,
            );
            final rebuilt = SaveSlotRecord(
              gameHash: rec.gameHash,
              consoleId: rec.consoleId,
              gameTitle: rec.gameTitle,
              slotIndex: rec.slotIndex,
              localPath: targetFile.path,
              localUpdatedAt: rec.localUpdatedAt,
              localSha256: hash,
              thumbnailPath: await thumbFile.exists() ? thumbFile.path : null,
              syncStatus: SyncStatus.synced,
            );
            if (existingIdx >= 0) {
              saveSlots[existingIdx] = rebuilt;
            } else {
              saveSlots.add(rebuilt);
            }
          } catch (_) {}
        }
      }

      // Also auto-register any save files extracted without metadata
      await for (final entity in savesDir.list(recursive: true)) {
        if (entity is! File) continue;
        final rel = p.relative(entity.path, from: savesDir.path);
        final parts = p.split(rel);
        if (parts.length != 3) continue;
        final slotIndex = _slotIndexFromFileName(parts[2]);
        if (slotIndex == null) continue;
        final existsInMeta = saveSlots.any(
          (s) => s.gameHash == parts[1] && s.slotIndex == slotIndex,
        );
        if (!existsInMeta) {
          final fileBytes = await entity.readAsBytes();
          final matchedGame = games.where((g) => g.romHash == parts[1]).firstOrNull;
          saveSlots.add(
            SaveSlotRecord(
              gameHash: parts[1],
              consoleId: parts[0],
              gameTitle: matchedGame?.title ?? '${parts[0]} (${parts[1]})',
              slotIndex: slotIndex,
              localPath: entity.path,
              localUpdatedAt: await entity.lastModified(),
              localSha256: sha256.convert(fileBytes).toString(),
              syncStatus: SyncStatus.synced,
            ),
          );
        }
      }

      lastSyncBanner = '已從備份壓縮檔還原 $importedFiles 個存檔檔案';
      await _saveMetadata();
      notifyListeners();
      return (importedFiles: importedFiles, message: lastSyncBanner!);
    } catch (e) {
      return (importedFiles: 0, message: '還原備份檔失敗：$e');
    }
  }

  Future<bool> uploadRecordToDrive(SaveSlotRecord record) async {
    if (!driveService.isSignedIn) return false;
    final file = File(record.localPath);
    if (!await file.exists()) return false;

    record.syncStatus = SyncStatus.uploading;
    notifyListeners();

    final uploaded = await driveService.uploadSaveFile(
      clientId: settings.oauthClientId,
      clientSecret: settings.oauthClientSecret,
      consoleId: record.consoleId,
      gameHash: record.gameHash,
      fileName: record.slotFileName,
      localFile: file,
      fileSha256: record.localSha256,
    );

    if (uploaded != null) {
      record.cloudFileId = uploaded.fileId;
      record.cloudUpdatedAt = uploaded.modifiedTime;
      record.cloudSha256 = uploaded.sha256 ?? record.localSha256;
      record.syncStatus = SyncStatus.synced;
      lastSyncBanner = '已同步 ${record.gameTitle} (${record.slotFileName}) 至 Google 雲端硬碟';
      await _saveMetadata();
      notifyListeners();
      return true;
    } else {
      record.syncStatus = SyncStatus.localOnly;
      await _saveMetadata();
      notifyListeners();
      return false;
    }
  }

  Future<void> syncAllWithGoogleDrive() async {
    if (!driveService.isSignedIn || isSyncing) return;
    isSyncing = true;
    notifyListeners();

    try {
      for (final record in List<SaveSlotRecord>.from(saveSlots)) {
        final cloudList = await driveService.listGameSaves(
          clientId: settings.oauthClientId,
          clientSecret: settings.oauthClientSecret,
          consoleId: record.consoleId,
          gameHash: record.gameHash,
        );
        final remote = cloudList.where((c) => c.name == record.slotFileName).firstOrNull;
        if (remote == null) {
          await uploadRecordToDrive(record);
        } else if (remote.sha256 != null && remote.sha256 == record.localSha256) {
          record.cloudFileId = remote.fileId;
          record.cloudUpdatedAt = remote.modifiedTime;
          record.cloudSha256 = remote.sha256;
          record.syncStatus = SyncStatus.synced;
        } else if (record.syncStatus == SyncStatus.localOnly) {
          record.cloudFileId = remote.fileId;
          record.cloudUpdatedAt = remote.modifiedTime;
          record.cloudSha256 = remote.sha256;
          record.syncStatus = SyncStatus.conflict;
        }
      }
      lastSyncBanner =
          'Google 雲端硬碟雙向同步完成 (${DateTime.now().hour.toString().padLeft(2, '0')}:${DateTime.now().minute.toString().padLeft(2, '0')})';
      await _saveMetadata();
    } finally {
      isSyncing = false;
      notifyListeners();
    }
  }

  Future<bool> resolveConflictUseCloud(SaveSlotRecord record) async {
    if (record.cloudFileId == null) return false;
    final ok = await driveService.downloadSaveFile(
      clientId: settings.oauthClientId,
      clientSecret: settings.oauthClientSecret,
      cloudFileId: record.cloudFileId!,
      destinationFile: File(record.localPath),
    );
    if (ok) {
      final bytes = await File(record.localPath).readAsBytes();
      record.localSha256 = sha256.convert(bytes).toString();
      record.localUpdatedAt = record.cloudUpdatedAt ?? DateTime.now();
      record.syncStatus = SyncStatus.synced;
      await _saveMetadata();
      notifyListeners();
    }
    return ok;
  }

  Future<bool> resolveConflictKeepLocal(SaveSlotRecord record) =>
      uploadRecordToDrive(record);

  // --- Per-Game Thumbnail Cover Management (Local Image / Network URL / Libretro Thumbnails) ---

  static const Map<String, String> _libretroThumbSystemNames = {
    'nes': 'Nintendo - Nintendo Entertainment System',
    'snes': 'Nintendo - Super Nintendo Entertainment System',
    'gba': 'Nintendo - Game Boy Advance',
    'gb': 'Nintendo - Game Boy',
    'nds': 'Nintendo - Nintendo DS',
    'n64': 'Nintendo - Nintendo 64',
    'ps1': 'Sony - PlayStation',
    'md': 'Sega - Mega Drive - Genesis',
    'sms': 'Sega - Master System - Mark III',
    'saturn': 'Sega - Saturn',
    'pce': 'NEC - PC Engine - TurboGrafx 16',
    'ngp': 'SNK - Neo Geo Pocket Color',
    'wsc': 'Bandai - WonderSwan Color',
    'vb': 'Nintendo - Virtual Boy',
    'atari2600': 'Atari - 2600',
    'arcade': 'FBNeo - Arcade Games',
    'dos': 'DOS',
    'tic80': 'TIC-80',
    'wasm4': 'WASM-4',
    'prboom': 'DOOM',
    '3do': 'The 3DO Company - 3DO',
    'vectrex': 'GCE - Vectrex',
    'pokemin': 'Nintendo - Pokemon Mini',
    'scummvm': 'ScummVM',
    'retro_pc': 'Commodore - Amiga',
    'j2me': 'Mobile - J2ME',
    'pc_win': 'DOS',
    'game2048': '2048',
    'mrboom': 'MrBoom',
    'anarch': 'Wolfenstein 3D',
    'gong': 'Magnavox - Odyssey2',
  };

  Future<({bool ok, String message})> setGameCoverFromLocalFile(
    GameEntry game,
    File imageFile,
  ) async {
    if (!await imageFile.exists()) {
      return (ok: false, message: '找不到選擇的圖片檔案');
    }
    await coversDir.create(recursive: true);
    final ext = p.extension(imageFile.path).toLowerCase();
    final safeExt = (ext == '.png' || ext == '.jpg' || ext == '.jpeg' || ext == '.webp')
        ? ext
        : '.png';
    final dest = File(p.join(coversDir.path, '${game.romHash}$safeExt'));
    await imageFile.copy(dest.path);
    game.coverPath = dest.path;
    game.coverUrl = null;
    await _saveMetadata();
    notifyListeners();
    return (ok: true, message: '已套用本機圖片作為遊戲縮圖');
  }

  Future<({bool ok, String message})> setGameCoverFromUrl(
    GameEntry game,
    String rawUrl,
  ) async {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      return (ok: false, message: '請輸入正確的 http:// 或 https:// 圖片網址');
    }
    try {
      final resp = await http
          .get(uri, headers: {'User-Agent': 'HandheldEmulator/2.2'})
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode == 200 && resp.bodyBytes.isNotEmpty) {
        await coversDir.create(recursive: true);
        final ct = (resp.headers['content-type'] ?? '').toLowerCase();
        final ext = ct.contains('jpeg') || ct.contains('jpg')
            ? '.jpg'
            : ct.contains('webp')
                ? '.webp'
                : '.png';
        final dest = File(p.join(coversDir.path, '${game.romHash}$ext'));
        await dest.writeAsBytes(resp.bodyBytes, flush: true);
        game.coverPath = dest.path;
        game.coverUrl = trimmed;
        await _saveMetadata();
        notifyListeners();
        return (ok: true, message: '已從網路下載並快取遊戲縮圖');
      }
      return (ok: false, message: '網路圖片下載失敗 (HTTP ${resp.statusCode})');
    } catch (e) {
      // Fallback: save URL directly so Flutter Image.network can retry when online
      game.coverUrl = trimmed;
      await _saveMetadata();
      notifyListeners();
      return (ok: true, message: '已儲存網路縮圖網址（連線後自動載入）');
    }
  }

  /// Checks whether the device is connected to Wi-Fi (or Ethernet on Windows).
  Future<bool> isWifiConnected() => pcTranslationService.isWifiOrLanConnected();

  /// Auto-fetches official boxart or gameplay screenshot from Libretro Thumbnails CDN
  /// (`https://thumbnails.libretro.com/`) and caches it locally in `coversDir`.
  Future<({bool ok, String message})> autoFetchGameCoverFromLibretro(
    GameEntry game, {
    String? customQuery,
  }) async {
    final sysFolder = _libretroThumbSystemNames[game.consoleId];
    if (sysFolder == null) {
      return (ok: false, message: '此主機暫無自動封面庫，請改用「網路圖片網址」或「選擇本機圖片」');
    }
    final baseRaw = (customQuery != null && customQuery.trim().isNotEmpty)
        ? customQuery.trim()
        : game.title.trim();
    final romStem = game.romPath.isNotEmpty
        ? p.basenameWithoutExtension(game.romPath).trim()
        : '';

    final rawQueries = <String>{
      baseRaw,
      if (customQuery == null && romStem.isNotEmpty && romStem != baseRaw) romStem,
    };

    final nameCandidates = <String>{};
    for (final q in rawQueries) {
      // Libretro replaces illegal filename characters with '_'
      final exactCleaned = q.replaceAll(RegExp(r'[&*/:`<>?\\|"]'), '_').trim();
      final cleaned = q
          .replaceAll(RegExp(r'\s*\([^)]*\)\s*$'), '')
          .replaceAll(RegExp(r'[&*/:`<>?\\|"]'), '_')
          .trim();
      for (final c in [
        exactCleaned,
        cleaned,
        '$cleaned (USA)',
        '$cleaned (World)',
        '$cleaned (Japan)',
        '$cleaned (Europe)',
        '$cleaned (USA, Europe)',
      ]) {
        if (c.isNotEmpty) nameCandidates.add(c);
      }
    }

    const kinds = ['Named_Boxarts', 'Named_Snaps', 'Named_Titles'];
    final encodedSys = Uri.encodeComponent(sysFolder);

    for (final kind in kinds) {
      for (final candidate in nameCandidates) {
        final encodedName = Uri.encodeComponent('$candidate.png');
        final url = 'https://thumbnails.libretro.com/$encodedSys/$kind/$encodedName';
        try {
          final resp = await http
              .get(Uri.parse(url), headers: {'User-Agent': 'HandheldEmulator/2.3'})
              .timeout(const Duration(seconds: 6));
          if (resp.statusCode == 200 && resp.bodyBytes.length > 512) {
            await coversDir.create(recursive: true);
            final dest = File(p.join(coversDir.path, '${game.romHash}.png'));
            await dest.writeAsBytes(resp.bodyBytes, flush: true);
            game.coverPath = dest.path;
            game.coverUrl = url;
            await _saveMetadata();
            notifyListeners();
            return (ok: true, message: '已自動抓取網路封面縮圖（$candidate）');
          }
        } catch (_) {}
      }
    }
    return (
      ok: false,
      message: '找不到「$baseRaw」的官方封面，請改輸入遊戲英文原名，或改用「圖片網址／選擇本機圖片」',
    );
  }

  /// One-tap batch thumbnail download over Wi-Fi for all games (or a specific console).
  /// Verifies Wi-Fi / LAN connection first unless [ignoreWifiCheck] is true.
  Future<({bool ok, bool wifiBlocked, int downloaded, int skipped, int failed, String message})>
      downloadAllMissingCoversOnWifi({
    bool forceAll = false,
    bool ignoreWifiCheck = false,
    String? consoleId,
    bool Function()? shouldCancel,
    void Function(int done, int total, String currentTitle)? onProgress,
  }) async {
    if (!ignoreWifiCheck) {
      final onWifi = await isWifiConnected();
      if (!onWifi) {
        return (
          ok: false,
          wifiBlocked: true,
          downloaded: 0,
          skipped: 0,
          failed: 0,
          message: '目前未連上 Wi-Fi，已暫停一鍵下載縮圖以節省行動數據。請連上 Wi-Fi 後再試，或點「仍強制下載」。',
        );
      }
    }

    final candidates = games.where((g) {
      if (g.isBuiltInDemo) return false;
      if (consoleId != null && g.consoleId != consoleId) return false;
      return true;
    }).toList();

    if (candidates.isEmpty) {
      return (
        ok: true,
        wifiBlocked: false,
        downloaded: 0,
        skipped: 0,
        failed: 0,
        message: '目前清單中沒有可下載縮圖的遊戲',
      );
    }

    final targets = <GameEntry>[];
    var skipped = 0;
    for (final g in candidates) {
      final hasLocal =
          g.coverPath != null && g.coverPath!.isNotEmpty && File(g.coverPath!).existsSync();
      if (!forceAll && hasLocal) {
        skipped++;
      } else {
        targets.add(g);
      }
    }

    if (targets.isEmpty) {
      return (
        ok: true,
        wifiBlocked: false,
        downloaded: 0,
        skipped: skipped,
        failed: 0,
        message: '全部 $skipped 款遊戲均已有縮圖！（若要重抓可勾選「覆蓋重抓已存在縮圖」）',
      );
    }

    var downloaded = 0;
    var failed = 0;
    var done = 0;
    for (final g in targets) {
      if (shouldCancel?.call() == true) break;
      onProgress?.call(done, targets.length, g.title);
      final res = await autoFetchGameCoverFromLibretro(g);
      if (res.ok) {
        downloaded++;
      } else {
        failed++;
      }
      done++;
      onProgress?.call(done, targets.length, g.title);
    }

    final canceled = shouldCancel?.call() == true;
    final msg = canceled
        ? '已停止下載：已完成 $downloaded 張，略過 $skipped 張，找不到 $failed 張'
        : 'Wi-Fi 一鍵下載縮圖完成：成功 $downloaded 張，略過已有 $skipped 張${failed > 0 ? "，未匹配 $failed 張" : ""}';
    return (
      ok: true,
      wifiBlocked: false,
      downloaded: downloaded,
      skipped: skipped,
      failed: failed,
      message: msg,
    );
  }

  Future<void> clearGameCover(GameEntry game) async {
    final existing = game.coverPath;
    if (existing != null && existing.isNotEmpty) {
      try {
        final f = File(existing);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    game.coverPath = null;
    game.coverUrl = null;
    await _saveMetadata();
    notifyListeners();
  }

  // --- Console Cover Thumbnails (ALL 29 Consoles: Online Download, URL, Local File, Reset) ---
  static const Map<String, String> _consoleAssetNames = {
    'pc_win': 'Microsoft - Xbox',
    'wasm4': 'WASM-4',
    'tic80': 'TIC-80',
    'prboom': 'DOOM',
    'scummvm': 'ScummVM',
    'game2048': '2048',
    'mrboom': 'MrBoom',
    'anarch': 'Wolfenstein 3D',
    'gong': 'Magnavox - Odyssey2',
    'gba': 'Nintendo - Game Boy Advance',
    'gb': 'Nintendo - Game Boy Color',
    'nds': 'Nintendo - Nintendo DS',
    'ngp': 'SNK - Neo Geo Pocket Color',
    'wsc': 'Bandai - WonderSwan Color',
    'vb': 'Nintendo - Virtual Boy',
    'pokemin': 'Nintendo - Pokemon Mini',
    'j2me': 'Mobile - J2ME',
    'nes': 'Nintendo - Nintendo Entertainment System',
    'snes': 'Nintendo - Super Nintendo Entertainment System',
    'n64': 'Nintendo - Nintendo 64',
    'ps1': 'Sony - PlayStation',
    'md': 'Sega - Mega Drive - Genesis',
    'sms': 'Sega - Master System - Mark III',
    'saturn': 'Sega - Saturn',
    'pce': 'NEC - PC Engine - TurboGrafx 16',
    'atari2600': 'Atari - 2600',
    '3do': 'The 3DO Company - 3DO',
    'vectrex': 'GCE - Vectrex',
    'arcade': 'FBNeo - Arcade Games',
    'dos': 'DOS',
    'retro_pc': 'Commodore - Amiga',
  };

  /// Returns the verified official Libretro RetroArch Assets PNG URL for any console.
  static String officialConsoleCoverUrl(String consoleId) {
    final name = _consoleAssetNames[consoleId] ?? 'default';
    final encoded = Uri.encodeComponent('$name.png');
    return 'https://raw.githubusercontent.com/libretro/retroarch-assets/master/xmb/systematic/png/$encoded';
  }

  File? getConsoleCoverFile(String consoleId) {
    final path = consoleCoverPaths[consoleId];
    if (path != null && path.isNotEmpty && File(path).existsSync()) {
      return File(path);
    }
    return null;
  }

  Future<({bool ok, String message})> setConsoleCoverFromLocalFile(
    String consoleId,
    File imageFile,
  ) async {
    if (!await imageFile.exists()) {
      return (ok: false, message: '找不到選擇的主機圖片檔案');
    }
    await consoleCoversDir.create(recursive: true);
    final ext = p.extension(imageFile.path).toLowerCase();
    final safeExt = (ext == '.png' || ext == '.jpg' || ext == '.jpeg' || ext == '.webp')
        ? ext
        : '.png';
    final dest = File(p.join(consoleCoversDir.path, 'console_$consoleId$safeExt'));
    await imageFile.copy(dest.path);
    consoleCoverPaths[consoleId] = dest.path;
    consoleCoverUrls.remove(consoleId);
    await _saveMetadata();
    notifyListeners();
    return (ok: true, message: '已更換「${ConsoleCatalog.byId(consoleId).shortName}」本機縮圖');
  }

  Future<({bool ok, String message})> setConsoleCoverFromUrl(
    String consoleId,
    String rawUrl,
  ) async {
    final trimmed = rawUrl.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      return (ok: false, message: '請輸入正確的 http:// 或 https:// 圖片網址');
    }
    final sysName = ConsoleCatalog.byId(consoleId).shortName;
    try {
      final resp = await http
          .get(uri, headers: {'User-Agent': 'HandheldEmulator/2.4'})
          .timeout(const Duration(seconds: 12));
      if (resp.statusCode == 200 && resp.bodyBytes.length > 128) {
        await consoleCoversDir.create(recursive: true);
        final ct = (resp.headers['content-type'] ?? '').toLowerCase();
        final ext = ct.contains('jpeg') || ct.contains('jpg')
            ? '.jpg'
            : ct.contains('webp')
                ? '.webp'
                : '.png';
        final dest = File(p.join(consoleCoversDir.path, 'console_$consoleId$ext'));
        await dest.writeAsBytes(resp.bodyBytes, flush: true);
        consoleCoverPaths[consoleId] = dest.path;
        consoleCoverUrls[consoleId] = trimmed;
        await _saveMetadata();
        notifyListeners();
        return (ok: true, message: '已從網路下載並套用「$sysName」主機縮圖');
      }
      return (ok: false, message: '網路主機縮圖下載失敗 (HTTP ${resp.statusCode})');
    } catch (_) {
      consoleCoverUrls[consoleId] = trimmed;
      await _saveMetadata();
      notifyListeners();
      return (ok: true, message: '已儲存「$sysName」主機縮圖網址（連線後自動顯示）');
    }
  }

  Future<({bool ok, String message})> downloadConsoleCoverOnline(String consoleId) =>
      setConsoleCoverFromUrl(consoleId, officialConsoleCoverUrl(consoleId));

  Future<void> clearConsoleCover(String consoleId) async {
    final existing = consoleCoverPaths.remove(consoleId);
    consoleCoverUrls.remove(consoleId);
    if (existing != null && existing.isNotEmpty) {
      try {
        final f = File(existing);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    await _saveMetadata();
    notifyListeners();
  }

  /// One-tap Wi-Fi batch download of official thumbnails for ALL consoles in ConsoleCatalog.
  Future<({bool ok, bool wifiBlocked, int downloaded, int skipped, int failed, String message})>
      downloadAllConsoleCoversOnWifi({
    bool forceAll = false,
    bool ignoreWifiCheck = false,
    bool Function()? shouldCancel,
    void Function(int done, int total, String currentName)? onProgress,
  }) async {
    if (!ignoreWifiCheck) {
      final onWifi = await isWifiConnected();
      if (!onWifi) {
        return (
          ok: false,
          wifiBlocked: true,
          downloaded: 0,
          skipped: 0,
          failed: 0,
          message: '目前未連上 Wi-Fi，已暫停一鍵下載全部主機縮圖。請連上 Wi-Fi 後再試，或點「仍強制下載」。',
        );
      }
    }

    final targets = <ConsoleSystem>[];
    var skipped = 0;
    for (final sys in ConsoleCatalog.all) {
      final hasLocal = getConsoleCoverFile(sys.id) != null;
      if (!forceAll && hasLocal) {
        skipped++;
      } else {
        targets.add(sys);
      }
    }

    if (targets.isEmpty) {
      return (
        ok: true,
        wifiBlocked: false,
        downloaded: 0,
        skipped: skipped,
        failed: 0,
        message: '全部 $skipped 台主機均已下載縮圖！（若要重抓可勾選「覆蓋重抓已存在縮圖」）',
      );
    }

    var downloaded = 0;
    var failed = 0;
    var done = 0;
    for (final sys in targets) {
      if (shouldCancel?.call() == true) break;
      onProgress?.call(done, targets.length, sys.shortName);
      final res = await downloadConsoleCoverOnline(sys.id);
      if (res.ok) {
        downloaded++;
      } else {
        failed++;
      }
      done++;
      onProgress?.call(done, targets.length, sys.shortName);
    }

    final canceled = shouldCancel?.call() == true;
    final msg = canceled
        ? '已停止下載：已完成 $downloaded 台主機縮圖，略過 $skipped 台'
        : '全部主機縮圖下載完成：成功 $downloaded 台，略過已有 $skipped 台${failed > 0 ? "，失敗 $failed 台" : ""}';
    return (
      ok: true,
      wifiBlocked: false,
      downloaded: downloaded,
      skipped: skipped,
      failed: failed,
      message: msg,
    );
  }

  /// Lists all physical files stored inside the app's default internal ROM directory
  /// (e.g. `/data/user/0/com.handheld.handheld_emulator/files/roms` on Android) so
  /// users can inspect and partially or completely delete downloaded/received ROM files.
  Future<List<({File file, String relativePath, int sizeBytes})>>
      listInternalDefaultRomFiles() async {
    final root = defaultRomsDir;
    if (!await root.exists()) return const [];
    final rootNorm = p.normalize(root.absolute.path);
    final result = <({File file, String relativePath, int sizeBytes})>[];
    final queue = <Directory>[root];
    while (queue.isNotEmpty) {
      final cur = queue.removeLast();
      List<FileSystemEntity> entries;
      try {
        entries = await cur.list(followLinks: false).toList();
      } catch (_) {
        continue;
      }
      for (final entity in entries) {
        if (entity is Directory) {
          queue.add(entity);
        } else if (entity is File) {
          try {
            final full = p.normalize(entity.absolute.path);
            if (!p.isWithin(rootNorm, full)) continue;
            final rel = p.relative(full, from: rootNorm).replaceAll('\\', '/');
            final stat = await entity.stat();
            result.add((file: entity, relativePath: rel, sizeBytes: stat.size));
          } catch (_) {}
        }
      }
    }
    result.sort((a, b) => a.relativePath.compareTo(b.relativePath));
    return result;
  }

  /// Deletes the selected physical files inside [defaultRomsDir], cleans up empty
  /// subdirectories, and removes matching entries from [games].
  Future<({int deletedFiles, int removedGames, int freedBytes})>
      deleteInternalDefaultRomFiles(List<File> filesToDelete) async {
    final rootNorm = p.normalize(defaultRomsDir.absolute.path);
    final deletedPaths = <String>{};
    var deletedFiles = 0;
    var freedBytes = 0;

    for (final f in filesToDelete) {
      final norm = p.normalize(f.absolute.path);
      if (!p.isWithin(rootNorm, norm)) continue;
      try {
        if (await f.exists()) {
          final sz = await f.length();
          await f.delete();
          deletedPaths.add(norm);
          deletedFiles++;
          freedBytes += sz;
        }
      } catch (_) {}
    }

    // Prune empty subfolders under defaultRomsDir
    if (await defaultRomsDir.exists()) {
      try {
        final dirs = <Directory>[];
        await for (final entity in defaultRomsDir.list(recursive: true, followLinks: false)) {
          if (entity is Directory) dirs.add(entity);
        }
        dirs.sort((a, b) => b.path.length.compareTo(a.path.length));
        for (final d in dirs) {
          try {
            if (await d.list(followLinks: false).isEmpty) {
              await d.delete();
            }
          } catch (_) {}
        }
      } catch (_) {}
    }

    final beforeGames = games.length;
    if (deletedPaths.isNotEmpty) {
      games.removeWhere((g) {
        if (g.romPath.isEmpty) return false;
        return deletedPaths.contains(p.normalize(File(g.romPath).absolute.path));
      });
    }
    final removedGames = beforeGames - games.length;
    if (removedGames > 0) {
      await _saveMetadata();
    }
    notifyListeners();
    return (
      deletedFiles: deletedFiles,
      removedGames: removedGames,
      freedBytes: freedBytes,
    );
  }

  /// Deletes ALL physical files inside [defaultRomsDir] and removes matching entries from [games].
  Future<({int deletedFiles, int removedGames, int freedBytes})>
      clearAllInternalDefaultRomFiles() async {
    final all = await listInternalDefaultRomFiles();
    return deleteInternalDefaultRomFiles(all.map((e) => e.file).toList());
  }
}

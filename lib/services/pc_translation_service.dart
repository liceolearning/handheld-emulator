import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../models/emulator_models.dart';

class PcRuntimeInfo {
  const PcRuntimeInfo({
    required this.packageName,
    required this.displayName,
    required this.description,
    required this.downloadUrl,
  });

  final String packageName;
  final String displayName;
  final String description;
  final String downloadUrl;
}

class PcTranslationService {
  static const MethodChannel _channel =
      MethodChannel('com.handheld.handheld_emulator/pc_bridge');

  static const List<PcRuntimeInfo> knownAndroidRuntimes = [
    PcRuntimeInfo(
      packageName: 'com.winlator',
      displayName: 'Winlator 官方開源版 (Wine + Box64 + DXVK)',
      description: '最主流的 Android 開源 Windows PC 轉譯層，支援 DirectX 9/10/11 轉 Vulkan。',
      downloadUrl: 'https://github.com/brunodev85/winlator/releases',
    ),
    PcRuntimeInfo(
      packageName: 'com.winlator.cmod',
      displayName: 'Winlator Cmod (Bionic/Glibc 開源社群版)',
      description: '社群維護強化分支，針對 Snapdragon Turnip 驅動與手把支援優化。',
      downloadUrl: 'https://github.com/coffincolors/winlator/releases',
    ),
    PcRuntimeInfo(
      packageName: 'com.winlator.glibc',
      displayName: 'Winlator Glibc 分支',
      description: '採用 Glibc 原生執行環境，降低 Box64 轉譯開銷。',
      downloadUrl: 'https://github.com/longjunyu2/winlator/releases',
    ),
    PcRuntimeInfo(
      packageName: 'com.winlator.frost',
      displayName: 'Winlator Frost 分支',
      description: '內建多版本 DXVK / Box64 預設方案的開源分支。',
      downloadUrl: 'https://github.com/MrPhryaNikFrosty/Winlator-Frost/releases',
    ),
    PcRuntimeInfo(
      packageName: 'com.termux',
      displayName: 'Termux (進階 Box64 + Wine / Mobox 環境)',
      description: '進階玩家可搭配 Termux-X11 與 Box64/Wine 執行 PC 遊戲。',
      downloadUrl: 'https://github.com/termux/termux-app/releases',
    ),
  ];

  /// Takes persistable SAF URI permissions on Android and decodes the tree URI
  /// into a human-readable storage path (e.g. `/storage/emulated/0/Games`).
  Future<String?> persistAndroidTreeUri(String treeUri) async {
    if (!Platform.isAndroid || treeUri.trim().isEmpty) return null;
    try {
      return await _channel.invokeMethod<String>('persistTreeUri', {
        'treeUri': treeUri.trim(),
      });
    } catch (_) {
      return null;
    }
  }

  /// Recursively scans an Android Storage Access Framework (`content://`) tree URI
  /// across all subfolders and copies matched ROM files into [destDir].
  Future<List<Map<String, String>>> scanAndroidSafTree({
    required String treeUri,
    required List<String> extensions,
    required String destDir,
  }) async {
    if (!Platform.isAndroid) return const [];
    try {
      final res = await _channel.invokeMethod<List<dynamic>>('scanTreeUri', {
        'treeUri': treeUri,
        'extensions': extensions,
        'destDir': destDir,
      });
      if (res == null) return const [];
      return res
          .whereType<Map>()
          .map((m) => m.map((k, v) => MapEntry(k.toString(), v.toString())))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  /// Checks whether the device is currently connected to Wi-Fi (or Ethernet on desktop).
  Future<bool> isWifiOrLanConnected() async {
    if (Platform.isAndroid) {
      try {
        final ok = await _channel.invokeMethod<bool>('isWifiConnected');
        if (ok != null) return ok;
      } catch (_) {}
    }
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.any,
      );
      for (final iface in interfaces) {
        if (iface.addresses.any((a) => !a.isLoopback)) {
          return true;
        }
      }
    } catch (_) {}
    return false;
  }

  /// Best-effort brings the Android activity back to foreground after browser OAuth redirect.
  Future<void> bringAppToForeground() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('bringToFront');
    } catch (_) {}
  }

  /// Sets Android ActivityInfo.SCREEN_ORIENTATION_SENSOR / SENSOR_LANDSCAPE / PORTRAIT
  /// so physical device rotation works even when Android's system Portrait Lock is ON.
  Future<void> setNativeAndroidOrientation(String mode) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('setNativeOrientation', {'mode': mode});
    } catch (_) {}
  }

  /// Keeps Android screen awake during Wi-Fi file/folder transfers so the OS does not
  /// suspend the local HTTP server mid-transfer.
  Future<void> setKeepScreenOn(bool enabled) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('setKeepScreenOn', {'enabled': enabled});
    } catch (_) {}
  }

  /// Checks whether Android 11+ "All Files Access" (MANAGE_EXTERNAL_STORAGE) is granted
  /// so the Personal Edition can write directly into custom folders like `/storage/emulated/0/PonyEmu/Roms`.
  Future<bool> hasAllFilesPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('hasAllFilesPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Opens the Android system settings screen to grant "All Files Access" for this app.
  Future<bool> requestAllFilesPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>('requestAllFilesPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Discovers 16KB-aligned Libretro cores bundled inside the signed Android APK/AAB
  /// (used by Google Play Store builds with zero runtime binary downloading).
  Future<Map<String, String>> discoverBundledAndroidCores() async {
    if (!Platform.isAndroid) return const {};
    try {
      final res = await _channel.invokeMethod<Map<dynamic, dynamic>>('getBundledCores');
      if (res == null) return const {};
      return res.map((k, v) => MapEntry(k.toString(), v.toString()));
    } catch (_) {
      return const {};
    }
  }

  /// Detects which open-source PC translation layer apps are installed on Android.
  Future<List<String>> detectInstalledAndroidRuntimes({String? customPackage}) async {
    if (!Platform.isAndroid) return const [];
    final candidates = [
      ...knownAndroidRuntimes.map((r) => r.packageName),
      if (customPackage != null && customPackage.trim().isNotEmpty) customPackage.trim(),
    ];
    try {
      final res = await _channel.invokeMethod<List<dynamic>>(
        'checkInstalledPackages',
        {'packages': candidates},
      );
      return (res ?? const []).map((e) => e.toString()).toList();
    } catch (_) {
      return const [];
    }
  }

  /// Launches a Windows PC game:
  /// - On Windows 11: executes the `.exe` / `.bat` natively.
  /// - On Android: copies the `.exe` path to clipboard & launches the installed
  ///   Wine + Box64 + DXVK translation layer (Winlator) with container parameters.
  Future<({bool ok, String message})> launchPcGame({
    required GameEntry game,
    required PcTranslationConfig config,
  }) async {
    final exeFile = File(game.romPath);
    if (!await exeFile.exists()) {
      return (
        ok: false,
        message: '找不到 PC 遊戲執行檔：${game.romPath}\n請重新匯入 .exe / .bat 檔案。',
      );
    }

    if (Platform.isWindows) {
      try {
        await Process.start(
          exeFile.path,
          const [],
          workingDirectory: p.dirname(exeFile.path),
          mode: ProcessStartMode.detached,
          runInShell: true,
        );
        return (ok: true, message: '已在 Windows 11 原生啟動「${game.title}」');
      } catch (e) {
        return (ok: false, message: 'Windows 原生啟動失敗：$e');
      }
    }

    if (Platform.isAndroid) {
      final installed = await detectInstalledAndroidRuntimes(
        customPackage: config.customPackage,
      );
      String? targetPkg;
      if (installed.contains(config.effectivePackage)) {
        targetPkg = config.effectivePackage;
      } else if (installed.isNotEmpty) {
        targetPkg = installed.first;
      }

      if (targetPkg == null) {
        return (
          ok: false,
          message: '尚未在手機偵測到開源 PC 轉譯層（例如 Winlator / Box64+Wine）。\n'
              '請點選「前往下載開源 Winlator」安裝後，即可一鍵從本程式啟動 PC 遊戲。',
        );
      }

      await Clipboard.setData(ClipboardData(text: exeFile.path));
      try {
        final launched = await _channel.invokeMethod<bool>('launchPackage', {
          'packageName': targetPkg,
          'exePath': exeFile.path,
          'resolution': config.resolution,
          'dxWrapper': config.dxWrapper,
          'box64Preset': config.box64Preset,
        });
        if (launched == true) {
          return (
            ok: true,
            message: '已啟動 PC 轉譯層 ($targetPkg)，並已將遊戲路徑複製到剪貼簿：\n${exeFile.path}',
          );
        }
        return (ok: false, message: '無法喚起轉譯層套件：$targetPkg');
      } catch (e) {
        return (ok: false, message: '呼叫 PC 轉譯層失敗：$e');
      }
    }

    return (
      ok: false,
      message: '目前作業系統不支援直接執行 Windows .exe，請於 Android（搭配轉譯層）或 Windows 11 執行。',
    );
  }

  /// Triggers Android's native system Package Installer for a downloaded open-source
  /// Wine + Box64 + DXVK core APK via FileProvider.
  ///
  /// The native side verifies the APK parses, is signed, and (when [expectedPackage] is given)
  /// that its package name matches before the system installer is opened.
  Future<bool> installDownloadedApk(File apkFile, {String? expectedPackage}) async {
    if (!Platform.isAndroid || !await apkFile.exists()) return false;
    try {
      final res = await _channel.invokeMethod<bool>(
        'installApk',
        {'filePath': apkFile.path, 'expectedPackage': expectedPackage},
      );
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openOfficialRuntimeDownload(String url) async {
    return launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }
}

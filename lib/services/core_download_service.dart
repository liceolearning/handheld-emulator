import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart' show appFlavor;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models/console_system.dart';
import 'atomic_file.dart';

/// True for the Google Play distribution. Runtime native .so downloading is disabled there.
///
/// Bound to the Android product flavor: `flutter build ... --flavor play` automatically sets
/// `FLUTTER_APP_FLAVOR=play`, so forgetting `--dart-define=GOOGLE_PLAY_BUILD=true` can no longer
/// leave a Play build with core downloading enabled. The explicit define still works too.
const bool kGooglePlayBuild =
    bool.fromEnvironment('GOOGLE_PLAY_BUILD', defaultValue: false) || appFlavor == 'play';

class CoreDownloadResult {
  const CoreDownloadResult({
    required this.ok,
    required this.message,
    this.extractedCoreFile,
    this.requiresApkInstall = false,
  });

  final bool ok;
  final String message;
  final File? extractedCoreFile;
  final bool requiresApkInstall;
}

class CoreDownloadService {
  /// Cores verified unusable during 6-second native cross-testing (SIGSEGV crash,
  /// OpenGL/Vulkan HW-render-only without CPU fallback, solid white/black screen,
  /// or ROM load rejection). Permanently removed from catalog & blocked from download.
  static const Map<String, String> blockedCoreReasons = {
    'ppsspp_libretro': '6 秒交叉測試全黑畫面（需 OpenGL ES / Vulkan 硬體渲染宿主）',
    'flycast_libretro': '6 秒交叉測試拒絕載入（僅支援 OpenGL 硬體渲染）',
    'citra_libretro': '6 秒交叉測試拒絕載入（僅支援 OpenGL 硬體渲染）',
    'citra2018_libretro': '6 秒交叉測試拒絕載入（僅支援 OpenGL 硬體渲染）',
    'dolphin_libretro': '6 秒交叉測試閃退 SIGSEGV（僅支援 OpenGL / Vulkan 硬體渲染）',
    'pcsx2_libretro': '6 秒交叉測試無法啟動（僅支援 OpenGL / Vulkan 且需主機 BIOS）',
    'play_libretro': '6 秒交叉測試閃退 SIGSEGV（僅支援 OpenGL 硬體渲染）',
    'mupen64plus_next_gles3_libretro': '僅支援 OpenGL ES 3 硬體渲染（請改用實測通過之 ParaLLEl N64 軟體核心）',
    'mupen64plus_next_libretro': '僅支援 OpenGL 硬體渲染（請改用實測通過之 ParaLLEl N64 軟體核心）',
    'desmume2015_libretro': '6 秒交叉測試全程 180 幀純白畫面（請改用實測通過之 melonDS / melonDS DS / DeSmuME）',
    'mesen_libretro': '6 秒交叉測試閃退 SIGSEGV（請改用 FCEUmm / Nestopia / QuickNES）',
    'mesen-s_libretro': '6 秒交叉測試閃退 SIGSEGV（請改用 Snes9x / bsnes / Supafaust）',
    'fbalpha2012_libretro': '6 秒交叉測試載入失敗（請改用實測通過之 FBNeo / MAME 2003-Plus）',
    'fbalpha2012_cps1_libretro': '6 秒交叉測試閃退 SIGSEGV（請改用 FBNeo）',
    'fbalpha2012_cps2_libretro': '6 秒交叉測試載入失敗（請改用 FBNeo）',
    'fbalpha2012_cps3_libretro': '6 秒交叉測試載入失敗（請改用 FBNeo）',
    'fbalpha2012_neogeo_libretro': '6 秒交叉測試載入失敗（請改用 FBNeo）',
    'mame2003_libretro': '6 秒交叉測試載入失敗（請改用實測通過之 MAME 2003-Plus / 2010 / MAME）',
    'yabasanshiro_libretro': '6 秒交叉測試拒絕載入（僅支援 OpenGL，請改用 Yabause）',
    'kronos_libretro': '無 Android arm64 版本且僅支援 OpenGL（請改用 Yabause）',
    'mednafen_saturn_libretro': '6 秒交叉測試未含官方 BIOS 拒絕載入（請改用 Yabause）',
    'prosystem_libretro': '6 秒交叉測試全程純黑畫面',
    'vice_x64_libretro': '6 秒交叉測試全程純黑畫面',
    'amiberry_libretro': '6 秒交叉測試全程純黑畫面（請改用 PUAE）',
    'px68k_libretro': '6 秒交叉測試閃退 SIGSEGV',
    'x1_libretro': '6 秒交叉測試閃退 SIGSEGV',
    'craft_libretro': '6 秒交叉測試閃退 SIGSEGV（需 OpenGL）',
    'neocd_libretro': '6 秒交叉測試閃退 SIGSEGV',
    'pocketcdg_libretro': '6 秒交叉測試閃退 SIGSEGV',
    'sameduck_libretro': '6 秒交叉測試閃退 SIGSEGV',
    'gearcoleco_libretro': '6 秒交叉測試拒絕載入測試 ROM',
    'bluemsx_libretro': '6 秒交叉測試缺少系統資料庫拒絕載入',
    'fmsx_libretro': '6 秒交叉測試缺少系統 ROM 拒絕載入',
    'a5200_libretro': '6 秒交叉測試缺少 BIOS 拒絕載入',
    'handy_libretro': '6 秒交叉測試缺少 Lynx BIOS 拒絕載入',
    'mednafen_lynx_libretro': '6 秒交叉測試缺少 Lynx BIOS 拒絕載入',
    'o2em_libretro': '6 秒交叉測試缺少 BIOS 拒絕載入',
    'nxengine_libretro': '6 秒交叉測試未內含資料檔拒絕載入',
    'dinothawr_libretro': '6 秒交叉測試載入失敗',
    'cannonball_libretro': '6 秒交叉測試未內含街機 ROM 拒絕載入',
    'geardox_libretro': '實測拒絕載入所有 DOS 遊戲（Core rejected ROM file），請改用 DOSBox-Pure / DOSBox-SVN / DOSBox-core / DOSBox-X',
  };

  static bool isCoreBlocked(String coreId) => blockedCoreReasons.containsKey(coreId);

  /// Returns false for cores that must be excluded in a Google Play build
  /// (Non-commercial licensed cores and standalone APK installer runtimes).
  static bool isCoreAllowedInCurrentBuild(CoreSpec core, {bool? googlePlayBuild}) {
    final isPlay = googlePlayBuild ?? kGooglePlayBuild;
    if (!isPlay) return true;
    return !core.isNonCommercial && !core.isApkInstallerCore;
  }

  /// Returns the cores of [sys] eligible for the current distribution flavor.
  static List<CoreSpec> allowedCoresFor(ConsoleSystem sys, {bool? googlePlayBuild}) =>
      sys.availableCores
          .where((c) => isCoreAllowedInCurrentBuild(c, googlePlayBuild: googlePlayBuild))
          .toList();

  /// Returns the official open-source download URL for a specific [CoreSpec].
  /// Supports both official Libretro Buildbot cores and official GitHub Release PC cores
  /// (Wine + Box64 + DXVK / DXVK Vulkan layer).
  static String? buildOfficialCoreUrl(CoreSpec core) {
    if (kGooglePlayBuild) return null;
    if (isCoreBlocked(core.id)) return null;
    if (!core.supportsOnlineDownload) return null;
    if (core.directDownloadUrl != null && core.directDownloadUrl!.isNotEmpty) {
      return core.directDownloadUrl!;
    }
    if (Platform.isAndroid) {
      final abi = Platform.version.toLowerCase().contains('x64')
          ? 'x86_64'
          : 'arm64-v8a';
      return 'https://buildbot.libretro.com/nightly/android/latest/$abi/${core.effectiveAndroidCore}_android.so.zip';
    }
    if (Platform.isWindows) {
      return 'https://buildbot.libretro.com/nightly/windows/x86_64/latest/${core.effectiveWindowsCore}.dll.zip';
    }
    if (Platform.isLinux) {
      return 'https://buildbot.libretro.com/nightly/linux/x86_64/latest/${core.effectiveWindowsCore}.so.zip';
    }
    return null;
  }

  /// Convenience helper for a console's default recommended core.
  static String? buildOfficialUrl(ConsoleSystem sys) =>
      buildOfficialCoreUrl(sys.defaultCore);

  /// Optional pinned SHA-256 (lowercase hex) of the extracted core file, keyed by file name
  /// (e.g. `snes9x_libretro_android.so`). Empty by default: Libretro buildbot `nightly/latest`
  /// URLs are floating, so hashes can only be pinned for a specific reviewed build. When an entry
  /// exists, a mismatching download is refused.
  static const Map<String, String> pinnedCoreSha256 = {};

  /// Validates that [bytes] is a native library for the current platform
  /// (ELF aarch64/x86_64 on Android/Linux, PE x86_64 on Windows). Returns an error or null.
  static String? validateNativeLibrary(List<int> bytes, String fileName) {
    if (bytes.length < 64) return '核心檔案過小或已損毀';
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.so')) {
      if (bytes[0] != 0x7F || bytes[1] != 0x45 || bytes[2] != 0x4C || bytes[3] != 0x46) {
        return '不是有效的 ELF 核心檔（檔頭不符）';
      }
      final machine = bytes[18] | (bytes[19] << 8);
      const aarch64 = 183, x8664 = 62;
      if (machine != aarch64 && machine != x8664) {
        return '核心 CPU 架構不受支援（e_machine=$machine）';
      }
      if (Platform.isAndroid) {
        final expectX64 = Platform.version.toLowerCase().contains('x64');
        if (machine != (expectX64 ? x8664 : aarch64)) {
          return '核心 CPU 架構與此裝置不符（e_machine=$machine）';
        }
      }
      return null;
    }
    if (lower.endsWith('.dll')) {
      if (bytes[0] != 0x4D || bytes[1] != 0x5A) return '不是有效的 PE/DLL 核心檔（檔頭不符）';
      final peOff = bytes[60] | (bytes[61] << 8) | (bytes[62] << 16) | (bytes[63] << 24);
      if (peOff < 0 || peOff + 6 > bytes.length) return 'PE 標頭位置異常';
      if (bytes[peOff] != 0x50 || bytes[peOff + 1] != 0x45) return 'PE 簽章不符';
      final machine = bytes[peOff + 4] | (bytes[peOff + 5] << 8);
      if (machine != 0x8664) return 'DLL 不是 x64 版本（machine=0x${machine.toRadixString(16)}）';
      return null;
    }
    return null;
  }

  /// Trust-on-first-use hash ledger stored next to the cores. Returns a human readable note when
  /// the same core file was previously installed with a different hash (nightly update, or
  /// tampering), and records the new hash. Never throws.
  static Future<String?> recordCoreHash(Directory coresDir, String fileName, List<int> bytes) async {
    try {
      final digest = crypto.sha256.convert(bytes).toString();
      final pinned = pinnedCoreSha256[fileName];
      if (pinned != null && pinned.toLowerCase() != digest) {
        return 'PIN_MISMATCH:$digest';
      }
      final ledger = File(p.join(coresDir.path, '.he_core_hashes.json'));
      Map<String, dynamic> data = {};
      if (await ledger.exists()) {
        try {
          data = (jsonDecode(await ledger.readAsString()) as Map).cast<String, dynamic>();
        } catch (_) {}
      }
      final prev = data[fileName] as Map?;
      final prevHash = prev?['sha256'] as String?;
      data[fileName] = {
        'sha256': digest,
        'recordedAt': DateTime.now().toUtc().toIso8601String(),
        if (prevHash != null && prevHash != digest) 'previousSha256': prevHash,
      };
      await ledger.writeAsString(jsonEncode(data), flush: true);
      if (prevHash != null && prevHash != digest) {
        return '此核心與上次安裝版本的 SHA-256 不同（可能是 nightly 更新）：${digest.substring(0, 12)}…';
      }
    } catch (_) {}
    return null;
  }

  /// Manually downloads and extracts an official open-source [CoreSpec]
  /// into app-private internal storage.
  Future<CoreDownloadResult> downloadOfficialCoreSpec({
    required CoreSpec core,
    required Directory coresDir,
    void Function(double progress, String statusText)? onProgress,
  }) async {
    final blockedReason = blockedCoreReasons[core.id];
    if (blockedReason != null) {
      return CoreDownloadResult(
        ok: false,
        message: '已限制下載「${core.displayName}」：$blockedReason',
      );
    }

    if (kGooglePlayBuild) {
      return const CoreDownloadResult(
        ok: false,
        message: '此為 Google Play 合規封裝版本，不支援執行期從外部下載核心；請改用內嵌核心或本機匯入。',
      );
    }

    final url = buildOfficialCoreUrl(core);
    if (url == null) {
      return CoreDownloadResult(
        ok: false,
        message: '${core.displayName} 目前不支援線上自動下載，請手動匯入對應核心檔。',
      );
    }

    const maxAttempts = 3;
    const timeout = Duration(seconds: 35);
    Object? lastError;

    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      final client = http.Client();
      try {
        final sourceLabel = core.directDownloadUrl != null
            ? '正在連線至官方 GitHub 開源伺服器...'
            : '正在連線至官方 Libretro Buildbot...';
        onProgress?.call(
          0.03,
          attempt == 1 ? sourceLabel : '重新連線下載核心（第 $attempt/$maxAttempts 次）...',
        );
        final req = http.Request('GET', Uri.parse(url))
          ..headers['User-Agent'] = 'HandheldEmulator/2.4.2'
          ..headers['Accept-Encoding'] = 'identity'
          ..headers['Accept'] = '*/*';
        final response = await client.send(req).timeout(timeout);

        if (response.statusCode != 200) {
          lastError = 'HTTP ${response.statusCode}';
          if ((response.statusCode >= 500 || response.statusCode == 429) &&
              attempt < maxAttempts) {
            await Future<void>.delayed(Duration(milliseconds: 800 * attempt));
            continue;
          }
          return CoreDownloadResult(
            ok: false,
            message: '官方伺服器回應錯誤 (HTTP ${response.statusCode})，請檢查網路連線或改用本機匯入。',
          );
        }

        await coresDir.create(recursive: true);
        final totalBytes = response.contentLength ?? 0;

        // Case 1: Large Android APK core (Wine + Box64 + DXVK) — stream directly to disk to prevent OOM
        if (core.isApkInstallerCore) {
          final fileName = p.basename(Uri.parse(url).path);
          final outFile = File(p.join(coresDir.path, fileName.isEmpty ? '${core.id}.apk' : fileName));
          final tmpFile = File('${outFile.path}.part_${DateTime.now().microsecondsSinceEpoch}');
          final sink = tmpFile.openWrite();
          var received = 0;
          try {
            await for (final chunk in response.stream.timeout(timeout)) {
              sink.add(chunk);
              received += chunk.length;
              final displayTotal = received > totalBytes ? received : totalBytes;
              if (displayTotal > 0) {
                final pct = (received / displayTotal).clamp(0.0, 1.0);
                final mb = (received / (1024 * 1024)).toStringAsFixed(1);
                final totMb = (displayTotal / (1024 * 1024)).toStringAsFixed(1);
                onProgress?.call(pct * 0.96, '下載轉譯核心 $mb / $totMb MB');
              } else {
                final mb = (received / (1024 * 1024)).toStringAsFixed(1);
                onProgress?.call(0.5, '下載轉譯核心 $mb MB');
              }
            }
            await sink.flush();
          } catch (e) {
            await sink.close();
            try {
              if (await tmpFile.exists()) await tmpFile.delete();
            } catch (_) {}
            rethrow;
          }
          await sink.close();
          await AtomicFile.replace(tmpFile, outFile);
          onProgress?.call(1.0, '下載完成，準備啟動安裝程式');
          return CoreDownloadResult(
            ok: true,
            message: '已下載合規核心：${core.displayName}（${p.basename(outFile.path)}）',
            extractedCoreFile: outFile,
            requiresApkInstall: true,
          );
        }

        // Case 2 & 3: Compressed archive (.tar.gz for DXVK or .zip for Libretro cores)
        final chunks = <int>[];
        var received = 0;
        await for (final chunk in response.stream.timeout(timeout)) {
          chunks.addAll(chunk);
          received += chunk.length;
          final displayTotal = received > totalBytes ? received : totalBytes;
          if (displayTotal > 0) {
            final pct = (received / displayTotal).clamp(0.0, 1.0);
            final mb = (received / (1024 * 1024)).toStringAsFixed(2);
            final totMb = (displayTotal / (1024 * 1024)).toStringAsFixed(2);
            onProgress?.call(pct * 0.85, '下載中 $mb / $totMb MB');
          } else {
            final mb = (received / (1024 * 1024)).toStringAsFixed(2);
            onProgress?.call(0.5, '下載中 $mb MB');
          }
        }

        if (chunks.isEmpty) {
          throw const HttpException('伺服器回傳空白核心檔');
        }

        if (core.isTarGzCore) {
          onProgress?.call(0.9, '正在解壓縮 DXVK DirectX 轉 Vulkan 模組...');
          final gzBytes = GZipDecoder().decodeBytes(chunks);
          final tarArchive = TarDecoder().decodeBytes(gzBytes);
          final dxvkDir = Directory(p.join(coresDir.path, 'dxvk'));
          await dxvkDir.create(recursive: true);

          File? primaryDll;
          var dllCount = 0;
          for (final item in tarArchive) {
            if (!item.isFile) continue;
            final lower = item.name.toLowerCase();
            if (!lower.endsWith('.dll')) continue;
            final parts = p.posix.split(p.posix.normalize(item.name));
            final archFolder = parts.contains('x64')
                ? 'x64'
                : parts.contains('x32')
                    ? 'x32'
                    : 'dll';
            final outFile = File(p.join(dxvkDir.path, archFolder, p.basename(item.name)));
            await outFile.parent.create(recursive: true);
            await outFile.writeAsBytes(item.content as List<int>, flush: true);
            dllCount++;
            if (archFolder == 'x64' && p.basename(lower) == 'd3d11.dll') {
              primaryDll = outFile;
            } else {
              primaryDll ??= outFile;
            }
          }
          if (primaryDll == null) {
            return const CoreDownloadResult(
              ok: false,
              message: 'DXVK 壓縮檔中找不到有效的 DirectX 轉譯 DLL。',
            );
          }
          onProgress?.call(1.0, 'DXVK 模組解壓完成（共 $dllCount 個 DLL）');
          return CoreDownloadResult(
            ok: true,
            message: '已安裝合規核心：${core.displayName}（已解壓 $dllCount 個 Vulkan 轉譯 DLL 至 cores/dxvk）',
            extractedCoreFile: primaryDll,
          );
        }

        onProgress?.call(0.9, '正在解壓縮開源核心檔案...');
        final archive = ZipDecoder().decodeBytes(chunks);

        File? extracted;
        String? coreHashNote;
        for (final item in archive) {
          if (!item.isFile) continue;
          final lower = item.name.toLowerCase();
          if (lower.endsWith('.so') || lower.endsWith('.dll')) {
            final contentBytes = item.content as List<int>;
            final invalid = validateNativeLibrary(contentBytes, item.name);
            if (invalid != null) {
              return CoreDownloadResult(
                ok: false,
                message: '已拒絕安裝「${core.displayName}」：$invalid',
              );
            }
            final hashNote = await recordCoreHash(coresDir, p.basename(item.name), contentBytes);
            if (hashNote != null && hashNote.startsWith('PIN_MISMATCH:')) {
              return CoreDownloadResult(
                ok: false,
                message: '已拒絕安裝「${core.displayName}」：SHA-256 與內建釘選值不符（${hashNote.substring(13, 25)}…）',
              );
            }
            coreHashNote = hashNote;
            final outPath = p.join(coresDir.path, p.basename(item.name));
            final outFile = File(outPath);
            final tmpOut = File('$outPath.part_${DateTime.now().microsecondsSinceEpoch}');
            await tmpOut.writeAsBytes(contentBytes, flush: true);
            try {
              await AtomicFile.replace(tmpOut, outFile);
              extracted = outFile;
            } catch (_) {
              try {
                if (await tmpOut.exists()) await tmpOut.delete();
              } catch (_) {}
              rethrow;
            }
            break;
          }
        }

        if (extracted == null || !await extracted.exists()) {
          return const CoreDownloadResult(
            ok: false,
            message: '壓縮檔內找不到有效的 .so / .dll 核心檔案。',
          );
        }

        onProgress?.call(1.0, '核心下載完成');
        return CoreDownloadResult(
          ok: true,
          message: '已成功下載合規核心：${core.displayName} (${p.basename(extracted.path)})'
              '${coreHashNote != null ? '\n$coreHashNote' : ''}',
          extractedCoreFile: extracted,
        );
      } catch (e) {
        lastError = e;
        if (attempt < maxAttempts) {
          await Future<void>.delayed(Duration(milliseconds: 800 * attempt));
          continue;
        }
      } finally {
        client.close();
      }
    }

    return CoreDownloadResult(
      ok: false,
      message: '下載核心失敗（已重試 $maxAttempts 次）：$lastError',
    );
  }
}

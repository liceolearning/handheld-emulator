import 'dart:io';
import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models/console_system.dart';

/// Build-time flag: set `--dart-define=GOOGLE_PLAY_BUILD=true` when building
/// the Google Play Store AAB so runtime native .so downloading is disabled.
const bool kGooglePlayBuild =
    bool.fromEnvironment('GOOGLE_PLAY_BUILD', defaultValue: false);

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

  /// Returns the official open-source download URL for a specific [CoreSpec].
  /// Supports both official Libretro Buildbot cores and official GitHub Release PC cores
  /// (Wine + Box64 + DXVK / DXVK Vulkan layer).
  static String? buildOfficialCoreUrl(CoreSpec core) {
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
          if (await outFile.exists()) {
            try {
              await outFile.delete();
            } catch (_) {}
          }
          await tmpFile.rename(outFile.path);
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
        for (final item in archive) {
          if (!item.isFile) continue;
          final lower = item.name.toLowerCase();
          if (lower.endsWith('.so') || lower.endsWith('.dll')) {
            final outPath = p.join(coresDir.path, p.basename(item.name));
            final outFile = File(outPath);
            final tmpOut = File('$outPath.part_${DateTime.now().microsecondsSinceEpoch}');
            await tmpOut.writeAsBytes(item.content as List<int>, flush: true);
            try {
              if (await outFile.exists()) await outFile.delete();
              extracted = await tmpOut.rename(outPath);
            } catch (_) {
              await outFile.writeAsBytes(item.content as List<int>, flush: true);
              try {
                if (await tmpOut.exists()) await tmpOut.delete();
              } catch (_) {}
              extracted = outFile;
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
          message: '已成功下載合規核心：${core.displayName} (${p.basename(extracted.path)})',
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

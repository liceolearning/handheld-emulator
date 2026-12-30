import 'dart:io';
import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

class FreeGameSpec {
  const FreeGameSpec({
    required this.id,
    required this.title,
    required this.consoleId,
    required this.description,
    required this.license,
    required this.sizeBytes,
    required this.downloadUrl,
    required this.fileName,
    this.extractZipEntryExt,
    this.keepZipIntact = false,
  });

  final String id;
  final String title;
  final String consoleId;
  final String description;
  final String license;
  final int sizeBytes;
  final String downloadUrl;
  final String fileName;
  final String? extractZipEntryExt; // If non-null, extracts first matching ext from zip
  final bool keepZipIntact; // True for DOSBox-Pure zips which boot directly as .zip

  String get sizeLabel {
    if (sizeBytes < 1024 * 1024) {
      final kb = (sizeBytes / 1024).ceil();
      return '$kb KB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Curated catalog of 100% free, copyright-free / open-source / public-domain / shareware
/// games hosted on official Libretro, WASM-4, and Freedoom release servers (all verified HTTP 200).
class FreeGamesCatalog {
  static const List<FreeGameSpec> all = [
    // WASM-4 Open-Source Fantasy Console Games
    FreeGameSpec(
      id: 'wasm4_snake',
      title: '貪食蛇 Snake (WASM-4)',
      consoleId: 'wasm4',
      description: '經典復古四色像素貪食蛇，開源 MIT 卡帶，體積超小秒裝即玩。',
      license: 'MIT (Open Source)',
      sizeBytes: 11394,
      downloadUrl: 'https://wasm4.org/carts/snake.wasm',
      fileName: 'snake.wasm',
    ),
    FreeGameSpec(
      id: 'wasm4_minesweeper',
      title: '踩地雷 Minesweeper (WASM-4)',
      consoleId: 'wasm4',
      description: '經典邏輯踩地雷遊戲，支援手把與觸控操作。',
      license: 'MIT (Open Source)',
      sizeBytes: 20125,
      downloadUrl: 'https://wasm4.org/carts/minesweeper.wasm',
      fileName: 'minesweeper.wasm',
    ),
    FreeGameSpec(
      id: 'wasm4_watris',
      title: '方塊消除 Watris (WASM-4)',
      consoleId: 'wasm4',
      description: '極簡流暢的開源俄羅斯方塊風格益智遊戲。',
      license: 'MIT (Open Source)',
      sizeBytes: 2628,
      downloadUrl: 'https://wasm4.org/carts/watris.wasm',
      fileName: 'watris.wasm',
    ),
    FreeGameSpec(
      id: 'wasm4_2048',
      title: '數字合併 2048 (WASM-4)',
      consoleId: 'wasm4',
      description: '無廣告開源 2048 數字益智卡帶。',
      license: 'MIT (Open Source)',
      sizeBytes: 12469,
      downloadUrl: 'https://wasm4.org/carts/2048.wasm',
      fileName: '2048.wasm',
    ),
    FreeGameSpec(
      id: 'wasm4_antcopter',
      title: '螞蟻直升機 Antcopter (WASM-4)',
      consoleId: 'wasm4',
      description: '節奏明快的開源橫向閃避動作小遊戲。',
      license: 'MIT (Open Source)',
      sizeBytes: 33454,
      downloadUrl: 'https://wasm4.org/carts/antcopter.wasm',
      fileName: 'antcopter.wasm',
    ),
    FreeGameSpec(
      id: 'wasm4_pong',
      title: '經典乒乓球 Pong (WASM-4)',
      consoleId: 'wasm4',
      description: '支援雙人同樂的開源經典乒乓球對戰。',
      license: 'MIT (Open Source)',
      sizeBytes: 6818,
      downloadUrl: 'https://wasm4.org/carts/pong.wasm',
      fileName: 'pong.wasm',
    ),

    // TIC-80 Open-Source Fantasy Console Games
    FreeGameSpec(
      id: 'tic80_dave',
      title: '危險戴夫 Dangerous Dave (TIC-80)',
      consoleId: 'tic80',
      description: '致敬經典 PC 橫向動作冒險的開源 TIC-80 卡帶。',
      license: 'MIT / Freeware',
      sizeBytes: 93742,
      downloadUrl: 'https://buildbot.libretro.com/assets/cores/TIC-80/Dangerous%20Dave.tic',
      fileName: 'Dangerous_Dave.tic',
    ),
    FreeGameSpec(
      id: 'tic80_candyrain',
      title: '糖果雨 Candy Rain (TIC-80)',
      consoleId: 'tic80',
      description: '色彩繽紛的開源休閒接物小遊戲。',
      license: 'MIT / Freeware',
      sizeBytes: 21716,
      downloadUrl: 'https://buildbot.libretro.com/assets/cores/TIC-80/Candy%20Rain.tic',
      fileName: 'Candy_Rain.tic',
    ),

    // NES / FC Free Homebrew Games
    FreeGameSpec(
      id: 'nes_alter_ego',
      title: '靈魂分身 Alter Ego (NES 免費自製)',
      consoleId: 'nes',
      description: '口碑極佳的紅白機免費開源解謎平台動作遊戲。',
      license: 'Freeware / Homebrew',
      sizeBytes: 40976,
      downloadUrl:
          'https://buildbot.libretro.com/assets/cores/Nintendo%20-%20Nintendo%20Entertainment%20System/Alter%20Ego.nes',
      fileName: 'Alter_Ego.nes',
    ),
    FreeGameSpec(
      id: 'nes_bobl',
      title: '泡泡冒險 Bobl (NES 免費自製)',
      consoleId: 'nes',
      description: '扮演泡泡在迷宮探險的高完成度 NES 免費獨立遊戲。',
      license: 'Freeware / Homebrew',
      sizeBytes: 65552,
      downloadUrl:
          'https://buildbot.libretro.com/assets/cores/Nintendo%20-%20Nintendo%20Entertainment%20System/Bobl%20%28v1.1%29.nes',
      fileName: 'Bobl_v1.1.nes',
    ),
    FreeGameSpec(
      id: 'nes_chrono_knight',
      title: '時空騎士 Chrono Knight (NES 免費自製)',
      consoleId: 'nes',
      description: '懷舊 8-bit 動作平台過關免費自製卡帶。',
      license: 'Freeware / Homebrew',
      sizeBytes: 524304,
      downloadUrl:
          'https://buildbot.libretro.com/assets/cores/Nintendo%20-%20Nintendo%20Entertainment%20System/Chrono%20Knight.nes',
      fileName: 'Chrono_Knight.nes',
    ),

    // GB & GBA Free Homebrew Games
    FreeGameSpec(
      id: 'gb_deadeus',
      title: 'Deadeus 暗黑冒險 RPG (Game Boy 免費版)',
      consoleId: 'gb',
      description: '多結局像素恐怖冒險 RPG，知名免費開源 Game Boy 獨立佳作。',
      license: 'Freeware / Homebrew',
      sizeBytes: 1048576,
      downloadUrl:
          'https://buildbot.libretro.com/assets/cores/Nintendo%20-%20GameBoy/Deadeus.gb',
      fileName: 'Deadeus.gb',
    ),
    FreeGameSpec(
      id: 'gba_celeste',
      title: '蔚藍經典版 Celeste Classic (GBA 免費移植)',
      consoleId: 'gba',
      description: '經典高難度攀登跳躍遊戲開源 GBA 免費移植版。',
      license: 'MIT / Open Source',
      sizeBytes: 809112,
      downloadUrl:
          'https://buildbot.libretro.com/assets/cores/Nintendo%20-%20GameBoy%20Advance/Celeste%20Classic%20%28v1.0%29.zip',
      fileName: 'Celeste_Classic_GBA.gba',
      extractZipEntryExt: '.gba',
    ),

    // SNES Free Homebrew
    FreeGameSpec(
      id: 'snes_boss_gaiden',
      title: 'Super Boss Gaiden (SNES 免費自製)',
      consoleId: 'snes',
      description: '超任 16-bit 免費自製橫向動作關卡遊戲。',
      license: 'Freeware / Homebrew',
      sizeBytes: 2780751,
      downloadUrl:
          'https://buildbot.libretro.com/assets/cores/Nintendo%20-%20Super%20Nintendo%20Entertainment%20System/Super%20Boss%20Gaiden%20%28Japan%29.zip',
      fileName: 'Super_Boss_Gaiden.sfc',
      extractZipEntryExt: '.sfc',
    ),

    // DOS Freeware / Shareware Classics (works directly in DOSBox-Pure with Mouse Cursor!)
    FreeGameSpec(
      id: 'dos_keen1',
      title: '指揮官基恩 1 Commander Keen (DOS 免費體驗版)',
      consoleId: 'dos',
      description: '1990 年 id Software 經典 DOS 橫向捲軸名作（官方合法免費分享版）。',
      license: 'Official Free Shareware',
      sizeBytes: 151265,
      downloadUrl:
          'https://buildbot.libretro.com/assets/cores/DOS/Commander%20Keen%201%20-%20Marooned%20on%20Mars%20%281990%29.zip',
      fileName: 'Commander_Keen_1.zip',
      keepZipIntact: true,
    ),
    FreeGameSpec(
      id: 'dos_wolf3d',
      title: '德軍總部 3D Wolfenstein 3D (DOS 免費分享版)',
      consoleId: 'dos',
      description: '第一人稱射擊遊戲始祖（官方合法免費分享版），支援 DOS 虛擬鍵盤與滑鼠鼠標！',
      license: 'Official Free Shareware',
      sizeBytes: 680866,
      downloadUrl:
          'https://buildbot.libretro.com/assets/cores/DOS/Wolfenstein%203D%20%281991%29.zip',
      fileName: 'Wolfenstein_3D.zip',
      keepZipIntact: true,
    ),
    FreeGameSpec(
      id: 'dos_raptor',
      title: '雷電猛禽 Raptor: Call of the Shadows (DOS 免費版)',
      consoleId: 'dos',
      description: '經典 DOS 縱向空戰射擊大作（官方免費分享版），支援滑鼠鼠標操作！',
      license: 'Official Free Shareware',
      sizeBytes: 1843559,
      downloadUrl:
          'https://buildbot.libretro.com/assets/cores/DOS/Raptor%20-%20Call%20of%20the%20Shadows%20%281999%29.zip',
      fileName: 'Raptor_DOS.zip',
      keepZipIntact: true,
    ),

    // PrBoom / Freedoom Open-Source FPS
    FreeGameSpec(
      id: 'prboom_freedoom1',
      title: 'Freedoom: Phase 1 (BSD 完全開源 3D 射擊)',
      consoleId: 'prboom',
      description: '100% 免費開源無版權的完整 3D 第一人稱射擊遊戲（BSD-3-Clause），搭配 PrBoom 核心即開即玩。',
      license: 'BSD-3-Clause (100% Open Source)',
      sizeBytes: 24143781,
      downloadUrl:
          'https://github.com/freedoom/freedoom/releases/download/v0.13.0/freedoom-0.13.0.zip',
      fileName: 'freedoom1.wad',
      extractZipEntryExt: 'freedoom1.wad',
    ),
  ];

  static int get totalBytes => all.fold(0, (sum, item) => sum + item.sizeBytes);

  static String formatBytes(int bytes) {
    if (bytes < 1024 * 1024) return '${(bytes / 1024).ceil()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class FreeGameDownloadService {
  static const Duration _requestTimeout = Duration(seconds: 30);
  static const int _maxAttempts = 3;

  /// Verifies that [dir] can actually create and write a file (Android 11-16
  /// Scoped Storage allows `Directory.create` to succeed on `/storage/emulated/0/...`
  /// while rejecting `File.openWrite` with `EPERM`).
  static Future<bool> isDirectoryWritable(Directory dir) async {
    try {
      await dir.create(recursive: true);
      final probe = File(
        p.join(dir.path, '.he_write_probe_${DateTime.now().microsecondsSinceEpoch}.tmp'),
      );
      await probe.writeAsBytes(const [0x48, 0x45], flush: true);
      if (await probe.exists()) {
        await probe.delete();
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<({Directory dir, bool usedFallback})> _resolveWritableDir(
    Directory primary,
    Directory? fallback,
  ) async {
    if (await isDirectoryWritable(primary)) {
      return (dir: primary, usedFallback: false);
    }
    if (fallback != null && fallback.path != primary.path) {
      if (await isDirectoryWritable(fallback)) {
        return (dir: fallback, usedFallback: true);
      }
    }
    // Last attempt: create primary and let caller surface the exact OS error.
    await primary.create(recursive: true);
    return (dir: primary, usedFallback: false);
  }

  Future<File> _commitTempFile(File tempFile, File finalFile) async {
    try {
      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      return await tempFile.rename(finalFile.path);
    } catch (_) {
      // Cross-device rename or Windows transient lock fallback: copy + delete temp.
      final bytes = await tempFile.readAsBytes();
      await finalFile.writeAsBytes(bytes, flush: true);
      try {
        if (await tempFile.exists()) await tempFile.delete();
      } catch (_) {}
      return finalFile;
    }
  }

  /// Streams a free copyright-free game cleanly to disk (low RAM usage for 4GB devices)
  /// with automatic fallback to [fallbackConsoleRomDir] if [targetConsoleRomDir] is
  /// read-only or blocked by Android Scoped Storage / Windows folder permissions,
  /// plus automatic network retries and timeouts.
  Future<({bool ok, File? romFile, bool usedFallbackDir, String message})> downloadFreeGame({
    required FreeGameSpec game,
    required Directory targetConsoleRomDir,
    Directory? fallbackConsoleRomDir,
    void Function(double progress, String status)? onProgress,
  }) async {
    Directory activeDir;
    bool usedFallback = false;
    try {
      final resolved = await _resolveWritableDir(targetConsoleRomDir, fallbackConsoleRomDir);
      activeDir = resolved.dir;
      usedFallback = resolved.usedFallback;
    } catch (e) {
      return (
        ok: false,
        romFile: null,
        usedFallbackDir: false,
        message: '下載資料夾無法寫入：$e',
      );
    }

    final needsExtract = game.extractZipEntryExt != null && !game.keepZipIntact;
    Object? lastError;

    for (var attempt = 1; attempt <= _maxAttempts; attempt++) {
      final client = http.Client();
      File? tempFile;
      try {
        onProgress?.call(
          0.03,
          attempt == 1 ? '連線下載中...' : '重新連線下載中（第 $attempt/$_maxAttempts 次）...',
        );

        final req = http.Request('GET', Uri.parse(game.downloadUrl))
          ..headers['User-Agent'] = 'HandheldEmulator/2.4.2'
          ..headers['Accept-Encoding'] = 'identity'
          ..headers['Accept'] = '*/*';

        final response = await client.send(req).timeout(_requestTimeout);

        if (response.statusCode != 200) {
          lastError = 'HTTP ${response.statusCode}';
          // Retry transient 5xx / 429; fail fast on 404/403
          if (response.statusCode >= 500 || response.statusCode == 429) {
            if (attempt < _maxAttempts) {
              await Future<void>.delayed(Duration(milliseconds: 700 * attempt));
              continue;
            }
          }
          return (
            ok: false,
            romFile: null,
            usedFallbackDir: usedFallback,
            message: '下載失敗 (HTTP ${response.statusCode})，請檢查網路連線。',
          );
        }

        final headerLen = response.contentLength ?? 0;
        final expectedTotal = headerLen > 0 ? headerLen : game.sizeBytes;
        final stamp = DateTime.now().microsecondsSinceEpoch;
        tempFile = File(
          p.join(
            activeDir.path,
            '_dl_${game.id}_$stamp${needsExtract ? '.zip.part' : '.part'}',
          ),
        );

        IOSink sink;
        try {
          sink = tempFile.openWrite();
        } on FileSystemException {
          // If primary dir failed unexpectedly on openWrite, switch to fallback dir immediately.
          if (!usedFallback &&
              fallbackConsoleRomDir != null &&
              fallbackConsoleRomDir.path != activeDir.path &&
              await isDirectoryWritable(fallbackConsoleRomDir)) {
            activeDir = fallbackConsoleRomDir;
            usedFallback = true;
            tempFile = File(
              p.join(
                activeDir.path,
                '_dl_${game.id}_$stamp${needsExtract ? '.zip.part' : '.part'}',
              ),
            );
            sink = tempFile.openWrite();
          } else {
            rethrow;
          }
        }

        var received = 0;
        try {
          await for (final chunk in response.stream.timeout(_requestTimeout)) {
            sink.add(chunk);
            received += chunk.length;
            final displayTotal = received > expectedTotal ? received : expectedTotal;
            if (displayTotal > 0) {
              final pct = (received / displayTotal).clamp(0.0, 1.0);
              onProgress?.call(
                needsExtract ? pct * 0.85 : pct * 0.95,
                '下載中 ${FreeGamesCatalog.formatBytes(received)} / ${FreeGamesCatalog.formatBytes(displayTotal)}',
              );
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }

        if (received == 0 || !await tempFile.exists() || await tempFile.length() == 0) {
          throw const HttpException('伺服器回傳空白檔案');
        }

        if (!needsExtract) {
          final finalFile = File(p.join(activeDir.path, game.fileName));
          final committed = await _commitTempFile(tempFile, finalFile);
          tempFile = null;
          onProgress?.call(1.0, '安裝完成');
          final fallbackHint = usedFallback ? '（自訂資料夾無權限，已自動改存 App 內建空間）' : '';
          return (
            ok: true,
            romFile: committed,
            usedFallbackDir: usedFallback,
            message: '已安裝免費遊戲：${game.title}$fallbackHint',
          );
        }

        onProgress?.call(0.9, '正在解壓縮遊戲卡帶...');
        final zipBytes = await tempFile.readAsBytes();
        if (zipBytes.length < 4 || zipBytes[0] != 0x50 || zipBytes[1] != 0x4B) {
          throw const FormatException('下載的壓縮檔格式不完整');
        }
        final archive = ZipDecoder().decodeBytes(zipBytes);
        final wanted = game.extractZipEntryExt!.toLowerCase();
        File? extracted;

        for (final item in archive) {
          if (!item.isFile) continue;
          final lower = item.name.toLowerCase();
          if (lower.endsWith(wanted) ||
              (wanted == '.sfc' && (lower.endsWith('.smc') || lower.endsWith('.sfc')))) {
            final extractTmp = File(
              p.join(activeDir.path, '_ext_${game.id}_$stamp.part'),
            );
            await extractTmp.writeAsBytes(item.content as List<int>, flush: true);
            final finalOut = File(p.join(activeDir.path, game.fileName));
            extracted = await _commitTempFile(extractTmp, finalOut);
            break;
          }
        }

        try {
          if (await tempFile.exists()) await tempFile.delete();
        } catch (_) {}
        tempFile = null;

        if (extracted == null) {
          return (
            ok: false,
            romFile: null,
            usedFallbackDir: usedFallback,
            message: '壓縮檔內找不到預期的遊戲檔案（$wanted）。',
          );
        }
        onProgress?.call(1.0, '安裝完成');
        final fallbackHint = usedFallback ? '（自訂資料夾無權限，已自動改存 App 內建空間）' : '';
        return (
          ok: true,
          romFile: extracted,
          usedFallbackDir: usedFallback,
          message: '已安裝免費遊戲：${game.title}$fallbackHint',
        );
      } catch (e) {
        lastError = e;
        if (tempFile != null) {
          try {
            if (await tempFile.exists()) await tempFile.delete();
          } catch (_) {}
        }
        if (attempt < _maxAttempts) {
          await Future<void>.delayed(Duration(milliseconds: 700 * attempt));
          continue;
        }
      } finally {
        client.close();
      }
    }

    return (
      ok: false,
      romFile: null,
      usedFallbackDir: usedFallback,
      message: '下載安裝失敗（已重試 $_maxAttempts 次）：$lastError',
    );
  }
}

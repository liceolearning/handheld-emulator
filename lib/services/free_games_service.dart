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
  /// Streams a free copyright-free game cleanly to disk (low RAM usage for 4GB devices)
  /// and extracts the target ROM/WAD if packaged inside a zip.
  Future<({bool ok, File? romFile, String message})> downloadFreeGame({
    required FreeGameSpec game,
    required Directory targetConsoleRomDir,
    void Function(double progress, String status)? onProgress,
  }) async {
    final client = http.Client();
    try {
      await targetConsoleRomDir.create(recursive: true);
      onProgress?.call(0.03, '連線下載中...');
      final req = http.Request('GET', Uri.parse(game.downloadUrl))
        ..headers['User-Agent'] = 'HandheldEmulator/2.0';
      final response = await client.send(req);

      if (response.statusCode != 200) {
        return (
          ok: false,
          romFile: null,
          message: '下載失敗 (HTTP ${response.statusCode})，請檢查網路連線。',
        );
      }

      final totalBytes = response.contentLength ?? game.sizeBytes;
      final needsExtract = game.extractZipEntryExt != null && !game.keepZipIntact;
      final tempFile = File(
        p.join(
          targetConsoleRomDir.path,
          needsExtract ? '_tmp_${game.id}.zip' : game.fileName,
        ),
      );
      final sink = tempFile.openWrite();
      var received = 0;
      try {
        await for (final chunk in response.stream) {
          sink.add(chunk);
          received += chunk.length;
          if (totalBytes > 0) {
            final pct = (received / totalBytes).clamp(0.0, 1.0);
            onProgress?.call(
              needsExtract ? pct * 0.85 : pct,
              '下載中 ${FreeGamesCatalog.formatBytes(received)} / ${FreeGamesCatalog.formatBytes(totalBytes)}',
            );
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }

      if (!needsExtract) {
        onProgress?.call(1.0, '安裝完成');
        return (ok: true, romFile: tempFile, message: '已安裝免費遊戲：${game.title}');
      }

      onProgress?.call(0.9, '正在解壓縮遊戲卡帶...');
      final zipBytes = await tempFile.readAsBytes();
      final archive = ZipDecoder().decodeBytes(zipBytes);
      final wanted = game.extractZipEntryExt!.toLowerCase();
      File? extracted;

      for (final item in archive) {
        if (!item.isFile) continue;
        final lower = item.name.toLowerCase();
        if (lower.endsWith(wanted) ||
            (wanted == '.sfc' && (lower.endsWith('.smc') || lower.endsWith('.sfc')))) {
          final out = File(p.join(targetConsoleRomDir.path, game.fileName));
          await out.writeAsBytes(item.content as List<int>, flush: true);
          extracted = out;
          break;
        }
      }

      try {
        await tempFile.delete();
      } catch (_) {}

      if (extracted == null) {
        return (ok: false, romFile: null, message: '壓縮檔內找不到預期的遊戲檔案。');
      }
      onProgress?.call(1.0, '安裝完成');
      return (ok: true, romFile: extracted, message: '已安裝免費遊戲：${game.title}');
    } catch (e) {
      return (ok: false, romFile: null, message: '下載安裝失敗：$e');
    } finally {
      client.close();
    }
  }
}

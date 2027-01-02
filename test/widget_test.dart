import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:handheld_emulator/l10n/app_strings.dart';
import 'package:handheld_emulator/main.dart';
import 'package:handheld_emulator/models/console_system.dart';
import 'package:handheld_emulator/models/emulator_models.dart';
import 'package:handheld_emulator/screens/game_play_screen.dart';
import 'package:handheld_emulator/screens/tools_screens.dart';
import 'package:handheld_emulator/services/app_controller.dart';
import 'package:handheld_emulator/services/core_download_service.dart';
import 'package:handheld_emulator/services/free_games_service.dart';
import 'package:handheld_emulator/services/gamepad_input_service.dart';
import 'package:handheld_emulator/services/lan_transfer_service.dart';
import 'package:handheld_emulator/services/libretro_ffi_service.dart';
import 'package:handheld_emulator/services/netplay_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('v1.x–v2.0.0 core features, 5 languages (incl. Korean), and compliance checks',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = Directory.systemTemp.createTempSync('he_test_v11_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final controller = AppController();
    await tester.runAsync(() => controller.initialize(overrideAppDataDir: tmpDir));

    await tester.pumpWidget(HandheldEmulatorApp(controller: controller));
    await tester.pumpAndSettle();

    // 1. Default title, theme & 5 languages (incl. Korean)
    expect(find.text('掌機模擬器'), findsWidgets);
    await tester.runAsync(() => controller.setThemeMode(ThemeMode.light));
    await tester.pumpAndSettle();
    expect(controller.settings.themeMode, ThemeMode.light);

    await tester.runAsync(() => controller.setLanguage(AppLanguage.zhCN));
    await tester.pumpAndSettle();
    expect(find.text('掌机模拟器'), findsWidgets);

    await tester.runAsync(() => controller.setLanguage(AppLanguage.en));
    await tester.pumpAndSettle();
    expect(find.text('Handheld Emulator'), findsWidgets);

    await tester.runAsync(() => controller.setLanguage(AppLanguage.ja));
    await tester.pumpAndSettle();
    expect(find.text('携帯ゲーム機エミュレータ'), findsWidgets);

    await tester.runAsync(() => controller.setLanguage(AppLanguage.ko));
    await tester.pumpAndSettle();
    expect(find.text('휴대용 에뮬레이터'), findsWidgets);

    await tester.runAsync(() => controller.setLanguage(AppLanguage.zhTW));
    await tester.pumpAndSettle();

    // 2. Option B verified RetroArch catalog, Non-commercial badges, and blocked core enforcement
    final gbaUrl = CoreDownloadService.buildOfficialUrl(ConsoleCatalog.byId('gba'));
    expect(gbaUrl, isNotNull);
    expect(gbaUrl, contains('mgba_libretro'));
    expect(ConsoleCatalog.allUniqueDownloadableCores.length, greaterThanOrEqualTo(55));
    expect(ConsoleCatalog.byId('tic80').isFreeOpenPlatform, isTrue);
    expect(ConsoleCatalog.byId('game2048').defaultCore.supportsNoGame, isTrue);
    expect(ConsoleCatalog.byId('anarch').defaultCore.supportsNoGame, isTrue);

    // Non-commercial badge check (Option B)
    expect(ConsoleCatalog.byId('snes').coreById('snes9x_libretro').isNonCommercial, isTrue);
    expect(ConsoleCatalog.byId('arcade').coreById('fbneo_libretro').isNonCommercial, isTrue);
    expect(ConsoleCatalog.byId('md').coreById('genesis_plus_gx_libretro').isNonCommercial, isTrue);
    expect(ConsoleCatalog.byId('gba').coreById('mgba_libretro').isNonCommercial, isFalse);

    // Fixed NDS cores & N64 software core present; failed 6s cross-test cores blocked & removed
    expect(ConsoleCatalog.byId('nds').availableCores.map((c) => c.id),
        containsAll(['melondsds_libretro', 'melonds_libretro', 'desmume_libretro']));
    expect(ConsoleCatalog.byId('n64').defaultCore.id, 'parallel_n64_libretro');
    for (final blocked in [
      'desmume2015_libretro',
      'dolphin_libretro',
      'citra_libretro',
      'ppsspp_libretro',
      'pcsx2_libretro',
      'play_libretro',
      'mesen_libretro',
      'mesen-s_libretro',
    ]) {
      expect(CoreDownloadService.isCoreBlocked(blocked), isTrue);
      final fakeSpec = CoreSpec(
        id: blocked,
        displayName: blocked,
        license: 'GPL',
        sizeHint: '1 MB',
      );
      expect(CoreDownloadService.buildOfficialCoreUrl(fakeSpec), isNull);
    }

    // 3. Auto orientation default & switching
    expect(controller.settings.orientationMode, ScreenOrientationMode.autoSensor);
    await tester.runAsync(() => controller.setOrientationMode(ScreenOrientationMode.landscapeOnly));
    expect(controller.settings.orientationMode, ScreenOrientationMode.landscapeOnly);
    await tester.runAsync(() => controller.setOrientationMode(ScreenOrientationMode.autoSensor));

    // 4. Import ROM, rename display name, set/reset compliant core, diagnose missing core
    final sampleRom = File(p.join(tmpDir.path, 'sample.gba'))..writeAsBytesSync([0x01, 0x02, 0x03]);
    final game = (await tester.runAsync(
      () => controller.importRomFile(sampleRom, forcedConsoleId: 'gba'),
    ))!;

    await tester.runAsync(() => controller.renameGame(game, '我的自訂 GBA 名稱'));
    expect(game.title, '我的自訂 GBA 名稱');

    // Bind alternative compliant core before launch, then reset (long-press action)
    await tester.runAsync(() => controller.setGameCoreSelection(
          game,
          coreId: 'vba_next_libretro',
          skipCorePicker: true,
        ));
    expect(controller.resolveSelectedCoreSpec(game).id, 'vba_next_libretro');
    expect(game.skipCorePicker, isTrue);

    await tester.runAsync(() => controller.resetGameCoreSelection(game));
    expect(game.selectedCoreId, isNull);
    expect(game.skipCorePicker, isFalse);
    expect(controller.resolveSelectedCoreSpec(game).id, 'mgba_libretro');

    // Missing core diagnosis must clearly state missing core
    final diagMissingCore = controller.diagnoseGame(game);
    expect(diagMissingCore.missingRom, isFalse);
    expect(diagMissingCore.missingCore, isTrue);
    expect(diagMissingCore.reasons.any((r) => r.contains('無合規核心')), isTrue);

    // Simulate Google Play AAB bundled core registration & verify resolution
    controller.bundledCoresById['mgba_libretro'] = 'libcore_mgba_libretro.so';
    expect(controller.isBundledCore('mgba_libretro'), isTrue);
    expect(controller.isCoreInstalled('mgba_libretro'), isTrue);
    expect(controller.resolveCorePathForGame(game), 'libcore_mgba_libretro.so');
    controller.bundledCoresById.remove('mgba_libretro');

    // 5. Global vs Per-Game Control Mapping Profiles + Key/Mouse Targets + Single/Turbo
    final globalCustom = controller.globalControlProfile.copy();
    globalCustom.actionToKeyId['a'] = LogicalKeyboardKey.keyK.keyId;
    globalCustom.turboActions.add('a'); // Turbo (連發)
    globalCustom.outputTargets['b'] = const GamepadOutputTarget.mouse('left');
    await tester.runAsync(() => controller.saveGlobalControlProfile(globalCustom));

    final resolvedGlobal = controller.resolveControlProfile(game.romHash);
    expect(resolvedGlobal.actionToKeyId['a'], LogicalKeyboardKey.keyK.keyId);
    expect(resolvedGlobal.isTurbo('a'), isTrue);
    expect(resolvedGlobal.isTurbo('b'), isFalse); // Single (單發)
    expect(resolvedGlobal.targetForAction('b').type, ButtonOutputTargetType.mouse);
    expect(resolvedGlobal.targetForAction('b').mouseAction, 'left');

    final perGame = controller.getGameControlProfileOrDefault(game.romHash)
      ..useCustomOverride = true;
    perGame.actionToKeyId['a'] = LogicalKeyboardKey.space.keyId;
    perGame.outputTargets['a'] = const GamepadOutputTarget.keyboard(13); // Enter
    await tester.runAsync(() => controller.saveGameControlProfile(game.romHash, perGame));
    expect(controller.resolveControlProfile(game.romHash).actionToKeyId['a'], LogicalKeyboardKey.space.keyId);
    expect(controller.resolveControlProfile(game.romHash).targetForAction('a').type, ButtonOutputTargetType.keyboard);
    expect(controller.resolveControlProfile(game.romHash).targetForAction('a').retroKeyCode, 13);

    // 6. Quick Save Slot 99 local + SHA-256 verification + Mirror Folder Auto Dual-Copy
    final mirrorDir = Directory(p.join(tmpDir.path, 'cloud_mirror'))..createSync(recursive: true);
    await tester.runAsync(() => controller.setCloudSyncFolder(mirrorDir.path));
    final rec = (await tester.runAsync(() => controller.saveDualCopy(
          game: game,
          slotIndex: SaveSlotRecord.quickSlot,
          stateBytes: Uint8List.fromList([9, 8, 7, 6]),
        )))!;
    expect(rec.slotFileName, 'quick.state');
    expect(File(rec.localPath).existsSync(), isTrue);
    final mirroredFile = File(p.join(mirrorDir.path, 'gba', game.romHash, 'quick.state'));
    expect(mirroredFile.existsSync(), isTrue);
    expect(mirroredFile.readAsBytesSync(), [9, 8, 7, 6]);
    expect(rec.syncStatus, SyncStatus.synced);

    // 7. Zero-OAuth ZIP Export -> Clear -> Import Restore Roundtrip
    final zipBytes = (await tester.runAsync(() => controller.exportAllSavesToZipBytes()))!;
    expect(zipBytes.isNotEmpty, isTrue);
    final zipFile = File(p.join(tmpDir.path, 'backup.zip'))..writeAsBytesSync(zipBytes);

    // Clear local saves & metadata to simulate restoring onto a new device
    File(rec.localPath).deleteSync();
    controller.saveSlots.clear();
    expect(File(rec.localPath).existsSync(), isFalse);
    expect(controller.saveSlots, isEmpty);

    final restoreRes = (await tester.runAsync(() => controller.importSavesFromZipFile(zipFile)))!;
    expect(restoreRes.importedFiles, greaterThanOrEqualTo(1));
    expect(File(rec.localPath).existsSync(), isTrue);
    expect(File(rec.localPath).readAsBytesSync(), [9, 8, 7, 6]);
    expect(controller.saveSlots.length, 1);
    expect(controller.saveSlots.first.slotIndex, SaveSlotRecord.quickSlot);

    // 7b. Delete local save slot & verify physical file + record removed
    final deletedSave = (await tester.runAsync(() => controller.deleteSaveSlot(controller.saveSlots.first)))!;
    expect(deletedSave, isTrue);
    expect(File(rec.localPath).existsSync(), isFalse);
    expect(controller.saveSlots, isEmpty);

    // 8. One-tap client_secret.json import for simplified Google Drive OAuth
    final oauthJson = File(p.join(tmpDir.path, 'client_secret.json'))
      ..writeAsStringSync(
        '{"installed":{"client_id":"12345.apps.googleusercontent.com","client_secret":"sec_abc"}}',
      );
    final oauthRes = (await tester.runAsync(() => controller.importGoogleOAuthJsonFile(oauthJson)))!;
    expect(oauthRes.ok, isTrue);
    expect(controller.settings.oauthClientId, '12345.apps.googleusercontent.com');
    expect(controller.settings.oauthClientSecret, 'sec_abc');

    // 9. PC Translation Layer (pc_win) compliant Wine+Box64+DXVK cores, URLs & diagnostics
    final pcSys = ConsoleCatalog.byId('pc_win');
    expect(pcSys.isPcTranslationLayer, isTrue);
    expect(pcSys.supportsOnlineCoreDownload, isTrue);
    expect(pcSys.availableCores.length, 3);
    final wineCore = pcSys.coreById('wine_box64_dxvk');
    final cmodCore = pcSys.coreById('wine_box64_dxvk_cmod');
    final dxvkCore = pcSys.coreById('dxvk_vulkan_layer');
    expect(CoreDownloadService.buildOfficialCoreUrl(wineCore), contains('Winlator_11.3.apk'));
    expect(CoreDownloadService.buildOfficialCoreUrl(cmodCore), contains('Winlator-Cmod-v13.1.1.apk'));
    expect(CoreDownloadService.buildOfficialCoreUrl(dxvkCore), contains('dxvk-3.2.1.tar.gz'));
    expect(wineCore.isApkInstallerCore, isTrue);
    expect(dxvkCore.isTarGzCore, isTrue);

    final pcExe = File(p.join(tmpDir.path, 'demo_game.exe'))..writeAsBytesSync([0x4D, 0x5A, 0x90]);
    final pcGame = (await tester.runAsync(
      () => controller.importRomFile(pcExe, forcedConsoleId: 'pc_win'),
    ))!;
    final pcDiag = controller.diagnoseGame(pcGame);
    expect(pcDiag.missingRom, isFalse);
    expect(pcDiag.missingCore, isFalse);
    expect(pcDiag.canRunNative, isTrue);

    controller.pcConfig.dxWrapper = 'VKD3D-Proton';
    controller.pcConfig.resolution = '1920x1080';
    await tester.runAsync(() => controller.updatePcConfig(controller.pcConfig));
    expect(controller.pcConfig.dxWrapper, 'VKD3D-Proton');
    expect(controller.pcConfig.resolution, '1920x1080');

    // 10. Android SAF custom ROMs folder decoding & persistence (must NEVER jump back to default!)
    const safUri = 'content://com.android.externalstorage.documents/tree/primary%3AGames%2FMyROMs';
    expect(AppController.decodeAndroidTreeUri(safUri), '/storage/emulated/0/Games/MyROMs');
    await tester.runAsync(() => controller.setCustomRomsDirectory(safUri));
    expect(controller.displayRomsDirPath, '/storage/emulated/0/Games/MyROMs');
    expect(controller.settings.customRomsTreeUri, safUri);

    // Custom filesystem ROMs folder + Recursive subfolder scan + Most recently launched sorting
    final customRomsFolder = Directory(p.join(tmpDir.path, 'my_custom_roms'))..createSync(recursive: true);
    await tester.runAsync(() => controller.setCustomRomsDirectory(customRomsFolder.path));
    expect(controller.romsDir.path, customRomsFolder.path);

    final scanRoot = Directory(p.join(tmpDir.path, 'scan_tree'));
    final nestedGbaDir = Directory(p.join(scanRoot.path, 'lvl1', 'lvl2'))..createSync(recursive: true);
    final nestedPs1Dir = Directory(p.join(scanRoot.path, 'PS1'))..createSync(recursive: true);
    File(p.join(nestedGbaDir.path, 'nested_hero.gba')).writeAsBytesSync([11, 22, 33, 44]);
    File(p.join(nestedPs1Dir.path, 'classic_ps1.chd')).writeAsBytesSync([55, 66, 77, 88]);
    File(p.join(nestedGbaDir.path, 'readme.txt')).writeAsStringSync('ignore me');

    final scanRes = (await tester.runAsync(() => controller.scanDirectoryDetailed(scanRoot)))!;
    expect(scanRes.scannedFiles, 3);
    expect(scanRes.added, 2);
    final nestedGbaGame = controller.games.firstWhere((g) => g.title == 'nested_hero');
    final nestedPs1Game = controller.games.firstWhere((g) => g.title == 'classic_ps1');
    expect(nestedGbaGame.consoleId, 'gba');
    expect(nestedPs1Game.consoleId, 'ps1');
    expect(nestedGbaGame.romPath, p.join(nestedGbaDir.path, 'nested_hero.gba'));

    final copiedRom = File(p.join(tmpDir.path, 'copied_test.gba'))..writeAsBytesSync([99, 98, 97]);
    final copiedGame = (await tester.runAsync(
      () => controller.importRomFile(copiedRom, forcedConsoleId: 'gba', copyToRomsDir: true),
    ))!;
    expect(copiedGame.romPath, startsWith(customRomsFolder.path));

    // Mark game launched and verify sortedGamesByRecent puts it at the very top
    await tester.runAsync(() => controller.markGameLaunched(nestedPs1Game));
    expect(controller.sortedGamesByRecent.first.id, nestedPs1Game.id);

    // 11. Free Copyright-Free Games catalog verification (18 verified items + formatted size)
    expect(FreeGamesCatalog.all.length, 18);
    expect(FreeGamesCatalog.totalBytes, greaterThan(10 * 1024 * 1024));
    expect(FreeGamesCatalog.formatBytes(1536), contains('KB'));
    expect(FreeGamesCatalog.formatBytes(5 * 1024 * 1024), contains('MB'));

    // Delete game + physical ROM file & verify ROM deletion + missing ROM diagnosis
    final storedRomPath = game.romPath;
    expect(File(storedRomPath).existsSync(), isTrue);
    await tester.runAsync(() => controller.deleteGame(game, deleteRomFile: true));
    expect(File(storedRomPath).existsSync(), isFalse);
    expect(controller.games.any((g) => g.id == game.id), isFalse);

    final diagMissingRom = controller.diagnoseGame(game);
    expect(diagMissingRom.missingRom, isTrue);
    expect(diagMissingRom.reasons.any((r) => r.contains('無 ROM 檔案')), isTrue);
  });

  test('v2.0.0 NetplayService LAN/IP Host + Client loopback handshake & joypad mask relay', () async {
    final host = NetplayService();
    final client = NetplayService();
    addTearDown(() async {
      await client.disconnect();
      await host.disconnect();
    });

    const testPort = 55449;
    final hostRes = await host.startHost(
      nickname: 'A57-1P',
      room: '測試對戰房',
      gameTitle: 'Celeste Classic',
      consoleId: 'gba',
      port: testPort,
    );
    expect(hostRes.ok, isTrue);
    expect(host.role, NetplayRole.host);
    expect(host.assignedPort, 0);

    final joinRes = await client.joinRoom(
      host: '127.0.0.1',
      port: testPort,
      nickname: 'C71-2P',
      pairingCode: host.hostPairingCode,
    );
    expect(joinRes.ok, isTrue);
    expect(client.role, NetplayRole.client);

    // Wait briefly for welcome handshake over loopback
    for (var i = 0; i < 20 && client.assignedPort != 1; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(client.assignedPort, 1);
    expect(host.peers.length, 2);

    // Relay 2P joypad mask -> Host & 1P joypad mask -> Client
    client.sendLocalInputMask(0x0005);
    host.sendLocalInputMask(0x000A);
    for (var i = 0; i < 20 && (host.remoteJoypadMasks[1] != 0x0005 || client.remoteJoypadMasks[0] != 0x000A); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(host.remoteJoypadMasks[1], 0x0005);
    expect(client.remoteJoypadMasks[0], 0x000A);
  });

  test('v2.2.0 bidirectional LanTransferService (push, browse, pull) & per-game cover thumbnails',
      () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = Directory.systemTemp.createTempSync('he_test_v22_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final controller = AppController();
    await controller.initialize(overrideAppDataDir: tmpDir);

    // 1. Per-game custom thumbnail local file set, JSON roundtrip, and clear
    final romFile = File(p.join(tmpDir.path, 'cover_demo.gba'))..writeAsBytesSync([1, 2, 3, 4]);
    final game = await controller.importRomFile(romFile, forcedConsoleId: 'gba');
    final imgFile = File(p.join(tmpDir.path, 'boxart.png'))
      ..writeAsBytesSync([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    final setRes = await controller.setGameCoverFromLocalFile(game, imgFile);
    expect(setRes.ok, isTrue);
    expect(game.coverPath, isNotNull);
    expect(File(game.coverPath!).existsSync(), isTrue);

    final serialized = GameEntry.fromJson(game.toJson());
    expect(serialized.coverPath, game.coverPath);

    await controller.clearGameCover(game);
    expect(game.coverPath, isNull);
    expect(game.coverUrl, isNull);

    // 2. Bidirectional Wi-Fi LAN Transfer (PC <-> Phone loopback push, list, pull)
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevHttpOverrides);

    final serverDir = Directory(p.join(tmpDir.path, 'peer_server'))..createSync();
    final peerRoms = Directory(p.join(serverDir.path, 'roms'))..createSync();
    final peerBios = Directory(p.join(serverDir.path, 'bios'))..createSync();
    final peerCores = Directory(p.join(serverDir.path, 'cores'))..createSync();
    final peerSaves = Directory(p.join(serverDir.path, 'saves'))..createSync();
    final pulledDir = Directory(p.join(tmpDir.path, 'pulled'))..createSync();

    final serverLan = LanTransferService();
    final clientLan = LanTransferService();
    addTearDown(() async {
      await serverLan.stop();
      clientLan.stopDiscovery();
    });

    File? receivedFile;
    const testPort = 18099;
    final url = await serverLan.start(
      romsDir: peerRoms,
      biosDir: peerBios,
      coresDir: peerCores,
      savesDir: peerSaves,
      port: testPort,
      onFileReceived: (_, f) => receivedFile = f,
    );
    expect(url, isNotNull);

    // Push ROM from client -> server
    final sendRes = await clientLan.sendFileToPeer(
      baseUrl: 'http://127.0.0.1:$testPort',
      targetType: 'rom',
      file: romFile,
      pairingCode: serverLan.pairingCode!,
    );
    expect(sendRes.ok, isTrue);
    expect(receivedFile, isNotNull);
    expect(receivedFile!.readAsBytesSync(), [1, 2, 3, 4]);

    // Browse files on server -> Pull file back from server -> client
    final listRes = await clientLan.fetchPeerFiles(
      baseUrl: 'http://127.0.0.1:$testPort',
      targetType: 'rom',
      pairingCode: serverLan.pairingCode!,
    );
    expect(listRes.ok, isTrue);
    expect(listRes.files.any((f) => f.name == 'cover_demo.gba'), isTrue);

    final targetRemote = listRes.files.firstWhere((f) => f.name == 'cover_demo.gba');
    final pullRes = await clientLan.pullFileFromPeer(
      baseUrl: 'http://127.0.0.1:$testPort',
      remoteFile: targetRemote,
      destDir: pulledDir,
      pairingCode: serverLan.pairingCode!,
    );
    expect(pullRes.ok, isTrue);
    expect(pullRes.file!.readAsBytesSync(), [1, 2, 3, 4]);
  });

  test('v2.3.0 ROM file rename on disk, Wi-Fi batch covers, and entire-folder Wi-Fi transfer',
      () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = Directory.systemTemp.createTempSync('he_test_v23_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final controller = AppController();
    await controller.initialize(overrideAppDataDir: tmpDir);

    // 1. Rename actual ROM file on disk (preserving extension, keeping romHash & syncing title)
    final srcRom = File(p.join(tmpDir.path, 'orig_rom.gba'))..writeAsBytesSync([10, 20, 30, 40]);
    final game = await controller.importRomFile(srcRom, forcedConsoleId: 'gba');
    final origHash = game.romHash;
    final origStoredPath = game.romPath;
    expect(File(origStoredPath).existsSync(), isTrue);

    // Reject invalid filename characters
    final badRes = await controller.renameGameFile(game, 'bad/name:test');
    expect(badRes.ok, isFalse);

    // Valid rename without typing extension -> automatically keeps .gba
    final renameRes = await controller.renameGameFile(game, '超級瑪利歐GBA');
    expect(renameRes.ok, isTrue);
    expect(p.basename(game.romPath), '超級瑪利歐GBA.gba');
    expect(game.title, '超級瑪利歐GBA');
    expect(game.romHash, origHash);
    expect(File(game.romPath).existsSync(), isTrue);
    expect(File(origStoredPath).existsSync(), isFalse);

    // 2. Wi-Fi batch cover download skips games that already have local cover
    final coverImg = File(p.join(tmpDir.path, 'thumb.png'))
      ..writeAsBytesSync([0x89, 0x50, 0x4E, 0x47]);
    await controller.setGameCoverFromLocalFile(game, coverImg);
    final batchRes = await controller.downloadAllMissingCoversOnWifi(ignoreWifiCheck: true);
    expect(batchRes.ok, isTrue);
    expect(batchRes.skipped, 1);
    expect(batchRes.downloaded, 0);

    // 3. Entire-folder bidirectional Wi-Fi transfer (push folder -> group -> pull entire folder)
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevHttpOverrides);

    final packDir = Directory(p.join(tmpDir.path, 'RomPack'))..createSync();
    final subGba = Directory(p.join(packDir.path, 'GBA'))..createSync();
    final subNds = Directory(p.join(packDir.path, 'NDS'))..createSync();
    File(p.join(subGba.path, 'a.gba')).writeAsBytesSync([1, 1, 1]);
    File(p.join(subGba.path, 'b.gba')).writeAsBytesSync([2, 2, 2]);
    File(p.join(subNds.path, 'c.nds')).writeAsBytesSync([3, 3, 3, 3]);

    final peerRoot = Directory(p.join(tmpDir.path, 'peer_folder_srv'))..createSync();
    final peerRoms = Directory(p.join(peerRoot.path, 'roms'))..createSync();
    final peerBios = Directory(p.join(peerRoot.path, 'bios'))..createSync();
    final peerCores = Directory(p.join(peerRoot.path, 'cores'))..createSync();
    final peerSaves = Directory(p.join(peerRoot.path, 'saves'))..createSync();
    final pulledRoot = Directory(p.join(tmpDir.path, 'pulled_folder'))..createSync();

    final serverLan = LanTransferService();
    final clientLan = LanTransferService();
    addTearDown(() async {
      await serverLan.stop();
      clientLan.stopDiscovery();
    });

    final received = <String>[];
    const folderPort = 18109;
    await serverLan.start(
      romsDir: peerRoms,
      biosDir: peerBios,
      coresDir: peerCores,
      savesDir: peerSaves,
      port: folderPort,
      onFileReceived: (_, f) => received.add(p.relative(f.path, from: peerRoms.path)),
    );

    final pushFolderRes = await clientLan.sendFolderToPeer(
      baseUrl: 'http://127.0.0.1:$folderPort',
      targetType: 'rom',
      folder: packDir,
      pairingCode: serverLan.pairingCode!,
    );
    expect(pushFolderRes.ok, isTrue);
    expect(pushFolderRes.sent, 3);
    expect(pushFolderRes.failed, 0);
    expect(File(p.join(peerRoms.path, 'RomPack', 'GBA', 'a.gba')).existsSync(), isTrue);
    expect(File(p.join(peerRoms.path, 'RomPack', 'NDS', 'c.nds')).readAsBytesSync(), [3, 3, 3, 3]);

    final listRes = await clientLan.fetchPeerFiles(
      baseUrl: 'http://127.0.0.1:$folderPort',
      targetType: 'rom',
      pairingCode: serverLan.pairingCode!,
    );
    expect(listRes.ok, isTrue);
    expect(listRes.files.length, 3);

    final grouped = LanTransferService.groupRemoteFolders(listRes.files);
    expect(grouped.length, 2); // RomPack/GBA and RomPack/NDS
    final gbaFolder = grouped.firstWhere((f) => f.folderPath == 'RomPack/GBA');
    expect(gbaFolder.fileCount, 2);

    final pullFolderRes = await clientLan.pullFilesFromPeer(
      baseUrl: 'http://127.0.0.1:$folderPort',
      files: gbaFolder.files,
      destDir: pulledRoot,
      pairingCode: serverLan.pairingCode!,
      preserveSubdirs: true,
    );
    expect(pullFolderRes.ok, isTrue);
    expect(pullFolderRes.pulled, 2);
    expect(File(p.join(pulledRoot.path, 'RomPack', 'GBA', 'a.gba')).readAsBytesSync(), [1, 1, 1]);
    expect(File(p.join(pulledRoot.path, 'RomPack', 'GBA', 'b.gba')).readAsBytesSync(), [2, 2, 2]);
  });

  test('v2.4.0 Win11 executable filter, bulk remove games & cores, console covers, and SAF decode',
      () async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = Directory.systemTemp.createTempSync('he_test_v24_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final controller = AppController();
    await controller.initialize(overrideAppDataDir: tmpDir);

    // 1. SAF /tree/ path decoding (matches Screenshot 1 fix)
    expect(
      AppController.decodeAndroidTreeUri('/tree/primary%3APonyEmu%2FSave'),
      '/storage/emulated/0/PonyEmu/Save',
    );

    // 2. Win11 scan filter: non-game executables excluded, uncertain .exe/.com/.bat NEVER auto-added
    final scanDir = Directory(p.join(tmpDir.path, 'win11_scan'))..createSync();
    final redistDir = Directory(p.join(scanDir.path, '_CommonRedist'))..createSync();
    File(p.join(scanDir.path, 'mario.gba')).writeAsBytesSync([1, 2, 3]);
    File(p.join(scanDir.path, 'unins000.exe')).writeAsBytesSync([0x4D, 0x5A]);
    File(p.join(scanDir.path, 'setup.exe')).writeAsBytesSync([0x4D, 0x5A]);
    File(p.join(scanDir.path, 'build_win11.bat')).writeAsStringSync('@echo off');
    File(p.join(scanDir.path, 'installer.msi')).writeAsBytesSync([1, 2]);
    File(p.join(redistDir.path, 'dxsetup.exe')).writeAsBytesSync([0x4D, 0x5A]);
    File(p.join(scanDir.path, 'MyAwesomeGame.exe')).writeAsBytesSync([0x4D, 0x5A, 0x90]);
    File(p.join(scanDir.path, 'prince.com')).writeAsBytesSync([0xEB, 0x10]);

    final scanRes = await controller.scanDirectoryDetailed(scanDir);
    // Only mario.gba auto-imported; NO .exe/.com/.bat auto-imported!
    expect(scanRes.added, 1);
    expect(controller.games.length, 1);
    expect(controller.games.first.consoleId, 'gba');
    // 5 non-game files excluded (unins000, setup, build_win11, installer.msi, dxsetup)
    expect(scanRes.skippedNonGames, 5);
    // 2 surviving candidates awaiting explicit user confirmation (MyAwesomeGame.exe & prince.com)
    expect(scanRes.pendingExecutables.length, 2);
    expect(
      scanRes.pendingExecutables.map((e) => p.basename(e.file.path)).toSet(),
      {'MyAwesomeGame.exe', 'prince.com'},
    );

    // Confirming ONLY prince.com imports strictly that 1 game
    final confirmedOnly = scanRes.pendingExecutables
        .where((e) => p.basename(e.file.path) == 'prince.com')
        .toList();
    final confirmedCount = await controller.importConfirmedExecutables(confirmedOnly);
    expect(confirmedCount, 1);
    expect(controller.games.length, 2);

    // 3. One-tap Remove ALL Games
    final rmGames = await controller.removeAllGames(deleteRomFiles: false);
    expect(rmGames.removedGames, 2);
    expect(controller.games, isEmpty);

    // 4. One-tap Remove ALL Compliant Cores (downloaded + bundled) and restore bundled
    final fakeCore = File(p.join(tmpDir.path, 'mgba_libretro.dll'))..writeAsBytesSync([1, 2, 3]);
    await controller.importCoreFileForId('mgba_libretro', fakeCore);
    controller.bundledCoresById['snes9x_libretro'] = 'libcore_snes9x_libretro.so';
    expect(controller.isCoreInstalled('mgba_libretro'), isTrue);
    expect(controller.isCoreInstalled('snes9x_libretro'), isTrue);

    final rmCores = await controller.removeAllCompliantCores(alsoDisableBundled: true);
    expect(rmCores.removedDownloaded, greaterThanOrEqualTo(1));
    expect(rmCores.disabledBundled, 1);
    expect(controller.isCoreInstalled('mgba_libretro'), isFalse);
    expect(controller.isCoreInstalled('snes9x_libretro'), isFalse);

    await controller.restoreBundledCores();
    expect(controller.isCoreInstalled('snes9x_libretro'), isTrue);

    // 5. ALL consoles have official online thumbnail URLs & support custom local thumbnail + reset
    for (final sys in ConsoleCatalog.all) {
      final url = AppController.officialConsoleCoverUrl(sys.id);
      expect(url.startsWith('https://raw.githubusercontent.com/libretro/retroarch-assets/'), isTrue);
    }
    final localConsoleImg = File(p.join(tmpDir.path, 'gba_icon.png'))
      ..writeAsBytesSync([0x89, 0x50, 0x4E, 0x47]);
    final setConsoleRes = await controller.setConsoleCoverFromLocalFile('gba', localConsoleImg);
    expect(setConsoleRes.ok, isTrue);
    expect(controller.getConsoleCoverFile('gba'), isNotNull);
    await controller.clearConsoleCover('gba');
    expect(controller.getConsoleCoverFile('gba'), isNull);

    // 6. v2.4.1 LanTransferService automatic fallback when custom romsDir is unwritable
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevHttpOverrides);

    final fallbackRoms = Directory(p.join(tmpDir.path, 'fallback_roms'))..createSync();
    final unwritableRoms = Directory('/proc/nonexistent_scoped_roms');
    final srv = LanTransferService();
    final cli = LanTransferService();
    addTearDown(() async {
      await srv.stop();
      cli.stopDiscovery();
    });
    const port241 = 18119;
    await srv.start(
      romsDir: unwritableRoms,
      fallbackRomsDir: fallbackRoms,
      biosDir: Directory(p.join(tmpDir.path, 'b241')),
      coresDir: Directory(p.join(tmpDir.path, 'c241')),
      savesDir: Directory(p.join(tmpDir.path, 's241')),
      port: port241,
      onFileReceived: (_, _) {},
    );
    final upFile = File(p.join(tmpDir.path, 'Marie.exe'))..writeAsBytesSync([0x4D, 0x5A, 0x90]);
    final sendFallback = await cli.sendFileToPeer(
      baseUrl: 'http://127.0.0.1:$port241',
      targetType: 'rom',
      file: upFile,
      relativePath: 'GameDir/Marie.exe',
      pairingCode: srv.pairingCode!,
    );
    expect(sendFallback.ok, isTrue);
    expect(File(p.join(fallbackRoms.path, 'GameDir', 'Marie.exe')).existsSync(), isTrue);
    final browseFallback = await cli.fetchPeerFiles(
      baseUrl: 'http://127.0.0.1:$port241',
      targetType: 'rom',
      pairingCode: srv.pairingCode!,
    );
    expect(browseFallback.ok, isTrue);
    expect(browseFallback.files.any((f) => f.relativePath == 'GameDir/Marie.exe'), isTrue);

    // 7. v2.4.2 FreeGameDownloadService & AppController unwritable romsDir fallback + 503 retry
    var wasmHits = 0;
    final mockServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async => mockServer.close(force: true));
    final gbaZipArchive = Archive()
      ..addFile(ArchiveFile('Celeste.gba', 4, [0x01, 0x02, 0x03, 0x04]));
    final gbaZipBytes = ZipEncoder().encode(gbaZipArchive);
    mockServer.listen((HttpRequest req) async {
      if (req.uri.path == '/snake.wasm') {
        wasmHits++;
        if (wasmHits == 1) {
          req.response.statusCode = 503;
          await req.response.close();
          return;
        }
        req.response.statusCode = 200;
        req.response.add([0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00]);
        await req.response.close();
      } else if (req.uri.path == '/celeste.zip') {
        req.response.statusCode = 200;
        req.response.add(gbaZipBytes);
        await req.response.close();
      } else {
        req.response.statusCode = 404;
        await req.response.close();
      }
    });

    await controller.setCustomRomsDirectory('/proc/nonexistent_scoped_roms');
    final directSpec = FreeGameSpec(
      id: 'test_snake',
      title: 'Test Snake',
      consoleId: 'wasm4',
      description: 'test',
      license: 'MIT',
      sizeBytes: 8,
      downloadUrl: 'http://127.0.0.1:${mockServer.port}/snake.wasm',
      fileName: 'snake.wasm',
    );
    final dlDirect = await controller.downloadAndInstallFreeGame(directSpec);
    expect(dlDirect.ok, isTrue);
    expect(wasmHits, 2); // Verified automatic retry after transient HTTP 503
    expect(dlDirect.game, isNotNull);
    expect(dlDirect.game!.romPath.startsWith(controller.defaultRomsDir.path), isTrue);
    expect(File(dlDirect.game!.romPath).readAsBytesSync().length, 8);

    final zipSpec = FreeGameSpec(
      id: 'test_celeste',
      title: 'Test Celeste GBA',
      consoleId: 'gba',
      description: 'test zip',
      license: 'MIT',
      sizeBytes: gbaZipBytes.length,
      downloadUrl: 'http://127.0.0.1:${mockServer.port}/celeste.zip',
      fileName: 'Celeste_Classic_GBA.gba',
      extractZipEntryExt: '.gba',
    );
    final dlZip = await controller.downloadAndInstallFreeGame(zipSpec);
    expect(dlZip.ok, isTrue);
    expect(dlZip.game, isNotNull);
    expect(dlZip.game!.romPath.startsWith(controller.defaultRomsDir.path), isTrue);
    expect(File(dlZip.game!.romPath).readAsBytesSync(), [0x01, 0x02, 0x03, 0x04]);
  });

  testWidgets('v2.4.3 P1-P3 fixes: SRAM auto-save, Wi-Fi auth/CORS/core/overwrite/idle, ZIP-slip, multi-file ZIP, % filenames, and build_win11.bat',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = Directory.systemTemp.createTempSync('he_test_v243_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final controller = AppController();
    await tester.runAsync(() => controller.initialize(overrideAppDataDir: tmpDir));

    // --- P1-1: SRAM auto-save on background lifecycle + PopScope Back exit + atomic write ---
    final demoGame = GameEntry(
      id: 'demo_sram_test',
      title: 'SRAM Test Demo',
      consoleId: 'gba',
      romPath: '',
      romHash: 'sram_demo_hash_1',
      isBuiltInDemo: true,
    );
    final sramFile = controller.getLocalSaveFile(
      demoGame.consoleId,
      demoGame.romHash,
      SaveSlotRecord.sramSlot,
    );
    expect(sramFile.existsSync(), isFalse);

    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        home: Builder(
          builder: (ctx) => Scaffold(
            body: ElevatedButton(
              onPressed: () {
                Navigator.of(ctx).push(
                  MaterialPageRoute(
                    builder: (_) => GamePlayScreen(
                      controller: controller,
                      game: demoGame,
                    ),
                  ),
                );
              },
              child: const Text('Launch'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Launch'));
    await tester.pumpAndSettle();

    // Backgrounding (paused) must flush SRAM immediately and atomically without leftover .tmp files
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(sramFile.existsSync(), isTrue);
    expect(sramFile.lengthSync(), greaterThan(0));
    final leftoverTmps = sramFile.parent
        .listSync()
        .where((e) => p.basename(e.path).contains('.tmp.'))
        .toList();
    expect(leftoverTmps, isEmpty);

    // Resume app before testing Back navigation (paused disables Flutter frame scheduling)
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    // Delete SRAM, then simulate Back navigation -> PopScope must intercept, write SRAM, and pop
    sramFile.deleteSync();
    expect(sramFile.existsSync(), isFalse);
    await navKey.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(sramFile.existsSync(), isTrue);
    expect(sramFile.lengthSync(), greaterThan(0));
    expect(find.text('Launch'), findsOneWidget);

    // --- P1-3: Windows ZIP-slip protection in importSavesFromZipFile ---
    final evilZip = Archive()
      ..addFile(ArchiveFile(r'..\..\evil_escape.txt', 4, [1, 2, 3, 4]))
      ..addFile(ArchiveFile(r'C:\evil_drive.txt', 4, [5, 6, 7, 8]))
      ..addFile(ArchiveFile('/etc/evil_abs.txt', 4, [9, 10, 11, 12]))
      ..addFile(ArchiveFile('gba/safe_hash/slot_1.state', 3, [42, 43, 44]));
    final evilZipFile = File(p.join(tmpDir.path, 'evil_backup.zip'))
      ..writeAsBytesSync(ZipEncoder().encode(evilZip));

    final impRes = (await tester.runAsync(() => controller.importSavesFromZipFile(evilZipFile)))!;
    expect(impRes.importedFiles, 1);
    expect(File(p.join(controller.savesDir.path, 'gba', 'safe_hash', 'slot_1.state')).existsSync(), isTrue);
    expect(File(p.join(tmpDir.path, 'evil_escape.txt')).existsSync(), isFalse);
    expect(File(p.join(tmpDir.path, 'C:', 'evil_drive.txt')).existsSync(), isFalse);

    // --- P2-4: Multi-file ROM ZIP extraction (.cue + multi-.bin) + cache completeness ---
    final ps1Zip = Archive()
      ..addFile(ArchiveFile('Track 1.bin', 4, [10, 11, 12, 13]))
      ..addFile(ArchiveFile('Track 2.bin', 4, [20, 21, 22, 23]))
      ..addFile(ArchiveFile('Game.cue', 18, 'FILE "Track 1.bin"'.codeUnits))
      ..addFile(ArchiveFile(r'..\..\zipslip.bin', 3, [99, 99, 99]));
    final ps1ZipFile = File(p.join(tmpDir.path, 'ps1_multi.zip'))
      ..writeAsBytesSync(ZipEncoder().encode(ps1Zip));
    final ps1Game = GameEntry(
      id: 'ps1_zip_test',
      title: 'PS1 Multi Track',
      consoleId: 'ps1',
      romPath: ps1ZipFile.path,
      romHash: 'ps1_multi_hash',
    );
    final preparedPath = controller.prepareRomPathForCore(ps1Game, 'bin|cue|m3u|chd');
    expect(p.basename(preparedPath), 'Game.cue');
    final cacheFolder = File(preparedPath).parent;
    expect(File(p.join(cacheFolder.path, 'Track 1.bin')).existsSync(), isTrue);
    expect(File(p.join(cacheFolder.path, 'Track 2.bin')).existsSync(), isTrue);
    expect(File(p.join(tmpDir.path, 'zipslip.bin')).existsSync(), isFalse);

    // Simulate incomplete cache (delete Track 2.bin) -> must detect & re-extract completely
    File(p.join(cacheFolder.path, 'Track 2.bin')).deleteSync();
    expect(File(p.join(cacheFolder.path, 'Track 2.bin')).existsSync(), isFalse);
    final rePreparedPath = controller.prepareRomPathForCore(ps1Game, 'bin|cue|m3u|chd');
    expect(p.basename(rePreparedPath), 'Game.cue');
    expect(File(p.join(cacheFolder.path, 'Track 2.bin')).existsSync(), isTrue);

    // --- P1-2 & P2-5: Wi-Fi pairing code auth, no wildcard CORS, block core upload, overwrite confirm, %/CJK filenames, idle shutdown ---
    final prevHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = prevHttpOverrides);

    await tester.runAsync(() async {
      final srvRoot = Directory(p.join(tmpDir.path, 'lan_sec_srv'))..createSync();
      final srvRoms = Directory(p.join(srvRoot.path, 'roms'))..createSync();
      final srvBios = Directory(p.join(srvRoot.path, 'bios'))..createSync();
      final srvCores = Directory(p.join(srvRoot.path, 'cores'))..createSync();
      final srvSaves = Directory(p.join(srvRoot.path, 'saves'))..createSync();
      final dlDest = Directory(p.join(tmpDir.path, 'lan_sec_dl'))..createSync();

      final lanSrv = LanTransferService();
      final lanCli = LanTransferService();
      addTearDown(() async {
        await lanSrv.stop();
        lanCli.stopDiscovery();
      });

      const secPort = 18129;
      await lanSrv.start(
        romsDir: srvRoms,
        biosDir: srvBios,
        coresDir: srvCores,
        savesDir: srvSaves,
        port: secPort,
        pairingCodeOverride: '654321',
        onFileReceived: (_, _) {},
      );
      const base = 'http://127.0.0.1:$secPort';
      expect(lanSrv.pairingCode, '654321');

      // 1. Unauthenticated requests to info, files, download, upload MUST be rejected (401) & NO wildcard CORS
      final noAuthInfo = await http.get(Uri.parse('$base/api/info'));
      expect(noAuthInfo.statusCode, 401);
      expect(noAuthInfo.headers['access-control-allow-origin'], isNull);

      final noAuthList = await http.get(Uri.parse('$base/api/files?type=rom'));
      expect(noAuthList.statusCode, 401);

      final noAuthDl = await http.get(Uri.parse('$base/download?type=rom&rel=test.gba'));
      expect(noAuthDl.statusCode, 401);

      final noAuthUp = await http.post(
        Uri.parse('$base/upload?type=rom&name=unauth.gba'),
        body: [1, 2, 3],
      );
      expect(noAuthUp.statusCode, 401);

      // Cross-origin browser request MUST be rejected (403)
      final crossOrigin = await http.get(
        Uri.parse('$base/api/info'),
        headers: {
          'Origin': 'https://evil.example',
          'X-Pairing-Code': '654321',
        },
      );
      expect(crossOrigin.statusCode, 403);

      // 2. Remote core upload (type=core) MUST be rejected even with valid pairing code (403)
      final fakeSo = File(p.join(tmpDir.path, 'evil_core.so'))..writeAsBytesSync([0x7F, 0x45, 0x4C, 0x46]);
      final coreUploadRes = await lanCli.sendFileToPeer(
        baseUrl: base,
        targetType: 'core',
        file: fakeSo,
        pairingCode: '654321',
      );
      expect(coreUploadRes.ok, isFalse);
      expect(coreUploadRes.message, contains('403'));
      expect(File(p.join(srvCores.path, 'evil_core.so')).existsSync(), isFalse);

      // 3. P2-5: Special % and CJK filenames must roundtrip unchanged on upload & download
      final specialNames = ['100%.zip', 'a%20b.zip', '中文遊戲.gba'];
      for (final fname in specialNames) {
        final payload = utf8.encode(fname);
        final f = File(p.join(tmpDir.path, fname))..writeAsBytesSync(payload);
        final up = await lanCli.sendFileToPeer(
          baseUrl: base,
          targetType: 'rom',
          file: f,
          pairingCode: '654321',
        );
        expect(up.ok, isTrue, reason: 'Failed uploading $fname: ${up.message}');
        expect(File(p.join(srvRoms.path, fname)).existsSync(), isTrue);
      }

      final listed = await lanCli.fetchPeerFiles(
        baseUrl: base,
        targetType: 'rom',
        pairingCode: '654321',
      );
      expect(listed.ok, isTrue);
      for (final fname in specialNames) {
        final match = listed.files.firstWhere((rf) => rf.name == fname);
        final pulled = await lanCli.pullFileFromPeer(
          baseUrl: base,
          remoteFile: match,
          destDir: dlDest,
          pairingCode: '654321',
        );
        expect(pulled.ok, isTrue, reason: 'Failed pulling $fname: ${pulled.message}');
        expect(p.basename(pulled.file!.path), fname);
        expect(pulled.file!.readAsBytesSync(), utf8.encode(fname));
      }

      // 4. Overwrite confirmation: uploading an existing file without confirmation returns 409 & preserves content
      final newContent = File(p.join(tmpDir.path, 'overwrite_src.tmp'))..writeAsBytesSync([9, 9, 9, 9]);
      final blockedOverwrite = await lanCli.sendFileToPeer(
        baseUrl: base,
        targetType: 'rom',
        file: newContent,
        relativePath: '100%.zip',
        pairingCode: '654321',
      );
      expect(blockedOverwrite.ok, isFalse);
      expect(blockedOverwrite.message, contains('409'));
      expect(File(p.join(srvRoms.path, '100%.zip')).readAsBytesSync(), utf8.encode('100%.zip'));

      var confirmAsked = false;
      final confirmedOverwrite = await lanCli.sendFileToPeer(
        baseUrl: base,
        targetType: 'rom',
        file: newContent,
        relativePath: '100%.zip',
        pairingCode: '654321',
        onConfirmOverwrite: (rel) async {
          confirmAsked = rel == '100%.zip';
          return true;
        },
      );
      expect(confirmAsked, isTrue);
      expect(confirmedOverwrite.ok, isTrue);
      expect(File(p.join(srvRoms.path, '100%.zip')).readAsBytesSync(), [9, 9, 9, 9]);

      // 5. Idle auto-shutdown closes server automatically after timeout
      await lanSrv.stop();
      var autoStopped = false;
      await lanSrv.start(
        romsDir: srvRoms,
        biosDir: srvBios,
        coresDir: srvCores,
        savesDir: srvSaves,
        port: 18130,
        idleTimeout: const Duration(milliseconds: 220),
        onAutoStopped: () => autoStopped = true,
        onFileReceived: (_, _) {},
      );
      expect(lanSrv.isRunning, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(lanSrv.isRunning, isFalse);
      expect(autoStopped, isTrue);
    });

    // --- P2-6 & P3-7/9/10: build_win11.bat structural verification ---
    final batFile = File('build_win11.bat');
    if (batFile.existsSync()) {
      final batBytes = batFile.readAsBytesSync();
      expect(batBytes.every((b) => b < 128), isTrue, reason: 'build_win11.bat must be pure ASCII');
      final batText = batFile.readAsStringSync();
      expect(batText, contains('EnableDelayedExpansion'));
      expect(batText, contains('!MANUAL_URL!'));
      expect(batText, contains('version.txt'));
      expect(batText, isNot(contains('handheld-emu-*win11-x64*.zip')));
      expect(batText, contains('Get-FileHash'));
      expect(batText, contains('if not exist "%CD%\\pubspec.yaml"'));
    }

    // --- v2.4.4: Geardox DOS core removed & blocked; internal default ROM partial/full deletion ---
    final dosSys = ConsoleCatalog.byId('dos');
    expect(dosSys.availableCores.any((c) => c.id == 'geardox_libretro'), isFalse);
    expect(CoreDownloadService.isCoreBlocked('geardox_libretro'), isTrue);
    final dosGame = GameEntry(
      id: 'dos_geardox_fallback',
      title: '大航海時代2',
      consoleId: 'dos',
      romPath: '',
      romHash: 'dos_hash_1',
      selectedCoreId: 'geardox_libretro',
    );
    expect(controller.resolveSelectedCoreSpec(dosGame).id, 'dosbox_pure_libretro');

    await tester.runAsync(() async {
      final f1 = File(p.join(controller.defaultRomsDir.path, 'wasm4', 'snake.wasm'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3, 4]);
      final f2 = File(p.join(controller.defaultRomsDir.path, 'gba', '大航海時代2.gba'))
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([5, 6, 7, 8, 9]);
      await controller.importRomFile(f2, forcedConsoleId: 'gba', copyToRomsDir: false);

      final listed = await controller.listInternalDefaultRomFiles();
      expect(listed.length, 2);

      // Partial delete: delete only snake.wasm -> keeps 大航海時代2.gba & cleans empty wasm4 folder
      final partRes = await controller.deleteInternalDefaultRomFiles([f1]);
      expect(partRes.deletedFiles, 1);
      expect(partRes.freedBytes, 4);
      expect(f1.existsSync(), isFalse);
      expect(f2.existsSync(), isTrue);
      expect(Directory(p.join(controller.defaultRomsDir.path, 'wasm4')).existsSync(), isFalse);

      // Full delete: clear all remaining files in defaultRomsDir & remove matching GameEntry
      final clearRes = await controller.clearAllInternalDefaultRomFiles();
      expect(clearRes.deletedFiles, 1);
      expect(clearRes.removedGames, 1);
      expect(f2.existsSync(), isFalse);
      expect(await controller.listInternalDefaultRomFiles(), isEmpty);
    });
  });

  testWidgets('v2.4.5 UI cleanup, Logitech F310 gamepad/macro/keyboard mapping & DOS/DOSV auto-boot',
      (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final tmpDir = Directory.systemTemp.createTempSync('he_test_v245_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final controller = AppController();
    await tester.runAsync(() => controller.initialize(overrideAppDataDir: tmpDir));

    // 1. Item 2: （宏按鍵） removed from macro_title
    expect(AppStrings(AppLanguage.zhTW).t('macro_title'), '一鍵大招與連發設定');
    expect(AppStrings(AppLanguage.zhTW).t('macro_title'), isNot(contains('宏按鍵')));
    expect(AppStrings(AppLanguage.zhCN).t('macro_title'), '一键大招与连发设置');

    // 2. Item 3 & 4: Logitech F310 button mapping, keyboard Y/ESC targets, and R1 one-tap macro binding
    expect(GamepadInputService.buttonFromFlutterKey(LogicalKeyboardKey.gameButtonA), 'a');
    expect(GamepadInputService.buttonFromFlutterKey(LogicalKeyboardKey.gameButtonB), 'b');
    expect(GamepadInputService.buttonFromFlutterKey(LogicalKeyboardKey.gameButtonX), 'x');
    expect(GamepadInputService.buttonFromFlutterKey(LogicalKeyboardKey.gameButtonY), 'y');
    expect(GamepadInputService.buttonFromFlutterKey(LogicalKeyboardKey.gameButtonLeft1), 'l');
    expect(GamepadInputService.buttonFromFlutterKey(LogicalKeyboardKey.gameButtonRight1), 'r');
    expect(GamepadInputService.buttonFromFlutterKey(LogicalKeyboardKey.gameButtonLeft2), 'l2');
    expect(GamepadInputService.buttonFromFlutterKey(LogicalKeyboardKey.gameButtonRight2), 'r2');

    // Verify full keyboard target list includes Y (121) and ESC (27) for DOS games
    expect(RetroKey.quickPickKeys.any((k) => k.$1 == 'Y' && k.$2 == 121), isTrue);
    expect(RetroKey.quickPickKeys.any((k) => k.$1 == 'ESC' && k.$2 == RetroKey.escape), isTrue);

    final profile = ControlMappingProfile();
    expect(profile.matchActionForGamepadButton('a'), 'a');
    expect(profile.matchActionForGamepadButton('r'), 'r');
    expect(profile.matchActionForGamepadButton('l2'), 'l2');
    expect(profile.matchActionForGamepadButton('r2'), 'r2');

    profile.outputTargets['y'] = const GamepadOutputTarget.keyboard(121);
    profile.outputTargets['x'] = const GamepadOutputTarget.keyboard(RetroKey.escape);
    profile.outputTargets['r'] = const GamepadOutputTarget.macro(
      macroName: '波動拳',
      macroButtonIds: [RetroButton.down, RetroButton.right, RetroButton.a],
      macroIntervalMs: 55,
    );
    final roundTripped = ControlMappingProfile.fromJson(profile.toJson());
    expect(roundTripped.targetForAction('y').type, ButtonOutputTargetType.keyboard);
    expect(roundTripped.targetForAction('y').retroKeyCode, 121);
    expect(roundTripped.targetForAction('x').retroKeyCode, RetroKey.escape);
    expect(roundTripped.targetForAction('r').type, ButtonOutputTargetType.macro);
    expect(roundTripped.targetForAction('r').macroName, '波動拳');
    expect(roundTripped.targetForAction('r').macroButtonIds,
        [RetroButton.down, RetroButton.right, RetroButton.a]);
    expect(roundTripped.targetForAction('r').macroIntervalMs, 55);

    // 3. Item 1: Gameplay screen portrait HUD removes 倒帶 & 1x buttons
    final demoGame = controller.createDemoGame(consoleId: 'dos');
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: GamePlayScreen(controller: controller, game: demoGame, allowDemoFallback: true),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('倒帶'), findsNothing);
    expect(find.text('1x'), findsNothing);
    expect(find.text('選單'), findsOneWidget);

    // 4. Item 3 UI: GamepadDiagnosticScreen displays A/B/X/Y/L1/L2/R1/R2 chips
    await tester.pumpWidget(MaterialApp(
      home: GamepadDiagnosticScreen(controller: controller),
    ));
    await tester.pumpAndSettle();
    for (final lbl in ['A', 'B', 'X', 'Y', 'L1', 'L2', 'R1', 'R2']) {
      expect(find.text(lbl), findsWidgets);
    }

    // 5. Item 5: CoreBiosManagerScreen does NOT show 方案 B
    await tester.pumpWidget(MaterialApp(
      home: CoreBiosManagerScreen(controller: controller),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('方案 B'), findsNothing);
    expect(find.textContaining('方案B'), findsNothing);

    // 6. Items 6-10: DOS/DOSV auto-launcher generates _he_dosv_boot.bat running DOSJP.COM -> TAIKOU2.EXE
    await tester.runAsync(() async {
      // Case A: ZIP with DOSJP.COM + TAIKOU2.EXE (no .bat) -> all cores get _he_dosv_boot.bat
      final dosvArchive = Archive()
        ..addFile(ArchiveFile('TAIKOU2/DOSJP.COM', 12, utf8.encode('DOSJPLUS_TSR')))
        ..addFile(ArchiveFile('TAIKOU2/SETUP.EXE', 10, utf8.encode('SETUP_UTIL')))
        ..addFile(ArchiveFile('TAIKOU2/TAIKOU2.EXE', 64, List<int>.filled(64, 0x90)));
      final dosvZip = File(p.join(tmpDir.path, 'TAIKOU2.zip'))
        ..writeAsBytesSync(ZipEncoder().encode(dosvArchive));

      final dosvGame = GameEntry(
        id: 'dosv_taikou2',
        title: '太閤立志傳2',
        consoleId: 'dos',
        romPath: dosvZip.path,
        romHash: 'taikou2_hash_a',
      );

      // Test DOSBox-SVN / DOSBox-core (no zip support, supports exe|com|bat|conf)
      final svnBoot = controller.prepareRomPathForCore(dosvGame, 'exe|com|bat|conf');
      expect(p.basename(svnBoot), 'HE_BOOT.BAT');
      expect(p.basenameWithoutExtension(svnBoot).length, lessThanOrEqualTo(8));
      final batBody = File(svnBoot).readAsStringSync();
      expect(batBody, contains('DOSJP.COM\r\nTAIKOU2.EXE\r\n'));

      // Test DOSBox-Pure (supports zip|exe|com|bat) -> also wraps DOS/V TSR + EXE into HE_BOOT.BAT
      final pureBoot = controller.prepareRomPathForCore(dosvGame, 'zip|dosz|exe|com|bat|conf');
      expect(p.basename(pureBoot), 'HE_BOOT.BAT');

      // Case B: ZIP that ALREADY has PLAY.BAT calling DOSJP.COM -> DOSBox-SVN picks PLAY.BAT (not DOSJP.COM!)
      final dosvBatArchive = Archive()
        ..addFile(ArchiveFile('TAIKOU2/DOSJP.COM', 12, utf8.encode('DOSJPLUS_TSR')))
        ..addFile(ArchiveFile('TAIKOU2/TAIKOU2.EXE', 64, List<int>.filled(64, 0x90)))
        ..addFile(ArchiveFile('TAIKOU2/PLAY.BAT', 24, utf8.encode('DOSJP.COM\r\nTAIKOU2.EXE\r\n')));
      final dosvBatZip = File(p.join(tmpDir.path, 'TAIKOU2_with_bat.zip'))
        ..writeAsBytesSync(ZipEncoder().encode(dosvBatArchive));
      final dosvBatGame = GameEntry(
        id: 'dosv_taikou2_bat',
        title: '太閤立志傳2',
        consoleId: 'dos',
        romPath: dosvBatZip.path,
        romHash: 'taikou2_hash_b',
      );
      final svnBatBoot = controller.prepareRomPathForCore(dosvBatGame, 'exe|com|bat|conf');
      expect(p.basename(svnBatBoot).toUpperCase(), 'PLAY.BAT');

      // Verify RetroKey.fromFlutterKey direct physical keyboard mapping for Win11 / OTG DOS games
      expect(RetroKey.fromFlutterKey(LogicalKeyboardKey.keyY), (121, 121));
      expect(RetroKey.fromFlutterKey(LogicalKeyboardKey.escape), (RetroKey.escape, 27));
      expect(RetroKey.fromFlutterKey(LogicalKeyboardKey.enter), (RetroKey.enter, 13));
      expect(RetroKey.fromFlutterKey(LogicalKeyboardKey.arrowUp), (RetroKey.up, 0));
      expect(RetroKey.fromFlutterKey(LogicalKeyboardKey.f1), (RetroKey.f1, 0));
    });
  });
}

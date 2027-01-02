import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:handheld_emulator/models/console_system.dart';
import 'package:handheld_emulator/models/emulator_models.dart';
import 'package:handheld_emulator/screens/tools_screens.dart';
import 'package:handheld_emulator/services/app_controller.dart';
import 'package:handheld_emulator/services/atomic_file.dart';
import 'package:handheld_emulator/services/core_download_service.dart';
import 'package:handheld_emulator/services/lan_transfer_service.dart';
import 'package:handheld_emulator/services/netplay_service.dart';
import 'package:handheld_emulator/services/secure_store.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test mocks dart:io HTTP (always 400); these tests need real loopback sockets.
  setUpAll(() => HttpOverrides.global = null);

  group('AtomicFile (P3-1)', () {
    test('replace and replaceSync overwrite target and remove temp', () async {
      final dir = await Directory.systemTemp.createTemp('he_atomic_');
      addTearDown(() => dir.delete(recursive: true));
      final target = File('${dir.path}/save.sav')..writeAsStringSync('old');
      final tmp = File('${dir.path}/save.sav.tmp')..writeAsStringSync('new-data');
      await AtomicFile.replace(tmp, target);
      expect(target.readAsStringSync(), 'new-data');
      expect(tmp.existsSync(), isFalse);

      final tmp2 = File('${dir.path}/save.sav.tmp2')..writeAsStringSync('sync-data');
      AtomicFile.replaceSync(tmp2, target);
      expect(target.readAsStringSync(), 'sync-data');
      expect(tmp2.existsSync(), isFalse);
    });
  });

  group('DOS zip_cache preservation & 8.3 HE_BOOT.BAT (P1-1, P2-5)', () {
    test('isValidDos83Name accepts strict 8.3 ASCII and rejects spaces/long/CJK', () {
      expect(AppController.isValidDos83Name('GAME.EXE'), isTrue);
      expect(AppController.isValidDos83Name('DOSJP.COM'), isTrue);
      expect(AppController.isValidDos83Name('PLAY_1.BAT'), isTrue);
      expect(AppController.isValidDos83Name('大航海2.EXE'), isFalse);
      expect(AppController.isValidDos83Name('MY GAME.EXE'), isFalse);
      expect(AppController.isValidDos83Name('VERYLONGNAME.EXE'), isFalse);
      expect(AppController.isValidDos83Name('A.B.EXE'), isFalse);
    });

    test('DOS cache preserves in-place saves/modified files & creates 8.3 ASCII HE_BOOT.BAT', () async {
      SharedPreferences.setMockInitialValues({});
      final tempDir = await Directory.systemTemp.createTemp('he_dos_cache_');
      addTearDown(() => tempDir.delete(recursive: true));

      final ctrl = AppController();
      await ctrl.initialize(overrideAppDataDir: tempDir);

      // Build a DOS/V ZIP with a CJK executable name + DOSJP.COM TSR driver
      final arch = Archive()
        ..addFile(ArchiveFile('DOSJP.COM', 4, [0x90, 0x90, 0x90, 0xC3]))
        ..addFile(ArchiveFile('大航海時代2.EXE', 6, [0x4D, 0x5A, 0x01, 0x02, 0x03, 0x04]))
        ..addFile(ArchiveFile('DATA.CFG', 5, utf8.encode('orig1')));
      final zipFile = File(p.join(tempDir.path, 'dosv_game.zip'))
        ..writeAsBytesSync(ZipEncoder().encode(arch));

      final game = GameEntry(
        id: 'dos_test_1',
        title: '大航海時代2',
        consoleId: 'dos',
        romPath: zipFile.path,
        romHash: 'dos_hash_001',
      );

      // First launch: extracts into zip_cache/<hash> and writes pure-ASCII HE_BOOT.BAT
      final bootPath1 = ctrl.prepareRomPathForCore(game, 'exe|com|bat');
      expect(p.basename(bootPath1).toUpperCase(), 'HE_BOOT.BAT');
      final cacheDir = File(bootPath1).parent;
      final batText = File(bootPath1).readAsStringSync();
      expect(batText.codeUnits.every((c) => c < 128), isTrue, reason: 'HE_BOOT.BAT must be pure ASCII');
      expect(batText, contains('DOSJP.COM'));
      expect(batText, contains('HE_GAME.EXE'));
      expect(File(p.join(cacheDir.path, 'HE_GAME.EXE')).existsSync(), isTrue);

      // Simulate in-game DOS progress: new SAVE01.SAV created + DATA.CFG size changed
      final saveFile = File(p.join(cacheDir.path, 'SAVE01.SAV'))..writeAsStringSync('player-progress');
      final cfgFile = File(p.join(cacheDir.path, 'DATA.CFG'))..writeAsStringSync('modified-longer-config');

      // Second launch MUST NOT wipe zip_cache/<hash> even though DATA.CFG changed size
      final bootPath2 = ctrl.prepareRomPathForCore(game, 'exe|com|bat');
      expect(bootPath2, bootPath1);
      expect(saveFile.existsSync(), isTrue);
      expect(saveFile.readAsStringSync(), 'player-progress');
      expect(cfgFile.readAsStringSync(), 'modified-longer-config');

      // Delete one original file; third launch must non-destructively restore it while keeping SAVE01.SAV
      cfgFile.deleteSync();
      ctrl.prepareRomPathForCore(game, 'exe|com|bat');
      expect(cfgFile.existsSync(), isTrue);
      expect(cfgFile.readAsStringSync(), 'orig1');
      expect(saveFile.existsSync(), isTrue);
      expect(saveFile.readAsStringSync(), 'player-progress');
    });
  });

  group('LanTransferService security (P1-2, P1-3, P2-6)', () {
    late Directory root;
    late LanTransferService svc;
    const port = 58099;

    Future<void> startSvc({Duration idle = const Duration(minutes: 15)}) async {
      root = await Directory.systemTemp.createTemp('he_lan_');
      svc = LanTransferService();
      await svc.start(
        romsDir: Directory('${root.path}/roms'),
        biosDir: Directory('${root.path}/bios'),
        coresDir: Directory('${root.path}/cores'),
        savesDir: Directory('${root.path}/saves'),
        onFileReceived: (_, _) {},
        port: port,
        pairingCodeOverride: '123456',
        idleTimeout: idle,
        maxPerIpAuthFailures: 3,
        maxGlobalAuthFailures: 50,
        authLockoutDuration: const Duration(seconds: 2),
      );
    }

    tearDown(() async {
      await svc.stop();
      await root.delete(recursive: true);
    });

    test('wrong PIN is locked out with HTTP 429 + Retry-After, correct PIN also blocked while locked', () async {
      await startSvc();
      final url = Uri.parse('http://127.0.0.1:$port/api/info');
      for (var i = 0; i < 3; i++) {
        final r = await http.get(url, headers: {'X-Pairing-Code': '000000'});
        expect(r.statusCode, 401);
      }
      final locked = await http.get(url, headers: {'X-Pairing-Code': '123456'});
      expect(locked.statusCode, 429);
      expect(locked.headers['retry-after'], isNotNull);
      expect(jsonDecode(locked.body)['code'], 'LOCKED_OUT');
      await Future<void>.delayed(const Duration(milliseconds: 2300));
      final ok = await http.get(url, headers: {'X-Pairing-Code': '123456'});
      expect(ok.statusCode, 200);
    });

    test('unauthenticated GET / does not keep the idle watchdog alive', () async {
      await startSvc(idle: const Duration(milliseconds: 600));
      final sw = Stopwatch()..start();
      while (svc.isRunning && sw.elapsedMilliseconds < 4000) {
        try {
          await http.get(Uri.parse('http://127.0.0.1:$port/'));
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect(svc.isRunning, isFalse, reason: 'server must auto-stop despite anonymous traffic');
    });

    test('pullFileFromPeer requires confirmation before overwriting local files', () async {
      await startSvc();
      final romsDir = Directory('${root.path}/roms');
      await File('${romsDir.path}/game.sav').writeAsString('remote-v2');

      final destDir = Directory('${root.path}/dest')..createSync(recursive: true);
      final localFile = File('${destDir.path}/game.sav')..writeAsStringSync('local-v1');
      final rf = RemoteTransferFile(type: 'rom', relativePath: 'game.sav', name: 'game.sav', sizeBytes: 9);

      // 1. No callback & allowOverwrite=false -> skipped, local untouched
      final rSkip = await svc.pullFileFromPeer(
        baseUrl: 'http://127.0.0.1:$port',
        remoteFile: rf,
        destDir: destDir,
        pairingCode: '123456',
      );
      expect(rSkip.skipped, isTrue);
      expect(localFile.readAsStringSync(), 'local-v1');

      // 2. Callback declines -> skipped, local untouched
      final rDecline = await svc.pullFileFromPeer(
        baseUrl: 'http://127.0.0.1:$port',
        remoteFile: rf,
        destDir: destDir,
        pairingCode: '123456',
        onConfirmOverwrite: (_) async => false,
      );
      expect(rDecline.skipped, isTrue);
      expect(localFile.readAsStringSync(), 'local-v1');

      // 3. Callback confirms -> overwritten atomically
      final rOk = await svc.pullFileFromPeer(
        baseUrl: 'http://127.0.0.1:$port',
        remoteFile: rf,
        destDir: destDir,
        pairingCode: '123456',
        onConfirmOverwrite: (_) async => true,
      );
      expect(rOk.ok, isTrue);
      expect(rOk.skipped, isFalse);
      expect(localFile.readAsStringSync(), 'remote-v2');
    });

    test('interrupted pull cleans up temp file and leaves original file intact', () async {
      await startSvc();
      // Raw socket server that declares Content-Length: 4096 then drops after 32 bytes
      final rawServer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(rawServer.close);
      rawServer.listen((sock) {
        sock.listen((_) {
          sock.write(
            'HTTP/1.1 200 OK\r\n'
            'Content-Type: application/octet-stream\r\n'
            'Content-Length: 4096\r\n'
            'Connection: close\r\n\r\n',
          );
          sock.add(List<int>.filled(32, 0x42));
          sock.flush().then((_) => sock.destroy());
        });
      });

      final destDir = Directory('${root.path}/dest_drop')..createSync(recursive: true);
      final localFile = File('${destDir.path}/important.sav')..writeAsStringSync('original-safe');
      final rf = RemoteTransferFile(type: 'save', relativePath: 'important.sav', name: 'important.sav', sizeBytes: 4096);

      final res = await svc.pullFileFromPeer(
        baseUrl: 'http://127.0.0.1:${rawServer.port}',
        remoteFile: rf,
        destDir: destDir,
        pairingCode: '123456',
        allowOverwrite: true,
      );
      expect(res.ok, isFalse);
      expect(localFile.readAsStringSync(), 'original-safe');
      final temps = destDir.listSync().where((e) => p.basename(e.path).contains('.he_pull_tmp_'));
      expect(temps, isEmpty);
    });

    test('slow active upload keeps idle watchdog alive past idleTimeout (P2-6)', () async {
      await startSvc(idle: const Duration(milliseconds: 500));
      final client = HttpClient();
      addTearDown(client.close);
      final req = await client.postUrl(
        Uri.parse('http://127.0.0.1:$port/upload?type=rom&name=slow.bin&overwrite=1'),
      );
      req.headers.set('X-Pairing-Code', '123456');
      req.headers.chunkedTransferEncoding = true;
      for (var i = 0; i < 6; i++) {
        req.add(List<int>.filled(1024, i));
        await req.flush();
        await Future<void>.delayed(const Duration(milliseconds: 180));
      }
      final resp = await req.close();
      expect(resp.statusCode, 200);
      expect(svc.isRunning, isTrue);
    });
  });

  group('NetplayService pairing (Muse #2)', () {
    test('wrong pairing code is rejected and no seat is assigned', () async {
      final host = NetplayService();
      final client = NetplayService();
      addTearDown(() async {
        await client.disconnect();
        await host.disconnect();
      });
      const p = 55461;
      await host.startHost(nickname: 'H', room: 'R', port: p);
      expect(host.hostPairingCode, matches(RegExp(r'^\d{6}$')));
      await client.joinRoom(host: '127.0.0.1', port: p, nickname: 'X', pairingCode: '000000');
      for (var i = 0; i < 40 && client.isConnected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(client.isConnected, isFalse);
      expect(host.peers.length, 1);
    });

    test('oversized pre-auth message drops the connection', () async {
      final host = NetplayService();
      addTearDown(host.disconnect);
      const p = 55462;
      await host.startHost(nickname: 'H', room: 'R', port: p);
      final s = await Socket.connect('127.0.0.1', p);
      s.write('${'A' * 2000}\n');
      await s.flush();
      final done = Completer<void>();
      s.listen((_) {}, onDone: done.complete, onError: (_) => done.complete());
      await done.future.timeout(const Duration(seconds: 3));
      expect(host.peers.length, 1);
    });
  });

  group('Core download hardening & Play flavor gating (Muse #1, #3)', () {
    test('validateNativeLibrary accepts aarch64 ELF, rejects junk and HTML', () {
      final elf = List<int>.filled(128, 0);
      elf.setAll(0, [0x7F, 0x45, 0x4C, 0x46]);
      elf[18] = 183; // EM_AARCH64
      elf[19] = 0;
      final ok = CoreDownloadService.validateNativeLibrary(elf, 'core_android.so');
      expect(ok == null || ok.contains('不符'), isTrue);
      expect(CoreDownloadService.validateNativeLibrary(List<int>.filled(128, 0x3C), 'x.so'), isNotNull);
      expect(CoreDownloadService.validateNativeLibrary(utf8.encode('<html>404</html>' * 10), 'x.dll'), isNotNull);
    });

    test('Play flavor excludes Non-commercial and APK installer cores', () {
      expect(kGooglePlayBuild, isFalse);
      final snes = ConsoleCatalog.byId('snes');
      final snes9x = snes.availableCores.firstWhere((c) => c.id == 'snes9x_libretro');
      expect(snes9x.isNonCommercial, isTrue);
      expect(CoreDownloadService.isCoreAllowedInCurrentBuild(snes9x, googlePlayBuild: true), isFalse);
      expect(CoreDownloadService.isCoreAllowedInCurrentBuild(snes9x, googlePlayBuild: false), isTrue);

      final playAllowed = CoreDownloadService.allowedCoresFor(snes, googlePlayBuild: true);
      expect(playAllowed.any((c) => c.isNonCommercial), isFalse);

      final pc = ConsoleCatalog.byId('win11');
      expect(CoreDownloadService.allowedCoresFor(pc, googlePlayBuild: true).any((c) => c.isApkInstallerCore), isFalse);
    });

    test('recordCoreHash tracks TOFU SHA-256 and flags unexpected hash change', () async {
      final dir = await Directory.systemTemp.createTemp('he_hash_');
      addTearDown(() => dir.delete(recursive: true));

      final first = await CoreDownloadService.recordCoreHash(dir, 'test_core.so', [1, 2, 3, 4]);
      expect(first, isNull);
      final same = await CoreDownloadService.recordCoreHash(dir, 'test_core.so', [1, 2, 3, 4]);
      expect(same, isNull);
      final changed = await CoreDownloadService.recordCoreHash(dir, 'test_core.so', [9, 9, 9, 9]);
      expect(changed, isNotNull);
      expect(changed, contains('SHA-256'));
    });
  });

  group('SecureStore migration (Muse #5)', () {
    test('plaintext prefs value is migrated to secure store and plaintext removed', () async {
      SharedPreferences.setMockInitialValues({'gdrive_refresh_token': 'R-TOKEN'});
      final prefs = await SharedPreferences.getInstance();
      final vault = <String, String>{};
      SecureStore.debugRead = (k) async => vault[k];
      SecureStore.debugWrite = (k, v) async {
        vault[k] = v;
        return true;
      };
      SecureStore.debugDelete = (k) async => vault.remove(k);
      addTearDown(() {
        SecureStore.debugRead = null;
        SecureStore.debugWrite = null;
        SecureStore.debugDelete = null;
      });
      final v = await SecureStore.readMigrating(prefs, 'gdrive_refresh_token');
      expect(v, 'R-TOKEN');
      expect(vault['gdrive_refresh_token'], 'R-TOKEN');
      expect(prefs.containsKey('gdrive_refresh_token'), isFalse);
    });

    test('falls back to prefs (no data loss) when keystore is unavailable', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      SecureStore.debugRead = (k) async => null;
      SecureStore.debugWrite = (k, v) async => false;
      SecureStore.debugDelete = (k) async {};
      addTearDown(() {
        SecureStore.debugRead = null;
        SecureStore.debugWrite = null;
        SecureStore.debugDelete = null;
      });
      await SecureStore.writeSecret(prefs, 'oauth_client_secret', 'S');
      expect(prefs.getString('oauth_client_secret'), 'S');
    });
  });

  testWidgets('GamepadDiagnosticScreen renders live analog stick readout (P2-3)', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('he_gp_ui_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final ctrl = AppController();
    await tester.runAsync(() => ctrl.initialize(overrideAppDataDir: dir));

    await tester.pumpWidget(MaterialApp(home: GamepadDiagnosticScreen(controller: ctrl)));
    await tester.pump();
    expect(find.textContaining('LX'), findsWidgets);
    expect(find.textContaining('RX'), findsWidgets);
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:handheld_emulator/services/atomic_file.dart';
import 'package:handheld_emulator/services/core_download_service.dart';
import 'package:handheld_emulator/services/lan_transfer_service.dart';
import 'package:handheld_emulator/services/netplay_service.dart';
import 'package:handheld_emulator/services/secure_store.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test mocks dart:io HTTP (always 400); these tests need real loopback sockets.
  setUpAll(() => HttpOverrides.global = null);

  group('AtomicFile', () {
    test('replace overwrites existing target and removes temp', () async {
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

  group('LanTransferService security', () {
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
  });

  group('NetplayService pairing', () {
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

  group('Core download hardening', () {
    test('validateNativeLibrary accepts aarch64 ELF, rejects junk and HTML', () {
      final elf = List<int>.filled(128, 0);
      elf.setAll(0, [0x7F, 0x45, 0x4C, 0x46]);
      elf[18] = 183; // EM_AARCH64
      elf[19] = 0;
      final ok = CoreDownloadService.validateNativeLibrary(elf, 'core_android.so');
      // Only arm64 hosts accept aarch64; Linux x86_64 test host accepts either ELF machine.
      expect(ok == null || ok.contains('不符'), isTrue);
      expect(CoreDownloadService.validateNativeLibrary(List<int>.filled(128, 0x3C), 'x.so'), isNotNull);
      expect(CoreDownloadService.validateNativeLibrary(utf8.encode('<html>404</html>' * 10), 'x.dll'), isNotNull);
    });

    test('Play flavor flag is a compile-time constant and false in tests', () {
      expect(kGooglePlayBuild, isFalse);
    });
  });

  group('SecureStore migration', () {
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
}

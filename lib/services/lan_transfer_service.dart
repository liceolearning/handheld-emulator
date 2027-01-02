import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'atomic_file.dart';

class DiscoveredTransferPeer {
  DiscoveredTransferPeer({
    required this.ip,
    required this.port,
    required this.deviceName,
    required this.platform,
    required this.seenAt,
  });

  final String ip;
  final int port;
  final String deviceName;
  final String platform;
  final DateTime seenAt;

  String get baseUrl => 'http://$ip:$port';
}

class RemoteTransferFile {
  const RemoteTransferFile({
    required this.type,
    required this.relativePath,
    required this.name,
    required this.sizeBytes,
  });

  final String type;
  final String relativePath;
  final String name;
  final int sizeBytes;

  /// Parent folder relative path (empty string for root-level files).
  String get folderPath {
    final norm = relativePath.replaceAll('\\', '/');
    final idx = norm.lastIndexOf('/');
    if (idx <= 0) return '';
    return norm.substring(0, idx);
  }

  String get sizeLabel => formatTransferBytes(sizeBytes);
}

class RemoteTransferFolder {
  const RemoteTransferFolder({
    required this.folderPath,
    required this.files,
    required this.totalBytes,
  });

  final String folderPath;
  final List<RemoteTransferFile> files;
  final int totalBytes;

  String get displayName => folderPath.isEmpty ? '（根目錄檔案）' : folderPath;
  int get fileCount => files.length;
  String get sizeLabel => formatTransferBytes(totalBytes);
}

String formatTransferBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// Bidirectional Wi-Fi LAN File Transfer Service (Android Phone <-> Windows 11 PC):
/// 1) Browser Web UI (Upload to this device + Download from this device via Chrome/Edge)
/// 2) App-to-App Direct Push & Pull with automatic UDP LAN discovery (port 8100)
/// Security: requires a one-time 6-digit pairing code on all APIs, forbids wildcard CORS
/// and remote executable core uploads, prompts before overwriting existing files, and
/// automatically shuts down after idle timeout.
class LanTransferService {
  static const int defaultHttpPort = 8099;
  static const int discoveryUdpPort = 8100;
  static const Duration defaultIdleTimeout = Duration(minutes: 15);
  static const Set<String> _allowedUploadTypes = {'rom', 'save', 'bios'};

  HttpServer? _server;
  RawDatagramSocket? _udpSocket;
  RawDatagramSocket? _beaconSocket;
  Timer? _beaconTimer;
  Timer? _idleTimer;
  DateTime _lastActivityAt = DateTime.now();
  Duration _idleTimeout = defaultIdleTimeout;
  void Function()? _onAutoStopped;
  int _activeTransfers = 0;

  // Brute-force protection for the 6-digit pairing code (plain HTTP on LAN).
  int _maxPerIpAuthFailures = 5;
  int _maxGlobalAuthFailures = 15;
  Duration _authLockoutDuration = const Duration(minutes: 5);
  final Map<String, int> _ipAuthFailures = {};
  final Map<String, DateTime> _ipLockedUntil = {};
  int _globalAuthFailures = 0;
  DateTime? _globalLockedUntil;

  final List<String> logs = [];
  final Map<String, DiscoveredTransferPeer> _peersByKey = {};
  String? serverUrl;
  String? pairingCode;
  int _activePort = defaultHttpPort;
  String _deviceLabel = _defaultDeviceLabel();

  bool get isRunning => _server != null;
  List<DiscoveredTransferPeer> get discoveredPeers {
    final now = DateTime.now();
    _peersByKey.removeWhere((_, v) => now.difference(v.seenAt).inSeconds > 15);
    return _peersByKey.values.toList();
  }

  static String _generatePairingCode() {
    final rng = Random.secure();
    final n = rng.nextInt(900000) + 100000; // 6-digit numeric code (100000..999999)
    return n.toString();
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  bool _isAuthorized(HttpRequest req) {
    final expected = pairingCode;
    if (expected == null || expected.isEmpty) return false;
    final headerCode = req.headers.value('x-pairing-code')?.trim();
    if (headerCode != null && headerCode.isNotEmpty) {
      return _constantTimeEquals(headerCode, expected);
    }
    final queryCode = req.uri.queryParameters['token']?.trim();
    if (queryCode != null && queryCode.isNotEmpty) {
      return _constantTimeEquals(queryCode, expected);
    }
    return false;
  }

  bool _isSameOriginOrNoOrigin(HttpRequest req) {
    final origin = req.headers.value('origin')?.trim();
    if (origin == null || origin.isEmpty) return true;
    final host = req.headers.value(HttpHeaders.hostHeader)?.trim();
    if (host == null || host.isEmpty) return false;
    return origin == 'http://$host' || origin == 'https://$host';
  }

  static String _defaultDeviceLabel() {
    final host = Platform.localHostname.trim();
    final os = Platform.isWindows
        ? 'Win11 電腦'
        : Platform.isAndroid
            ? 'Android 手機/平板'
            : Platform.operatingSystem;
    if (host.isEmpty || host.toLowerCase() == 'localhost') return os;
    return '$os ($host)';
  }

  static Future<bool> _isDirectoryWritable(Directory dir) async {
    try {
      await dir.create(recursive: true);
      final probe = File(
        p.join(dir.path, '.he_probe_${DateTime.now().microsecondsSinceEpoch}'),
      );
      await probe.writeAsBytes(const [1], flush: true);
      if (await probe.exists()) await probe.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> start({
    required Directory romsDir,
    required Directory biosDir,
    required Directory coresDir,
    Directory? savesDir,
    Directory? fallbackRomsDir,
    required void Function(String targetType, File savedFile) onFileReceived,
    int port = defaultHttpPort,
    String? pairingCodeOverride,
    Duration idleTimeout = defaultIdleTimeout,
    void Function()? onAutoStopped,
    int maxPerIpAuthFailures = 5,
    int maxGlobalAuthFailures = 15,
    Duration authLockoutDuration = const Duration(minutes: 5),
  }) async {
    if (_server != null) return serverUrl;
    _maxPerIpAuthFailures = maxPerIpAuthFailures;
    _maxGlobalAuthFailures = maxGlobalAuthFailures;
    _authLockoutDuration = authLockoutDuration;
    _ipAuthFailures.clear();
    _ipLockedUntil.clear();
    _globalAuthFailures = 0;
    _globalLockedUntil = null;
    _activeTransfers = 0;

    // On Android 11+, custom external storage paths may be blocked by Scoped Storage.
    // Probe write permission first and seamlessly fall back to App's private romsDir.
    var effectiveRomsDir = romsDir;
    if (!await _isDirectoryWritable(romsDir)) {
      if (fallbackRomsDir != null && await _isDirectoryWritable(fallbackRomsDir)) {
        effectiveRomsDir = fallbackRomsDir;
        _log('自訂遊戲資料夾受系統權限限制，Wi-Fi 接收自動改存至：${fallbackRomsDir.path}');
      } else {
        try {
          await romsDir.create(recursive: true);
        } catch (_) {}
      }
    }
    try {
      await biosDir.create(recursive: true);
    } catch (_) {}
    try {
      await coresDir.create(recursive: true);
    } catch (_) {}
    final effectiveSavesDir = savesDir ?? Directory(p.join(effectiveRomsDir.parent.path, 'saves'));
    try {
      await effectiveSavesDir.create(recursive: true);
    } catch (_) {}

    final ip = await _detectLocalIp();
    _activePort = port;
    _deviceLabel = _defaultDeviceLabel();
    pairingCode = (pairingCodeOverride != null && pairingCodeOverride.trim().isNotEmpty)
        ? pairingCodeOverride.trim()
        : _generatePairingCode();
    _idleTimeout = idleTimeout;
    _onAutoStopped = onAutoStopped;
    _lastActivityAt = DateTime.now();

    _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: true);
    serverUrl = 'http://$ip:$port';
    _log('雙向 Wi-Fi 傳檔伺服器已啟動：$serverUrl（配對碼：$pairingCode · 閒置 ${_idleTimeout.inMinutes > 0 ? "${_idleTimeout.inMinutes} 分鐘" : "${_idleTimeout.inSeconds} 秒"}自動關閉）');
    _startLanBeacon();
    _startIdleWatchdog();

    Directory dirForType(String t) => switch (t) {
          'bios' => biosDir,
          'core' => coresDir,
          'save' => effectiveSavesDir,
          _ => effectiveRomsDir,
        };

    _server!.listen((HttpRequest req) async {
      var requestConsumed = false;
      Future<void> safeDrainRequest() async {
        if (requestConsumed) return;
        requestConsumed = true;
        try {
          await req.drain<void>();
        } catch (_) {}
      }

      try {
        req.response.headers.set('Cache-Control', 'no-store');
        req.response.headers.set('X-Content-Type-Options', 'nosniff');

        // Reject cross-origin browser requests (no wildcard CORS)
        if (!_isSameOriginOrNoOrigin(req)) {
          await safeDrainRequest();
          req.response.statusCode = 403;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'ok': false, 'error': '禁止跨來源存取'}));
          await req.response.close();
          return;
        }

        // Serve the browser UI shell without secrets; all data APIs require pairing code
        if (req.method == 'GET' && req.uri.path == '/') {
          // Unauthenticated: must NOT refresh idle watchdog.
          req.response.headers.contentType = ContentType.html;
          req.response.write(_webManagerHtml());
          await req.response.close();
          return;
        }

        // Require one-time pairing code on ALL API endpoints
        final clientIp = req.connectionInfo?.remoteAddress.address ?? 'unknown';
        final lockedFor = _lockoutRemaining(clientIp);
        if (lockedFor != null) {
          await safeDrainRequest();
          final secs = max(1, lockedFor.inSeconds);
          req.response.statusCode = 429;
          req.response.headers.set('Retry-After', '$secs');
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'ok': false,
            'code': 'LOCKED_OUT',
            'retryAfterSeconds': secs,
            'error': '配對碼嘗試次數過多，請 $secs 秒後再試',
          }));
          await req.response.close();
          return;
        }
        if (!_isAuthorized(req)) {
          _recordAuthFailure(clientIp);
          await safeDrainRequest();
          req.response.statusCode = 401;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'ok': false, 'error': '配對碼錯誤或未提供'}));
          await req.response.close();
          return;
        }

        _ipAuthFailures.remove(clientIp);
        _lastActivityAt = DateTime.now();

        if (req.method == 'GET' && req.uri.path == '/api/info') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'app': 'handheld_emulator',
            'device': _deviceLabel,
            'platform': Platform.operatingSystem,
            'port': _activePort,
            'romsDir': effectiveRomsDir.path,
          }));
          await req.response.close();
          return;
        }

        if (req.method == 'GET' && req.uri.path == '/api/files') {
          final type = req.uri.queryParameters['type'] ?? 'rom';
          final root = dirForType(type);
          final items = <Map<String, dynamic>>[];
          if (await root.exists()) {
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
                    final rel = p.relative(entity.path, from: root.path).replaceAll('\\', '/');
                    final stat = await entity.stat();
                    items.add({
                      'type': type,
                      'rel': rel,
                      'name': p.basename(entity.path),
                      'size': stat.size,
                    });
                  } catch (_) {}
                }
              }
            }
          }
          items.sort((a, b) => (a['rel'] as String).compareTo(b['rel'] as String));
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'ok': true, 'files': items}));
          await req.response.close();
          return;
        }

        if (req.method == 'GET' && req.uri.path == '/download') {
          final type = req.uri.queryParameters['type'] ?? 'rom';
          // queryParameters is already percent-decoded by Dart Uri; do NOT decode twice!
          final rawRel = req.uri.queryParameters['rel'] ?? '';
          final safeRel = sanitizeRelativePath(rawRel);
          final root = dirForType(type);
          final rootNorm = p.normalize(root.absolute.path);
          final candidate = safeRel.isEmpty
              ? null
              : File(p.normalize(p.joinAll([rootNorm, ...safeRel.split('/')])));
          if (candidate == null || !p.isWithin(rootNorm, candidate.path) || !await candidate.exists()) {
            req.response.statusCode = 404;
            req.response.write('File not found');
            await req.response.close();
            return;
          }
          final fileName = p.basename(candidate.path);
          req.response.headers.contentType = ContentType.binary;
          req.response.headers.set(
            'Content-Disposition',
            'attachment; filename*=UTF-8\'\'${Uri.encodeComponent(fileName)}',
          );
          req.response.headers.contentLength = await candidate.length();
          _activeTransfers++;
          try {
            await req.response.addStream(candidate.openRead().map((chunk) {
              _lastActivityAt = DateTime.now();
              return chunk;
            }));
            await req.response.close();
          } finally {
            _activeTransfers--;
            _lastActivityAt = DateTime.now();
          }
          _log('對方下載 [$type]：$fileName');
          return;
        }

        if (req.method == 'POST' && req.uri.path == '/upload') {
          _activeTransfers++;
          try {
            final targetType = (req.uri.queryParameters['type'] ?? 'rom').toLowerCase();
            if (!_allowedUploadTypes.contains(targetType)) {
              await safeDrainRequest();
              req.response.statusCode = 403;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode({
                'ok': false,
                'error': targetType == 'core'
                    ? '基於安全考量，已禁止透過 Wi-Fi 遠端上傳可執行核心'
                    : '不支援的上傳分類：$targetType',
              }));
              await req.response.close();
              return;
            }

            // queryParameters is already percent-decoded by Dart Uri; do NOT decode twice!
            final rawRel = req.uri.queryParameters['rel'] ?? '';
            final rawName = req.uri.queryParameters['name'] ??
                'upload_${DateTime.now().millisecondsSinceEpoch}.bin';
            final candidateRel = rawRel.trim().isNotEmpty ? rawRel : rawName;
            final safeRel = sanitizeRelativePath(candidateRel);
            if (safeRel.isEmpty) {
              await safeDrainRequest();
              req.response.statusCode = 400;
              req.response.write('Invalid file path');
              await req.response.close();
              return;
            }

            final allowOverwrite = req.uri.queryParameters['overwrite'] == '1' ||
                req.headers.value('x-allow-overwrite') == '1';

            var targetDir = dirForType(targetType);
            final segments = safeRel.split('/');
            var outFile = File(p.normalize(p.joinAll([targetDir.absolute.path, ...segments])));
            if (!p.isWithin(p.normalize(targetDir.absolute.path), outFile.path)) {
              await safeDrainRequest();
              req.response.statusCode = 400;
              req.response.write('Invalid target path');
              await req.response.close();
              return;
            }

            Future<void> replyFileExists() async {
              await safeDrainRequest();
              req.response.statusCode = 409;
              req.response.headers.contentType = ContentType.json;
              req.response.write(jsonEncode({
                'ok': false,
                'code': 'FILE_EXISTS',
                'file': safeRel,
                'error': '檔案已存在，需確認覆蓋',
              }));
              await req.response.close();
            }

            if (await outFile.exists() && !allowOverwrite) {
              await replyFileExists();
              return;
            }

            final stamp = DateTime.now().microsecondsSinceEpoch;
            var tempFile = File('${outFile.path}.he_tmp_$stamp');
            IOSink sink;
            try {
              await tempFile.parent.create(recursive: true);
              sink = tempFile.openWrite();
            } catch (_) {
              // Fallback to private app romsDir if Android Scoped Storage denies write
              if (targetType == 'rom' && fallbackRomsDir != null) {
                targetDir = fallbackRomsDir;
                effectiveRomsDir = fallbackRomsDir;
                outFile = File(p.normalize(p.joinAll([targetDir.absolute.path, ...segments])));
                // Re-validate containment for the fallback directory as well.
                if (!p.isWithin(p.normalize(targetDir.absolute.path), outFile.path)) {
                  await safeDrainRequest();
                  req.response.statusCode = 400;
                  req.response.write('Invalid target path');
                  await req.response.close();
                  return;
                }
                if (await outFile.exists() && !allowOverwrite) {
                  await replyFileExists();
                  return;
                }
                tempFile = File('${outFile.path}.he_tmp_$stamp');
                await tempFile.parent.create(recursive: true);
                sink = tempFile.openWrite();
              } else {
                rethrow;
              }
            }

            requestConsumed = true;
            try {
              // Refresh idle activity on every received chunk so long uploads never time out.
              await sink.addStream(req.map((chunk) {
                _lastActivityAt = DateTime.now();
                return chunk;
              }));
              await sink.flush();
            } catch (_) {
              try {
                await sink.close();
              } catch (_) {}
              try {
                if (await tempFile.exists()) await tempFile.delete();
              } catch (_) {}
              rethrow;
            }
            await sink.close();

            try {
              await AtomicFile.replace(tempFile, outFile);
            } catch (_) {
              try {
                if (await tempFile.exists()) await tempFile.delete();
              } catch (_) {}
              rethrow;
            }

            final sizeKb = ((await outFile.length()) / 1024).toStringAsFixed(1);
            _log('已接收 [$targetType]：$safeRel ($sizeKb KB)');
            try {
              onFileReceived(targetType, outFile);
            } catch (_) {}

            req.response.statusCode = 200;
            req.response.headers.contentType = ContentType.json;
            req.response.write(jsonEncode({'ok': true, 'file': safeRel}));
            await req.response.close();
            return;
          } finally {
            _activeTransfers--;
            _lastActivityAt = DateTime.now();
          }
        }

        await safeDrainRequest();
        req.response.statusCode = 404;
        await req.response.close();
      } catch (e) {
        _log('傳檔錯誤：$e');
        await safeDrainRequest();
        try {
          req.response.statusCode = 500;
          req.response.headers.contentType = ContentType.text;
          req.response.write('Server error: $e');
          await req.response.close();
        } catch (_) {}
      }
    });

    return serverUrl;
  }

  /// Remaining lockout duration for [ip], or null when not locked out.
  Duration? _lockoutRemaining(String ip) {
    final now = DateTime.now();
    final g = _globalLockedUntil;
    if (g != null) {
      if (now.isBefore(g)) return g.difference(now);
      _globalLockedUntil = null;
      _globalAuthFailures = 0;
    }
    final u = _ipLockedUntil[ip];
    if (u != null) {
      if (now.isBefore(u)) return u.difference(now);
      _ipLockedUntil.remove(ip);
      _ipAuthFailures.remove(ip);
    }
    return null;
  }

  void _recordAuthFailure(String ip) {
    final now = DateTime.now();
    final n = (_ipAuthFailures[ip] ?? 0) + 1;
    _ipAuthFailures[ip] = n;
    if (n >= _maxPerIpAuthFailures) {
      _ipLockedUntil[ip] = now.add(_authLockoutDuration);
      _log('配對碼連續錯誤，已暫時封鎖 $ip');
    }
    _globalAuthFailures++;
    if (_globalAuthFailures >= _maxGlobalAuthFailures) {
      _globalLockedUntil = now.add(_authLockoutDuration);
      _log('配對碼全域錯誤次數過多，暫時拒絕所有連線');
    }
  }

  void _startIdleWatchdog() {
    _idleTimer?.cancel();
    final tick = _idleTimeout < const Duration(seconds: 10)
        ? Duration(milliseconds: (_idleTimeout.inMilliseconds ~/ 2).clamp(50, 5000))
        : const Duration(seconds: 10);
    _idleTimer = Timer.periodic(tick, (_) async {
      if (!isRunning) {
        _idleTimer?.cancel();
        return;
      }
      if (_activeTransfers > 0) return;
      if (DateTime.now().difference(_lastActivityAt) >= _idleTimeout) {
        _log('閒置逾時，已自動關閉 Wi-Fi 傳檔伺服器');
        final cb = _onAutoStopped;
        await stop();
        cb?.call();
      }
    });
  }

  Future<void> stop() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _beaconSocket?.close();
    _beaconSocket = null;
    await _server?.close(force: true);
    _server = null;
    serverUrl = null;
    pairingCode = null;
    _log('Wi-Fi 伺服器已停止');
  }

  /// Starts listening for nearby Handheld Emulator devices broadcasting on LAN UDP 8100.
  Future<void> startDiscovery({void Function()? onChanged}) async {
    _udpSocket?.close();
    _udpSocket = null;
    try {
      _udpSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryUdpPort,
        reuseAddress: true,
      );
      _udpSocket!.broadcastEnabled = true;
      final myIp = await _detectLocalIp();
      _udpSocket!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = _udpSocket?.receive();
        if (dg == null) return;
        try {
          final msg = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
          if (msg['he_transfer'] != 1) return;
          final ip = dg.address.address;
          final port = (msg['port'] as int?) ?? defaultHttpPort;
          if (ip == myIp && port == _activePort && isRunning) return;
          _peersByKey['$ip:$port'] = DiscoveredTransferPeer(
            ip: ip,
            port: port,
            deviceName: (msg['name'] as String?) ?? '掌機模擬器裝置',
            platform: (msg['platform'] as String?) ?? '',
            seenAt: DateTime.now(),
          );
          onChanged?.call();
        } catch (_) {}
      });
    } catch (_) {}
  }

  void stopDiscovery() {
    _udpSocket?.close();
    _udpSocket = null;
  }

  Future<void> _startLanBeacon() async {
    _beaconTimer?.cancel();
    _beaconSocket?.close();
    _beaconSocket = null;
    try {
      final sender = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sender.broadcastEnabled = true;
      _beaconSocket = sender;
      _beaconTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        if (!isRunning) {
          _beaconSocket?.close();
          _beaconSocket = null;
          _beaconTimer?.cancel();
          return;
        }
        final payload = utf8.encode(jsonEncode({
          'he_transfer': 1,
          'name': _deviceLabel,
          'platform': Platform.operatingSystem,
          'port': _activePort,
        }));
        try {
          sender.send(payload, InternetAddress('255.255.255.255'), discoveryUdpPort);
        } catch (_) {}
      });
    } catch (_) {}
  }

  /// Sanitizes a relative file path (e.g. `GBA/RPG/Game.gba`) preventing directory traversal.
  static String sanitizeRelativePath(String raw) {
    final normalized = raw.replaceAll('\\', '/').trim();
    if (normalized.isEmpty) return '';
    final segments = normalized
        .split('/')
        .map((seg) => seg.trim().replaceAll(RegExp(r'[<>:"|?*\x00-\x1F]'), '_'))
        .where((seg) => seg.isNotEmpty && seg != '.' && seg != '..')
        .toList();
    if (segments.isEmpty) return '';
    return segments.join('/');
  }

  /// Groups remote files by their parent folder for one-tap folder pulling.
  static List<RemoteTransferFolder> groupRemoteFolders(List<RemoteTransferFile> files) {
    final map = <String, List<RemoteTransferFile>>{};
    for (final f in files) {
      map.putIfAbsent(f.folderPath, () => <RemoteTransferFile>[]).add(f);
    }
    final result = map.entries.map((e) {
      final total = e.value.fold<int>(0, (acc, item) => acc + item.sizeBytes);
      return RemoteTransferFolder(
        folderPath: e.key,
        files: e.value,
        totalBytes: total,
      );
    }).toList();
    result.sort((a, b) {
      if (a.folderPath.isEmpty && b.folderPath.isNotEmpty) return 1;
      if (b.folderPath.isEmpty && a.folderPath.isNotEmpty) return -1;
      return a.folderPath.compareTo(b.folderPath);
    });
    return result;
  }

  /// Sends a local file directly to another Handheld Emulator device over Wi-Fi LAN.
  /// When [relativePath] is provided (e.g. `GBA/Pokemon.gba`), subfolder structure is preserved.
  /// Requires [pairingCode] displayed on the receiving device. If the file already exists on the
  /// receiver and [allowOverwrite] is false, [onConfirmOverwrite] is invoked before replacing.
  Future<({bool ok, String message})> sendFileToPeer({
    required String baseUrl,
    required String targetType,
    required File file,
    String? relativePath,
    String pairingCode = '',
    bool allowOverwrite = false,
    Future<bool> Function(String relativePath)? onConfirmOverwrite,
  }) async {
    if (!await file.exists()) {
      return (ok: false, message: '找不到本機檔案：${file.path}');
    }
    final cleanBase = _normalizeBaseUrl(baseUrl);
    final fileName = p.basename(file.path);
    final safeRel =
        relativePath != null && relativePath.trim().isNotEmpty ? sanitizeRelativePath(relativePath) : '';
    final label = safeRel.isNotEmpty ? safeRel : fileName;
    final relParam = safeRel.isNotEmpty ? '&rel=${Uri.encodeComponent(safeRel)}' : '';

    Future<http.StreamedResponse> postOnce(bool overwrite) async {
      final owParam = overwrite ? '&overwrite=1' : '';
      final uri = Uri.parse(
        '$cleanBase/upload?type=${Uri.encodeComponent(targetType)}&name=${Uri.encodeComponent(fileName)}$relParam$owParam',
      );
      final client = http.Client();
      try {
        final req = http.StreamedRequest('POST', uri);
        if (pairingCode.trim().isNotEmpty) {
          req.headers['X-Pairing-Code'] = pairingCode.trim();
        }
        if (overwrite) {
          req.headers['X-Allow-Overwrite'] = '1';
        }
        req.contentLength = await file.length();
        final sendFuture = client.send(req);
        await file.openRead().pipe(req.sink);
        final resp = await sendFuture;
        // Consume response body before closing client
        await resp.stream.drain<void>();
        return resp;
      } finally {
        client.close();
      }
    }

    try {
      var resp = await postOnce(allowOverwrite);
      if (resp.statusCode == 409 && !allowOverwrite && onConfirmOverwrite != null) {
        final confirmed = await onConfirmOverwrite(label);
        if (!confirmed) {
          return (ok: false, message: '已略過既有檔案：$label');
        }
        resp = await postOnce(true);
      }
      if (resp.statusCode == 200) {
        _log('已傳送至 $cleanBase [$targetType]：$label');
        return (ok: true, message: '已成功傳送：$label');
      }
      if (resp.statusCode == 401) {
        return (ok: false, message: '配對碼錯誤或未輸入 (HTTP 401)');
      }
      if (resp.statusCode == 429) {
        return (ok: false, message: _lockedOutMessage(resp.headers));
      }
      if (resp.statusCode == 403) {
        return (ok: false, message: '對方拒絕上傳此分類（核心禁止遠端上傳，HTTP 403）');
      }
      if (resp.statusCode == 409) {
        return (ok: false, message: '對方已存在同名檔案，未確認覆蓋 (HTTP 409)：$label');
      }
      return (ok: false, message: '對方回應錯誤 (HTTP ${resp.statusCode})');
    } catch (e) {
      return (ok: false, message: '無法連線至 $cleanBase：$e');
    }
  }

  /// Recursively sends an entire local folder (including all nested subfolders & files)
  /// to a peer Handheld Emulator device over Wi-Fi LAN.
  Future<({bool ok, int sent, int failed, int total, String message})> sendFolderToPeer({
    required String baseUrl,
    required String targetType,
    required Directory folder,
    String pairingCode = '',
    bool allowOverwrite = false,
    Future<bool> Function(String relativePath)? onConfirmOverwrite,
    bool includeFolderName = true,
    bool Function()? shouldCancel,
    void Function(int done, int total, String currentRel)? onProgress,
  }) async {
    if (!await folder.exists()) {
      return (ok: false, sent: 0, failed: 0, total: 0, message: '找不到指定資料夾：${folder.path}');
    }
    final rootName = p.basename(folder.path);
    final items = <({File file, String relativePath})>[];
    final queue = <Directory>[folder];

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
          final relInside = p.relative(entity.path, from: folder.path).replaceAll('\\', '/');
          final rel = includeFolderName && rootName.isNotEmpty ? '$rootName/$relInside' : relInside;
          items.add((file: entity, relativePath: rel));
        }
      }
    }

    items.sort((a, b) => a.relativePath.compareTo(b.relativePath));
    return sendMappedFilesToPeer(
      baseUrl: baseUrl,
      targetType: targetType,
      items: items,
      pairingCode: pairingCode,
      allowOverwrite: allowOverwrite,
      onConfirmOverwrite: onConfirmOverwrite,
      shouldCancel: shouldCancel,
      onProgress: onProgress,
    );
  }

  /// Batch-sends a list of `(file, relativePath)` pairs (used by both local folders and Android SAF folders).
  Future<({bool ok, int sent, int failed, int total, String message})> sendMappedFilesToPeer({
    required String baseUrl,
    required String targetType,
    required List<({File file, String relativePath})> items,
    String pairingCode = '',
    bool allowOverwrite = false,
    Future<bool> Function(String relativePath)? onConfirmOverwrite,
    bool Function()? shouldCancel,
    void Function(int done, int total, String currentRel)? onProgress,
  }) async {
    if (items.isEmpty) {
      return (ok: false, sent: 0, failed: 0, total: 0, message: '選取的資料夾內沒有可傳送的檔案');
    }

    var sent = 0;
    var failed = 0;
    var done = 0;
    for (final item in items) {
      if (shouldCancel?.call() == true) break;
      onProgress?.call(done, items.length, item.relativePath);
      final res = await sendFileToPeer(
        baseUrl: baseUrl,
        targetType: targetType,
        file: item.file,
        relativePath: item.relativePath,
        pairingCode: pairingCode,
        allowOverwrite: allowOverwrite,
        onConfirmOverwrite: onConfirmOverwrite,
      );
      if (res.ok) {
        sent++;
      } else {
        failed++;
      }
      done++;
      onProgress?.call(done, items.length, item.relativePath);
    }

    final canceled = shouldCancel?.call() == true;
    final msg = canceled
        ? '已停止資料夾傳送：成功 $sent / ${items.length} 個${failed > 0 ? "，失敗 $failed 個" : ""}'
        : '資料夾批次傳送完成：成功 $sent / ${items.length} 個${failed > 0 ? "，失敗 $failed 個" : ""}';
    return (
      ok: sent > 0 && failed == 0 && !canceled,
      sent: sent,
      failed: failed,
      total: items.length,
      message: msg,
    );
  }

  /// Lists files hosted on a peer Handheld Emulator device for pulling (PC <-> Phone).
  Future<({bool ok, List<RemoteTransferFile> files, String message})> fetchPeerFiles({
    required String baseUrl,
    required String targetType,
    String pairingCode = '',
  }) async {
    final cleanBase = _normalizeBaseUrl(baseUrl);
    try {
      final headers = <String, String>{};
      if (pairingCode.trim().isNotEmpty) {
        headers['X-Pairing-Code'] = pairingCode.trim();
      }
      final resp = await http
          .get(
            Uri.parse('$cleanBase/api/files?type=${Uri.encodeComponent(targetType)}'),
            headers: headers,
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode == 401) {
        return (ok: false, files: const <RemoteTransferFile>[], message: '配對碼錯誤或未輸入 (HTTP 401)');
      }
      if (resp.statusCode != 200) {
        return (ok: false, files: const <RemoteTransferFile>[], message: 'HTTP ${resp.statusCode}');
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final list = ((data['files'] as List?) ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(
            (m) => RemoteTransferFile(
              type: (m['type'] as String?) ?? targetType,
              relativePath: (m['rel'] as String?) ?? '',
              name: (m['name'] as String?) ?? '',
              sizeBytes: (m['size'] as int?) ?? 0,
            ),
          )
          .toList();
      final folderCount = groupRemoteFolders(list).length;
      return (
        ok: true,
        files: list,
        message: '找到 ${list.length} 個檔案（分佈於 $folderCount 個資料夾）',
      );
    } catch (e) {
      return (ok: false, files: const <RemoteTransferFile>[], message: '連線失敗：$e');
    }
  }

  /// Downloads (pulls) a file from a peer Handheld Emulator device into [destDir].
  /// When [preserveSubdirs] is true, preserves nested subfolder structure under [destDir].
  ///
  /// An existing local file is NEVER overwritten silently: unless [allowOverwrite] is true,
  /// [onConfirmOverwrite] is asked first (no callback = skip). The body is streamed into a
  /// `.he_pull_tmp_<stamp>` file next to the target, verified against Content-Length, and only
  /// then committed with [AtomicFile.replace]; on any failure the temp file is deleted and the
  /// existing target is left untouched.
  Future<({bool ok, File? file, String message, bool skipped})> pullFileFromPeer({
    required String baseUrl,
    required RemoteTransferFile remoteFile,
    required Directory destDir,
    String pairingCode = '',
    bool preserveSubdirs = true,
    bool allowOverwrite = false,
    Future<bool> Function(String relativePath)? onConfirmOverwrite,
  }) async {
    final cleanBase = _normalizeBaseUrl(baseUrl);
    final destRoot = p.normalize(destDir.absolute.path);
    final safeRel = preserveSubdirs
        ? sanitizeRelativePath(remoteFile.relativePath)
        : p.basename(remoteFile.name);
    final segments = safeRel.isNotEmpty ? safeRel.split('/') : <String>[p.basename(remoteFile.name)];
    final outFile = File(p.normalize(p.joinAll([destRoot, ...segments])));
    if (!p.isWithin(destRoot, outFile.path)) {
      return (ok: false, file: null, message: '無效的目標路徑：${remoteFile.relativePath}', skipped: false);
    }
    final label = segments.join('/');

    if (await outFile.exists() && !allowOverwrite) {
      final confirmed = onConfirmOverwrite != null && await onConfirmOverwrite(label);
      if (!confirmed) {
        return (ok: false, file: null, message: '本機已存在同名檔案，已略過（未覆蓋）：$label', skipped: true);
      }
    }

    final url = Uri.parse(
      '$cleanBase/download?type=${Uri.encodeComponent(remoteFile.type)}&rel=${Uri.encodeComponent(remoteFile.relativePath)}',
    );
    final client = http.Client();
    File? tempFile;
    try {
      final req = http.Request('GET', url);
      if (pairingCode.trim().isNotEmpty) {
        req.headers['X-Pairing-Code'] = pairingCode.trim();
      }
      final resp = await client.send(req);
      if (resp.statusCode == 401) {
        await resp.stream.drain<void>();
        return (ok: false, file: null, message: '配對碼錯誤或未輸入 (HTTP 401)', skipped: false);
      }
      if (resp.statusCode == 429) {
        await resp.stream.drain<void>();
        return (ok: false, file: null, message: _lockedOutMessage(resp.headers), skipped: false);
      }
      if (resp.statusCode != 200) {
        await resp.stream.drain<void>();
        return (ok: false, file: null, message: '下載失敗 (HTTP ${resp.statusCode})', skipped: false);
      }
      await outFile.parent.create(recursive: true);
      tempFile = File(p.join(
        outFile.parent.path,
        '.he_pull_tmp_${DateTime.now().microsecondsSinceEpoch}',
      ));
      final sink = tempFile.openWrite();
      var bytesWritten = 0;
      try {
        await sink.addStream(resp.stream.map((chunk) {
          bytesWritten += chunk.length;
          return chunk;
        }));
        await sink.flush();
      } finally {
        await sink.close();
      }
      final expected = resp.contentLength;
      if (expected != null && expected > 0 && bytesWritten != expected) {
        await _deleteQuietly(tempFile);
        return (
          ok: false,
          file: null,
          message: '下載不完整（預期 $expected 位元組，實際 $bytesWritten），已保留原檔：$label',
          skipped: false,
        );
      }
      await AtomicFile.replace(tempFile, outFile);
      tempFile = null;
      _log('已從 $cleanBase 拉取 [${remoteFile.type}]：${remoteFile.relativePath}');
      return (ok: true, file: outFile, message: '已下載：${remoteFile.relativePath}', skipped: false);
    } catch (e) {
      return (ok: false, file: null, message: '下載失敗：$e', skipped: false);
    } finally {
      if (tempFile != null) await _deleteQuietly(tempFile);
      client.close();
    }
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// Friendly message for an HTTP 429 (PIN brute-force lockout) from a peer.
  static String _lockedOutMessage(Map<String, String> headers) {
    final secs = int.tryParse(headers['retry-after'] ?? '');
    final wait = secs != null && secs > 0 ? '約 $secs 秒' : '一段時間';
    return '對方裝置因配對碼錯誤次數過多已暫時鎖定，請等待$wait後再試 (HTTP 429)';
  }

  /// Batch-pulls an entire remote folder (or all remote files) into [destDir]
  /// while preserving relative subfolder paths. See [pullFileFromPeer] for the
  /// overwrite-confirmation semantics.
  Future<({bool ok, int pulled, int failed, int skipped, int total, String message})>
      pullFilesFromPeer({
    required String baseUrl,
    required List<RemoteTransferFile> files,
    required Directory destDir,
    String pairingCode = '',
    bool preserveSubdirs = true,
    bool allowOverwrite = false,
    Future<bool> Function(String relativePath)? onConfirmOverwrite,
    bool Function()? shouldCancel,
    void Function(int done, int total, String currentRel)? onProgress,
    Future<void> Function(RemoteTransferFile remoteFile, File savedFile)? onFilePulled,
  }) async {
    if (files.isEmpty) {
      return (ok: false, pulled: 0, failed: 0, skipped: 0, total: 0, message: '沒有可拉取的檔案');
    }
    var pulled = 0;
    var failed = 0;
    var skipped = 0;
    var done = 0;
    for (final rf in files) {
      if (shouldCancel?.call() == true) break;
      onProgress?.call(done, files.length, rf.relativePath);
      final res = await pullFileFromPeer(
        baseUrl: baseUrl,
        remoteFile: rf,
        destDir: destDir,
        pairingCode: pairingCode,
        preserveSubdirs: preserveSubdirs,
        allowOverwrite: allowOverwrite,
        onConfirmOverwrite: onConfirmOverwrite,
      );
      if (res.ok && res.file != null) {
        pulled++;
        if (onFilePulled != null) {
          await onFilePulled(rf, res.file!);
        }
      } else if (res.skipped) {
        skipped++;
      } else {
        failed++;
      }
      done++;
      onProgress?.call(done, files.length, rf.relativePath);
    }

    final canceled = shouldCancel?.call() == true;
    final extra = '${skipped > 0 ? "，略過 $skipped 個" : ""}${failed > 0 ? "，失敗 $failed 個" : ""}';
    final msg = canceled
        ? '已停止拉取：已下載 $pulled / ${files.length} 個$extra'
        : '批次拉取完成：成功 $pulled / ${files.length} 個$extra';
    return (
      ok: (pulled > 0 || skipped > 0) && failed == 0 && !canceled,
      pulled: pulled,
      failed: failed,
      skipped: skipped,
      total: files.length,
      message: msg,
    );
  }

  static String _normalizeBaseUrl(String raw) {
    var s = raw.trim();
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'http://$s';
    }
    if (s.endsWith('/')) s = s.substring(0, s.length - 1);
    final uri = Uri.tryParse(s);
    if (uri != null && !uri.hasPort) {
      s = '$s:$defaultHttpPort';
    }
    return s;
  }

  void _log(String msg) {
    final now = DateTime.now();
    final ts =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    logs.insert(0, '[$ts] $msg');
    if (logs.length > 80) logs.removeLast();
  }

  Future<String> _detectLocalIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback &&
              (addr.address.startsWith('192.168.') ||
                  addr.address.startsWith('10.') ||
                  addr.address.startsWith('172.'))) {
            return addr.address;
          }
        }
      }
      if (interfaces.isNotEmpty && interfaces.first.addresses.isNotEmpty) {
        return interfaces.first.addresses.first.address;
      }
    } catch (_) {}
    return '127.0.0.1';
  }

  String _webManagerHtml() => '''
<!DOCTYPE html>
<html lang="zh-Hant">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>掌機模擬器 · Wi-Fi 雙向傳檔中心（支援整個資料夾互傳）</title>
<style>
  body{font-family:system-ui,-apple-system,sans-serif;background:#0e1117;color:#f3f4f6;margin:0;padding:20px;display:flex;justify-content:center}
  .wrap{max-width:720px;width:100%;display:flex;flex-direction:column;gap:16px}
  .card{background:#161b24;border:1px solid #273247;border-radius:16px;padding:20px}
  h1{margin:0 0 6px;font-size:21px;color:#60a5fa}
  h2{margin:0 0 10px;font-size:16px;color:#93c5fd}
  p{color:#9ca3af;font-size:13.5px;line-height:1.55;margin:4px 0 0}
  label{display:block;margin-top:12px;font-size:13.5px;font-weight:600}
  select,input[type=file],input[type=text]{width:100%;margin-top:6px;padding:10px;border-radius:10px;border:1px solid #374151;background:#1d2432;color:#fff;box-sizing:border-box}
  button{margin-top:12px;padding:10px 16px;border:none;border-radius:10px;background:#2563eb;color:#fff;font-size:14px;font-weight:600;cursor:pointer}
  button:hover{background:#1d4ed8}
  button.secondary{background:#0f766e}
  button.secondary:hover{background:#115e59}
  .row{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
  .pill{display:inline-block;padding:3px 10px;border-radius:999px;font-size:12px;font-weight:600;margin-top:6px}
  .ok{background:#064e3b;color:#6ee7b7}
  .err{background:#7f1d1d;color:#fca5a5}
  .folder-hdr{display:flex;justify-content:space-between;align-items:center;background:#1d2432;padding:8px 12px;border-radius:10px;margin-top:10px;font-size:13.5px;font-weight:600;color:#93c5fd}
  .folder-hdr button{margin-top:0;padding:5px 10px;font-size:12px;background:#059669}
  .file-item{display:flex;justify-content:space-between;align-items:center;padding:8px 10px;border-bottom:1px solid #242c3c;gap:10px;font-size:13px}
  .file-item a{color:#34d399;text-decoration:none;font-weight:600;white-space:nowrap}
  progress{width:100%;height:12px;margin-top:10px;display:none}
  #status{margin-top:10px;font-size:13px;color:#34d399;white-space:pre-wrap;max-height:220px;overflow:auto}
</style>
</head>
<body>
<div class="wrap">
  <div class="card">
    <h1>掌機模擬器 · Wi-Fi 雙向傳檔中心</h1>
    <p>裝置：$_deviceLabel ｜ 請先輸入對方「掌機模擬器」畫面上顯示的 6 位數一次性配對碼。連續輸錯會被暫時鎖定數分鐘。</p>
    <p>⚠ 安全提醒：此傳輸使用未加密的 HTTP（僅限區域網路），配對碼與檔案內容可能被同一 Wi-Fi 上的他人竊聽，請只在信任的私人網路使用，用畢即關閉伺服器。</p>
    <div class="row" style="margin-top:10px">
      <input id="pinInput" type="text" maxlength="12" placeholder="輸入 6 位數配對碼" style="flex:1;margin-top:0;font-family:monospace;font-size:16px;letter-spacing:2px" />
      <button style="margin-top:0" onclick="applyPin()">驗證配對碼</button>
    </div>
    <div id="connBadge" class="pill err">● 尚未驗證配對碼</div>
    <label>① 上傳到本裝置的分類（基於安全考量已停用遠端上傳核心）</label>
    <select id="type">
      <option value="rom">遊戲 ROM 檔案（上傳後自動加入我的遊戲）</option>
      <option value="save">遊戲存檔 (.state / .srm)</option>
      <option value="bios">主機 BIOS 檔案</option>
    </select>
    <label>選項 A：選擇整個資料夾批次上傳（含全部子資料夾，最省時間）</label>
    <input id="folderFiles" type="file" webkitdirectory directory multiple />
    <button class="secondary" style="width:100%" onclick="uploadList(document.getElementById('folderFiles').files)">開始上傳整個資料夾</button>
    <label>選項 B：選擇單一或多個檔案上傳</label>
    <input id="files" type="file" multiple />
    <button style="width:100%" onclick="uploadList(document.getElementById('files').files)">開始上傳選取的檔案</button>
    <progress id="prog" value="0" max="100"></progress>
    <div id="status"></div>
  </div>
  <div class="card">
    <h2>② 瀏覽並下載本裝置檔案／整個資料夾（手機 ⇄ 電腦雙向取出）</h2>
    <div class="row">
      <select id="browseType" style="flex:1;margin-top:0" onchange="loadFiles()">
        <option value="rom">本裝置遊戲 ROM</option>
        <option value="save">本裝置遊戲存檔</option>
        <option value="bios">本裝置 BIOS</option>
      </select>
      <button style="margin-top:0" onclick="loadFiles()">重新整理清單</button>
    </div>
    <div id="fileList" style="margin-top:12px">請先輸入配對碼並按「驗證配對碼」。</div>
  </div>
</div>
<script>
let currentFiles = [];
let folderKeys = [];
let lockedUntilMs = 0;
let pinRejected = false;

function escHtml(s) {
  return String(s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
}

function getPin() {
  const inp = document.getElementById('pinInput');
  return (inp ? inp.value : '').trim();
}

function authHeaders(extra) {
  return Object.assign({ 'X-Pairing-Code': getPin() }, extra || {});
}

async function applyPin() {
  const pin = getPin();
  sessionStorage.setItem('he_wifi_pin', pin);
  pinRejected = false;
  const ok = await checkConn();
  if (ok) loadFiles();
}

async function checkConn() {
  const badge = document.getElementById('connBadge');
  if (!getPin()) {
    badge.className = 'pill err';
    badge.textContent = '● 請輸入對方裝置顯示的 6 位數配對碼';
    return false;
  }
  if (Date.now() < lockedUntilMs) {
    badge.className = 'pill err';
    badge.textContent = '● 配對碼錯誤次數過多，已暫時鎖定，請約 ' + Math.ceil((lockedUntilMs - Date.now()) / 1000) + ' 秒後再試';
    return false;
  }
  try {
    const res = await fetch('/api/info', { cache: 'no-store', headers: authHeaders() });
    if (res.ok) {
      pinRejected = false;
      lockedUntilMs = 0;
      const info = await res.json();
      badge.className = 'pill ok';
      badge.textContent = '● 已驗證連線：' + (info.device || '掌機模擬器');
      return true;
    }
    if (res.status === 401) {
      pinRejected = true;
      badge.className = 'pill err';
      badge.textContent = '● 配對碼錯誤，請重新確認對方螢幕上的 6 位數配對碼（連續輸錯會被暫時鎖定）';
      return false;
    }
    if (res.status === 429) {
      const body = await res.json().catch(() => ({}));
      const secs = body.retryAfterSeconds || Number(res.headers.get('Retry-After')) || 0;
      lockedUntilMs = Date.now() + secs * 1000;
      badge.className = 'pill err';
      badge.textContent = '● 配對碼錯誤次數過多，已暫時鎖定，請約 ' + secs + ' 秒後再試';
      return false;
    }
  } catch (_) {}
  badge.className = 'pill err';
  badge.textContent = '● 連線中斷：請確認手機「掌機模擬器」仍在前景、螢幕未關閉，且伺服器已啟動';
  return false;
}

async function uploadOneWithRetry(baseUrl, file, rel, allowOverwrite) {
  let lastErr = '';
  const url = allowOverwrite ? (baseUrl + '&overwrite=1') : baseUrl;
  for (let attempt = 1; attempt <= 2; attempt++) {
    try {
      const res = await fetch(url, {
        method: 'POST',
        headers: authHeaders({
          'Content-Type': 'application/octet-stream',
          ...(allowOverwrite ? { 'X-Allow-Overwrite': '1' } : {})
        }),
        body: file,
        cache: 'no-store'
      });
      if (res.ok) return { ok: true, conflict: false, error: '' };
      if (res.status === 409) return { ok: false, conflict: true, error: '檔案已存在' };
      if (res.status === 429) {
        const secs = Number(res.headers.get('Retry-After')) || 0;
        lockedUntilMs = Date.now() + secs * 1000;
        lastErr = '配對碼錯誤次數過多，已暫時鎖定，請約 ' + secs + ' 秒後再試 (HTTP 429)';
        break;
      }
      lastErr = 'HTTP ' + res.status + ' ' + (await res.text());
      if (res.status === 401 || res.status === 403) break;
    } catch (e) {
      lastErr = String(e);
      if (attempt < 2) await new Promise(r => setTimeout(r, 600));
    }
  }
  return { ok: false, conflict: false, error: lastErr };
}

async function uploadList(fileList) {
  const files = Array.from(fileList || []);
  const type = document.getElementById('type').value;
  const st = document.getElementById('status');
  const prog = document.getElementById('prog');
  if (!files.length) { st.textContent = '請先選擇檔案或資料夾。'; return; }
  const alive = await checkConn();
  if (!alive) {
    st.textContent = '尚未通過配對碼驗證或無法連線至伺服器！請先輸入正確的 6 位數配對碼。';
    return;
  }
  prog.style.display = 'block';
  prog.max = files.length;
  prog.value = 0;
  let ok = 0, fail = 0, skipped = 0;
  let overwriteAll = false;
  const failDetails = [];
  st.textContent = '準備上傳共 ' + files.length + ' 個檔案...\\n';
  for (let i = 0; i < files.length; i++) {
    const f = files[i];
    const rel = f.webkitRelativePath && f.webkitRelativePath.length ? f.webkitRelativePath : f.name;
    st.textContent = '上傳中 (' + (i + 1) + '/' + files.length + ')：' + rel + '\\n已成功：' + ok + '，略過：' + skipped + '，失敗：' + fail;
    const baseUrl = '/upload?type=' + encodeURIComponent(type) +
      '&name=' + encodeURIComponent(f.name) +
      '&rel=' + encodeURIComponent(rel);
    let r = await uploadOneWithRetry(baseUrl, f, rel, overwriteAll);
    if (r.conflict) {
      const okOverwrite = window.confirm('目標裝置已存在「' + rel + '」，是否覆蓋既有檔案？\\n（按「取消」略過此檔案）');
      if (okOverwrite) {
        r = await uploadOneWithRetry(baseUrl, f, rel, true);
      } else {
        skipped++;
        prog.value = i + 1;
        continue;
      }
    }
    if (r.ok) ok++;
    else {
      fail++;
      if (failDetails.length < 8) failDetails.push(rel + ' -> ' + r.error);
    }
    prog.value = i + 1;
  }
  let summary = '全部上傳完成！共 ' + files.length + ' 個檔案（成功 ' + ok + '，略過 ' + skipped + '，失敗 ' + fail + '）。';
  if (failDetails.length) {
    summary += '\\n失敗原因（前幾筆）：\\n' + failDetails.join('\\n');
  }
  st.textContent = summary;
  await checkConn();
  loadFiles();
}

async function downloadFolderByIdx(idx) {
  const folderKey = idx < 0 ? '__ALL__' : folderKeys[idx];
  const type = document.getElementById('browseType').value;
  const pin = getPin();
  const items = currentFiles.filter(f => {
    const slash = f.rel.lastIndexOf('/');
    const fk = slash > 0 ? f.rel.substring(0, slash) : '';
    return folderKey === '__ALL__' || fk === folderKey;
  });
  for (const f of items) {
    const a = document.createElement('a');
    a.href = '/download?type=' + encodeURIComponent(type) +
      '&rel=' + encodeURIComponent(f.rel) +
      '&token=' + encodeURIComponent(pin);
    a.download = f.name;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    await new Promise(r => setTimeout(r, 260));
  }
}

async function loadFiles() {
  const type = document.getElementById('browseType').value;
  const box = document.getElementById('fileList');
  const pin = getPin();
  if (!pin) {
    box.textContent = '請先在上方輸入 6 位數配對碼並按「驗證配對碼」。';
    return;
  }
  box.textContent = '讀取清單中...';
  try {
    const res = await fetch('/api/files?type=' + encodeURIComponent(type), {
      cache: 'no-store',
      headers: authHeaders()
    });
    if (!res.ok) {
      if (res.status === 429) {
        const body = await res.json().catch(() => ({}));
        const secs = body.retryAfterSeconds || Number(res.headers.get('Retry-After')) || 0;
        lockedUntilMs = Date.now() + secs * 1000;
        box.textContent = '配對碼錯誤次數過多，已暫時鎖定，請約 ' + secs + ' 秒後再試。';
        return;
      }
      box.textContent = '讀取失敗 (HTTP ' + res.status + '): ' + (await res.text());
      return;
    }
    const data = await res.json();
    currentFiles = data.files || [];
    if (!currentFiles.length) {
      box.innerHTML = '<p>此分類目前尚無檔案。</p>';
      return;
    }
    const groups = {};
    for (const f of currentFiles) {
      const idx = f.rel.lastIndexOf('/');
      const fk = idx > 0 ? f.rel.substring(0, idx) : '';
      if (!groups[fk]) groups[fk] = [];
      groups[fk].push(f);
    }
    folderKeys = Object.keys(groups).sort();
    let html = '<button class="secondary" style="width:100%;margin-top:0;margin-bottom:8px" onclick="downloadFolderByIdx(-1)">一鍵批次下載全部（' + currentFiles.length + ' 個檔案）</button>';
    folderKeys.forEach((fk, idx) => {
      const arr = groups[fk];
      const label = fk ? ('資料夾：' + escHtml(fk) + '（' + arr.length + ' 個檔案）') : ('根目錄檔案（' + arr.length + ' 個檔案）');
      html += '<div class="folder-hdr"><span>' + label + '</span><button onclick="downloadFolderByIdx(' + idx + ')">下載整個資料夾</button></div>';
      html += arr.map(f => {
        const kb = f.size < 1048576 ? (f.size / 1024).toFixed(1) + ' KB' : (f.size / 1048576).toFixed(1) + ' MB';
        const href = '/download?type=' + encodeURIComponent(type) +
          '&rel=' + encodeURIComponent(f.rel) +
          '&token=' + encodeURIComponent(pin);
        return '<div class="file-item"><span>' + escHtml(f.rel) + ' (' + kb + ')</span><a href="' + href + '">下載</a></div>';
      }).join('');
    });
    box.innerHTML = html;
  } catch (e) {
    box.textContent = '讀取失敗（請確認手機螢幕未休眠、掌機模擬器 Wi-Fi 伺服器未關閉）：' + e;
  }
}

const savedPin = sessionStorage.getItem('he_wifi_pin');
if (savedPin) {
  document.getElementById('pinInput').value = savedPin;
  checkConn().then(ok => { if (ok) loadFiles(); });
} else {
  checkConn();
}
setInterval(() => { if (getPin() && !pinRejected && Date.now() >= lockedUntilMs) checkConn(); }, 5000);
</script>
</body>
</html>
''';
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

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

  String get sizeLabel {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Bidirectional Wi-Fi LAN File Transfer Service (Android Phone <-> Windows 11 PC):
/// 1) Browser Web UI (Upload to this device + Download from this device via Chrome/Edge)
/// 2) App-to-App Direct Push & Pull with automatic UDP LAN discovery (port 8100)
class LanTransferService {
  static const int defaultHttpPort = 8099;
  static const int discoveryUdpPort = 8100;

  HttpServer? _server;
  RawDatagramSocket? _udpSocket;
  RawDatagramSocket? _beaconSocket;
  Timer? _beaconTimer;

  final List<String> logs = [];
  final Map<String, DiscoveredTransferPeer> _peersByKey = {};
  String? serverUrl;
  int _activePort = defaultHttpPort;
  String _deviceLabel = _defaultDeviceLabel();

  bool get isRunning => _server != null;
  List<DiscoveredTransferPeer> get discoveredPeers {
    final now = DateTime.now();
    _peersByKey.removeWhere((_, v) => now.difference(v.seenAt).inSeconds > 15);
    return _peersByKey.values.toList();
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

  Future<String?> start({
    required Directory romsDir,
    required Directory biosDir,
    required Directory coresDir,
    Directory? savesDir,
    required void Function(String targetType, File savedFile) onFileReceived,
    int port = defaultHttpPort,
  }) async {
    if (_server != null) return serverUrl;
    await romsDir.create(recursive: true);
    await biosDir.create(recursive: true);
    await coresDir.create(recursive: true);
    final effectiveSavesDir = savesDir ?? Directory(p.join(romsDir.parent.path, 'saves'));
    await effectiveSavesDir.create(recursive: true);

    final ip = await _detectLocalIp();
    _activePort = port;
    _deviceLabel = _defaultDeviceLabel();
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port, shared: true);
    serverUrl = 'http://$ip:$port';
    _log('雙向 Wi-Fi 傳檔伺服器已啟動：$serverUrl');
    _startLanBeacon();

    Directory dirForType(String t) => switch (t) {
          'bios' => biosDir,
          'core' => coresDir,
          'save' => effectiveSavesDir,
          _ => romsDir,
        };

    _server!.listen((HttpRequest req) async {
      try {
        req.response.headers.set('Access-Control-Allow-Origin', '*');
        if (req.method == 'OPTIONS') {
          req.response.headers.set('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
          req.response.statusCode = 204;
          await req.response.close();
          return;
        }

        if (req.method == 'GET' && req.uri.path == '/') {
          req.response.headers.contentType = ContentType.html;
          req.response.write(_webManagerHtml());
          await req.response.close();
          return;
        }

        if (req.method == 'GET' && req.uri.path == '/api/info') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'app': 'handheld_emulator',
            'device': _deviceLabel,
            'platform': Platform.operatingSystem,
            'port': _activePort,
          }));
          await req.response.close();
          return;
        }

        if (req.method == 'GET' && req.uri.path == '/api/files') {
          final type = req.uri.queryParameters['type'] ?? 'rom';
          final root = dirForType(type);
          final items = <Map<String, dynamic>>[];
          if (await root.exists()) {
            await for (final entity in root.list(recursive: true, followLinks: false)) {
              if (entity is File) {
                final rel = p.relative(entity.path, from: root.path).replaceAll('\\', '/');
                final stat = await entity.stat();
                items.add({
                  'type': type,
                  'rel': rel,
                  'name': p.basename(entity.path),
                  'size': stat.size,
                });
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
          final rawRel = req.uri.queryParameters['rel'] ?? '';
          final root = dirForType(type);
          final decodedRel = Uri.decodeComponent(rawRel);
          final candidate = File(p.normalize(p.join(root.path, decodedRel)));
          if (!p.isWithin(root.path, candidate.path) || !await candidate.exists()) {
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
          await req.response.addStream(candidate.openRead());
          await req.response.close();
          _log('對方下載 [$type]：$fileName');
          return;
        }

        if (req.method == 'POST' && req.uri.path == '/upload') {
          final targetType = req.uri.queryParameters['type'] ?? 'rom';
          final rawName = req.uri.queryParameters['name'] ??
              'upload_${DateTime.now().millisecondsSinceEpoch}.bin';
          final safeName = p.basename(Uri.decodeComponent(rawName));

          final targetDir = dirForType(targetType);
          await targetDir.create(recursive: true);
          final outFile = File(p.join(targetDir.path, safeName));
          final sink = outFile.openWrite();
          await sink.addStream(req);
          await sink.flush();
          await sink.close();

          final sizeKb = ((await outFile.length()) / 1024).toStringAsFixed(1);
          _log('已接收 [$targetType]：$safeName ($sizeKb KB)');
          onFileReceived(targetType, outFile);

          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'ok': true, 'file': safeName}));
          await req.response.close();
          return;
        }

        req.response.statusCode = 404;
        await req.response.close();
      } catch (e) {
        _log('傳檔錯誤：$e');
        try {
          req.response.statusCode = 500;
          req.response.write('Error: $e');
          await req.response.close();
        } catch (_) {}
      }
    });

    return serverUrl;
  }

  Future<void> stop() async {
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _beaconSocket?.close();
    _beaconSocket = null;
    await _server?.close(force: true);
    _server = null;
    serverUrl = null;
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

  /// Sends a local file directly to another Handheld Emulator device over Wi-Fi LAN.
  Future<({bool ok, String message})> sendFileToPeer({
    required String baseUrl,
    required String targetType,
    required File file,
  }) async {
    if (!await file.exists()) {
      return (ok: false, message: '找不到本機檔案：${file.path}');
    }
    final cleanBase = _normalizeBaseUrl(baseUrl);
    final fileName = p.basename(file.path);
    final uri = Uri.parse(
      '$cleanBase/upload?type=${Uri.encodeComponent(targetType)}&name=${Uri.encodeComponent(fileName)}',
    );
    final client = http.Client();
    try {
      final req = http.StreamedRequest('POST', uri);
      req.contentLength = await file.length();
      final sendFuture = client.send(req);
      await file.openRead().pipe(req.sink);
      final resp = await sendFuture;
      if (resp.statusCode == 200) {
        _log('已傳送至 $cleanBase [$targetType]：$fileName');
        return (ok: true, message: '已成功傳送：$fileName');
      }
      return (ok: false, message: '對方回應錯誤 (HTTP ${resp.statusCode})');
    } catch (e) {
      return (ok: false, message: '無法連線至 $cleanBase：$e');
    } finally {
      client.close();
    }
  }

  /// Lists files hosted on a peer Handheld Emulator device for pulling (PC <-> Phone).
  Future<({bool ok, List<RemoteTransferFile> files, String message})> fetchPeerFiles({
    required String baseUrl,
    required String targetType,
  }) async {
    final cleanBase = _normalizeBaseUrl(baseUrl);
    try {
      final resp = await http
          .get(Uri.parse('$cleanBase/api/files?type=${Uri.encodeComponent(targetType)}'))
          .timeout(const Duration(seconds: 6));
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
      return (ok: true, files: list, message: '找到 ${list.length} 個檔案');
    } catch (e) {
      return (ok: false, files: const <RemoteTransferFile>[], message: '連線失敗：$e');
    }
  }

  /// Downloads (pulls) a file from a peer Handheld Emulator device into [destDir].
  Future<({bool ok, File? file, String message})> pullFileFromPeer({
    required String baseUrl,
    required RemoteTransferFile remoteFile,
    required Directory destDir,
  }) async {
    final cleanBase = _normalizeBaseUrl(baseUrl);
    final url = Uri.parse(
      '$cleanBase/download?type=${Uri.encodeComponent(remoteFile.type)}&rel=${Uri.encodeComponent(remoteFile.relativePath)}',
    );
    final client = http.Client();
    try {
      final resp = await client.send(http.Request('GET', url));
      if (resp.statusCode != 200) {
        return (ok: false, file: null, message: '下載失敗 (HTTP ${resp.statusCode})');
      }
      await destDir.create(recursive: true);
      final outFile = File(p.join(destDir.path, p.basename(remoteFile.name)));
      final sink = outFile.openWrite();
      await resp.stream.pipe(sink);
      _log('已從 $cleanBase 拉取 [${remoteFile.type}]：${remoteFile.name}');
      return (ok: true, file: outFile, message: '已下載：${remoteFile.name}');
    } catch (e) {
      return (ok: false, file: null, message: '下載失敗：$e');
    } finally {
      client.close();
    }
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
<title>掌機模擬器 · Wi-Fi 雙向傳檔中心</title>
<style>
  body{font-family:system-ui,-apple-system,sans-serif;background:#0e1117;color:#f3f4f6;margin:0;padding:20px;display:flex;justify-content:center}
  .wrap{max-width:680px;width:100%;display:flex;flex-direction:column;gap:16px}
  .card{background:#161b24;border:1px solid #273247;border-radius:16px;padding:20px}
  h1{margin:0 0 6px;font-size:21px;color:#60a5fa}
  h2{margin:0 0 10px;font-size:16px;color:#93c5fd}
  p{color:#9ca3af;font-size:13.5px;line-height:1.55;margin:4px 0 0}
  label{display:block;margin-top:12px;font-size:13.5px;font-weight:600}
  select,input[type=file]{width:100%;margin-top:6px;padding:10px;border-radius:10px;border:1px solid #374151;background:#1d2432;color:#fff;box-sizing:border-box}
  button{margin-top:14px;padding:10px 16px;border:none;border-radius:10px;background:#2563eb;color:#fff;font-size:14px;font-weight:600;cursor:pointer}
  button:hover{background:#1d4ed8}
  .row{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
  .file-item{display:flex;justify-content:space-between;align-items:center;padding:8px 10px;border-bottom:1px solid #242c3c;gap:10px;font-size:13px}
  .file-item a{color:#34d399;text-decoration:none;font-weight:600;white-space:nowrap}
  #status{margin-top:12px;font-size:13px;color:#34d399;white-space:pre-wrap}
</style>
</head>
<body>
<div class="wrap">
  <div class="card">
    <h1>掌機模擬器 · Wi-Fi 雙向傳檔中心</h1>
    <p>裝置：$_deviceLabel ｜ 支援「上傳檔案至本裝置」與「從本裝置下載檔案到電腦／手機」，全程走區網高速直傳。</p>
    <label>① 上傳到本裝置的分類</label>
    <select id="type">
      <option value="rom">遊戲 ROM 檔案（上傳後自動加入我的遊戲）</option>
      <option value="save">遊戲存檔 (.state / .srm)</option>
      <option value="bios">主機 BIOS 檔案</option>
      <option value="core">Libretro 核心 (.so / .dll)</option>
    </select>
    <label>選擇檔案（可多選）</label>
    <input id="files" type="file" multiple />
    <button style="width:100%" onclick="uploadAll()">開始上傳至本裝置</button>
    <div id="status"></div>
  </div>
  <div class="card">
    <h2>② 瀏覽並下載本裝置檔案（手機 ⇄ 電腦雙向取出）</h2>
    <div class="row">
      <select id="browseType" style="flex:1;margin-top:0" onchange="loadFiles()">
        <option value="rom">本裝置遊戲 ROM</option>
        <option value="save">本裝置遊戲存檔</option>
        <option value="bios">本裝置 BIOS</option>
        <option value="core">本裝置核心</option>
      </select>
      <button style="margin-top:0" onclick="loadFiles()">重新整理清單</button>
    </div>
    <div id="fileList" style="margin-top:12px">載入中...</div>
  </div>
</div>
<script>
async function uploadAll() {
  const files = document.getElementById('files').files;
  const type = document.getElementById('type').value;
  const st = document.getElementById('status');
  if (!files.length) { st.textContent = '請先選擇至少一個檔案。'; return; }
  st.textContent = '';
  for (const f of files) {
    st.textContent += '上傳中: ' + f.name + '...\\n';
    const res = await fetch('/upload?type=' + encodeURIComponent(type) + '&name=' + encodeURIComponent(f.name), {
      method: 'POST',
      body: f
    });
    if (res.ok) st.textContent += '完成: ' + f.name + '\\n';
    else st.textContent += '失敗: ' + f.name + '\\n';
  }
  loadFiles();
}
async function loadFiles() {
  const type = document.getElementById('browseType').value;
  const box = document.getElementById('fileList');
  box.textContent = '讀取清單中...';
  try {
    const res = await fetch('/api/files?type=' + encodeURIComponent(type));
    const data = await res.json();
    if (!data.files || !data.files.length) {
      box.innerHTML = '<p>此分類目前尚無檔案。</p>';
      return;
    }
    box.innerHTML = data.files.map(f => {
      const kb = f.size < 1048576 ? (f.size / 1024).toFixed(1) + ' KB' : (f.size / 1048576).toFixed(1) + ' MB';
      const href = '/download?type=' + encodeURIComponent(type) + '&rel=' + encodeURIComponent(f.rel);
      return '<div class="file-item"><span>' + f.rel + ' (' + kb + ')</span><a href="' + href + '">下載</a></div>';
    }).join('');
  } catch (e) {
    box.textContent = '讀取失敗: ' + e;
  }
}
loadFiles();
</script>
</body>
</html>
''';
}

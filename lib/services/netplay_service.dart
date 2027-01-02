import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';

enum NetplayRole {
  idle,
  host,
  client,
}

class NetplayPeer {
  NetplayPeer({
    required this.playerPort, // 0 = 1P (Host), 1 = 2P, 2 = 3P, 3 = 4P
    required this.nickname,
    required this.address,
    this.pingMs = 0,
  });

  final int playerPort;
  String nickname;
  final String address;
  int pingMs;
}

class DiscoveredLanRoom {
  DiscoveredLanRoom({
    required this.hostIp,
    required this.port,
    required this.roomName,
    required this.gameTitle,
    required this.consoleId,
    required this.playerCount,
    required this.seenAt,
  });

  final String hostIp;
  final int port;
  final String roomName;
  final String gameTitle;
  final String consoleId;
  final int playerCount;
  DateTime seenAt;
}

/// Real cross-device LAN & Direct-IP Netplay Service (Android <-> Android <-> Windows 11).
/// - TCP port 55435 (configurable): low-latency joypad bitmask sync, chat, and save-state sync.
/// - UDP port 55436: automatic LAN room discovery so nearby phones & Win11 PCs connect in 1 tap.
class NetplayService extends ChangeNotifier {
  static const int defaultTcpPort = 55435;
  static const int discoveryUdpPort = 55436;

  /// Hard limits: a peer can never make us buffer or decode unbounded data.
  static const int maxPreAuthMessageChars = 512;
  static const int maxControlMessageChars = 4096;
  static const int maxStateMessageChars = 48 * 1024 * 1024; // base64 text (~36 MiB raw)
  static const int maxStateBytes = 32 * 1024 * 1024;
  static const Duration handshakeTimeout = Duration(seconds: 5);
  static const int maxAuthFailuresPerIp = 5;
  static const Duration authLockout = Duration(minutes: 5);

  NetplayRole role = NetplayRole.idle;
  String roomName = '掌機模擬器聯網房';
  String localNickname = '玩家';
  String activeGameTitle = '';
  String activeConsoleId = '';
  String activeRomHash = '';

  /// 6-digit pairing code generated for the room the local device hosts.
  /// A joiner must present it in the handshake; nothing is accepted before that.
  String hostPairingCode = '';
  String? hostAddress;
  int tcpPort = defaultTcpPort;
  int assignedPort = 0; // 0 = 1P, 1 = 2P, 2 = 3P, 3 = 4P
  String statusMessage = '尚未連線';

  // Remote joypad bitmasks received over the network (port 0..3 -> 16-bit Libretro button mask)
  final Map<int, int> remoteJoypadMasks = {};
  final List<NetplayPeer> peers = [];
  final List<String> chatLogs = [];
  final Map<String, DiscoveredLanRoom> discoveredRooms = {};

  void Function(Uint8List stateBytes)? onReceiveStateSync;

  ServerSocket? _server;
  Socket? _clientSocket;
  final Map<int, Socket> _hostClients = {}; // port (1..3) -> Socket
  RawDatagramSocket? _udpSocket;
  Timer? _beaconTimer;
  int _lastSentLocalMask = -1;
  final Map<String, int> _authFailures = {};
  final Map<String, DateTime> _authLockedUntil = {};

  static String _generatePairingCode() =>
      (Random.secure().nextInt(900000) + 100000).toString();

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  bool _isLockedOut(String ip) {
    final until = _authLockedUntil[ip];
    if (until == null) return false;
    if (DateTime.now().isBefore(until)) return true;
    _authLockedUntil.remove(ip);
    _authFailures.remove(ip);
    return false;
  }

  void _recordAuthFailure(String ip) {
    final n = (_authFailures[ip] ?? 0) + 1;
    _authFailures[ip] = n;
    if (n >= maxAuthFailuresPerIp) {
      _authLockedUntil[ip] = DateTime.now().add(authLockout);
      _addLog('配對碼連續錯誤，已暫時封鎖 $ip');
    }
  }

  bool get isConnected => role != NetplayRole.idle;

  Future<String> detectLocalIp() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.address.startsWith('169.254.')) {
            return addr.address;
          }
        }
      }
    } catch (_) {}
    return '127.0.0.1';
  }

  /// Starts hosting a multiplayer room on [port] (1P = Host, accepts 2P..4P).
  Future<({bool ok, String message})> startHost({
    required String nickname,
    required String room,
    String gameTitle = '',
    String consoleId = '',
    String romHash = '',
    int port = defaultTcpPort,
  }) async {
    await disconnect();
    localNickname = nickname.trim().isEmpty ? '房主 1P' : nickname.trim();
    roomName = room.trim().isEmpty ? '掌機模擬器聯網房' : room.trim();
    activeGameTitle = gameTitle;
    activeConsoleId = consoleId;
    activeRomHash = romHash;
    tcpPort = port;
    hostPairingCode = _generatePairingCode();
    _authFailures.clear();
    _authLockedUntil.clear();

    try {
      _server = await ServerSocket.bind(InternetAddress.anyIPv4, tcpPort, shared: true);
      hostAddress = await detectLocalIp();
      role = NetplayRole.host;
      assignedPort = 0;
      peers
        ..clear()
        ..add(NetplayPeer(playerPort: 0, nickname: localNickname, address: hostAddress!));
      remoteJoypadMasks.clear();
      statusMessage = '已建立聯網房間：$hostAddress:$tcpPort · 配對碼 $hostPairingCode（等待 2P–4P 加入）';
      _addLog('房間已啟動 ($hostAddress:$tcpPort)');

      _server!.listen(_handleIncomingClient, onError: (e) {
        _addLog('伺服器錯誤：$e');
      });

      await _startLanBeacon();
      notifyListeners();
      return (ok: true, message: statusMessage);
    } catch (e) {
      statusMessage = '建立聯網房間失敗：$e';
      notifyListeners();
      return (ok: false, message: statusMessage);
    }
  }

  void _handleIncomingClient(Socket sock) {
    final remoteAddr = sock.remoteAddress.address;
    if (_isLockedOut(remoteAddr)) {
      sock.destroy();
      return;
    }
    try {
      sock.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}

    var authed = false;
    int? slot;
    NetplayPeer? peer;
    var closed = false;
    final buf = StringBuffer();

    void kill() {
      if (closed) return;
      closed = true;
      try {
        sock.destroy();
      } catch (_) {}
    }

    // The peer has a few seconds to present the pairing code, otherwise it is dropped.
    final authTimer = Timer(handshakeTimeout, () {
      if (!authed) {
        _recordAuthFailure(remoteAddr);
        kill();
      }
    });

    void handleLine(String line) {
      if (!authed) {
        Map<String, dynamic>? msg;
        try {
          msg = jsonDecode(line) as Map<String, dynamic>;
        } catch (_) {}
        final code = msg?['code'];
        if (msg == null ||
            msg['t'] != 'hello' ||
            code is! String ||
            !_constantTimeEquals(code.trim(), hostPairingCode)) {
          _recordAuthFailure(remoteAddr);
          _sendJson(sock, {'t': 'denied', 'msg': '配對碼錯誤'});
          kill();
          return;
        }
        // Authenticated: allocate a seat.
        int? free;
        for (var p = 1; p <= 3; p++) {
          if (!_hostClients.containsKey(p)) {
            free = p;
            break;
          }
        }
        if (free == null) {
          _sendJson(sock, {'t': 'full', 'msg': '房間已滿（最多 4 人）'});
          kill();
          return;
        }
        authed = true;
        authTimer.cancel();
        _authFailures.remove(remoteAddr);
        slot = free;
        _hostClients[free] = sock;
        final nick = _cleanNick(msg['nick']) ?? '玩家 ${free + 1}P';
        peer = NetplayPeer(playerPort: free, nickname: nick, address: remoteAddr);
        peers.add(peer!);
        _addLog('${peer!.nickname} ($remoteAddr) 加入房間');
        notifyListeners();
        _sendJson(sock, {
          't': 'welcome',
          'port': free,
          'room': roomName,
          'gameTitle': activeGameTitle,
          'consoleId': activeConsoleId,
          'romHash': activeRomHash,
        });
        _broadcastPeerList();
        return;
      }
      _onHostMessage(slot!, peer!, line);
    }

    sock.cast<List<int>>().transform(utf8.decoder).listen(
      (chunk) {
        if (closed) return;
        buf.write(chunk);
        if (buf.length > (authed ? maxControlMessageChars : maxPreAuthMessageChars) * 2 &&
            !buf.toString().contains('\n')) {
          // Host-side peers only send small control messages; never buffer more.
          if (!authed) _recordAuthFailure(remoteAddr);
          kill();
          return;
        }
        final lines = buf.toString().split('\n');
        buf.clear();
        buf.write(lines.removeLast());
        final limit = authed ? maxControlMessageChars : maxPreAuthMessageChars;
        if (buf.length > limit) {
          if (!authed) _recordAuthFailure(remoteAddr);
          kill();
          return;
        }
        for (final line in lines) {
          if (line.trim().isEmpty) continue;
          if (line.length > limit) {
            if (!authed) _recordAuthFailure(remoteAddr);
            kill();
            return;
          }
          handleLine(line);
          if (closed) return;
        }
      },
      onDone: () {
        authTimer.cancel();
        closed = true;
        if (slot != null) _removeHostClient(slot!);
      },
      onError: (_) {
        authTimer.cancel();
        kill();
        if (slot != null) _removeHostClient(slot!);
      },
      cancelOnError: true,
    );
  }

  static String? _cleanNick(Object? raw) {
    if (raw is! String) return null;
    final t = raw.trim();
    if (t.isEmpty) return null;
    return t.length > 24 ? t.substring(0, 24) : t;
  }

  void _onHostMessage(int port, NetplayPeer peer, String raw) {
    try {
      final msg = jsonDecode(raw) as Map<String, dynamic>;
      switch (msg['t']) {
        case 'hello':
          final nick = _cleanNick(msg['nick']);
          if (nick != null) {
            peer.nickname = nick;
            _broadcastPeerList();
            notifyListeners();
          }
        case 'in':
          final rawMask = msg['m'];
          if (rawMask is! int) return;
          final mask = rawMask & 0xFFFFF; // Libretro joypad ids only use 16 bits
          remoteJoypadMasks[port] = mask;
          // Relay input to other peers so everyone stays in sync
          _broadcastJson({'t': 'in', 'p': port, 'm': mask}, excludePort: port);
        case 'chat':
          var text = (msg['msg'] as String?) ?? '';
          if (text.length > 300) text = text.substring(0, 300);
          if (text.isNotEmpty) {
            _addLog('${peer.nickname}: $text');
            _broadcastJson({'t': 'chat', 'from': peer.nickname, 'msg': text});
            notifyListeners();
          }
        case 'ping':
          final ts = (msg['ts'] as int?) ?? 0;
          final sock = _hostClients[port];
          if (sock != null) _sendJson(sock, {'t': 'pong', 'ts': ts});
      }
    } catch (_) {}
  }

  void _removeHostClient(int port) {
    final sock = _hostClients.remove(port);
    try {
      sock?.destroy();
    } catch (_) {}
    remoteJoypadMasks.remove(port);
    peers.removeWhere((p) => p.playerPort == port);
    _addLog('玩家 ${port + 1}P 已離開房間');
    _broadcastPeerList();
    notifyListeners();
  }

  /// Joins a remote Host room via LAN IP or Internet IP:Port.
  Future<({bool ok, String message})> joinRoom({
    required String host,
    int port = defaultTcpPort,
    required String nickname,
    required String pairingCode,
  }) async {
    await disconnect();
    localNickname = nickname.trim().isEmpty ? '客端玩家' : nickname.trim();
    tcpPort = port;
    hostAddress = host.trim();

    try {
      _clientSocket = await Socket.connect(
        hostAddress!,
        tcpPort,
        timeout: const Duration(seconds: 6),
      );
      try {
        _clientSocket!.setOption(SocketOption.tcpNoDelay, true);
      } catch (_) {}

      role = NetplayRole.client;
      statusMessage = '已連線至房主 $hostAddress:$tcpPort';
      _addLog('已連線至 $hostAddress:$tcpPort');
      _sendJson(_clientSocket!, {'t': 'hello', 'nick': localNickname, 'code': pairingCode.trim()});

      final buf = StringBuffer();
      _clientSocket!.cast<List<int>>().transform(utf8.decoder).listen(
        (chunk) {
          buf.write(chunk);
          final text = buf.toString();
          final lines = text.split('\n');
          buf.clear();
          buf.write(lines.removeLast());
          if (buf.length > maxStateMessageChars) {
            _addLog('房主訊息過大，已中斷連線');
            disconnect();
            return;
          }
          for (final line in lines) {
            if (line.trim().isEmpty) continue;
            if (line.length > maxStateMessageChars) {
              _addLog('房主訊息過大，已中斷連線');
              disconnect();
              return;
            }
            _onClientMessage(line);
          }
        },
        onDone: () {
          _addLog('與房主的連線已中斷');
          disconnect();
        },
        onError: (e) {
          _addLog('連線錯誤：$e');
          disconnect();
        },
      );

      notifyListeners();
      return (ok: true, message: statusMessage);
    } catch (e) {
      statusMessage = '無法連線至 $hostAddress:$tcpPort（$e）';
      notifyListeners();
      return (ok: false, message: statusMessage);
    }
  }

  void _onClientMessage(String raw) {
    try {
      final msg = jsonDecode(raw) as Map<String, dynamic>;
      switch (msg['t']) {
        case 'denied':
          statusMessage = (msg['msg'] as String?) ?? '配對碼錯誤';
          _addLog(statusMessage);
          disconnect();
        case 'welcome':
          final wp = msg['port'];
          assignedPort = (wp is int && wp >= 1 && wp <= 3) ? wp : 1;
          roomName = (msg['room'] as String?) ?? roomName;
          activeGameTitle = (msg['gameTitle'] as String?) ?? '';
          activeConsoleId = (msg['consoleId'] as String?) ?? '';
          activeRomHash = (msg['romHash'] as String?) ?? '';
          statusMessage = '已加入「$roomName」· 分配席位：${assignedPort + 1}P';
          _addLog(statusMessage);
          notifyListeners();
        case 'peers':
          final list = (msg['list'] as List?) ?? const [];
          peers
            ..clear()
            ..addAll(list.map((e) {
              final m = e as Map<String, dynamic>;
              return NetplayPeer(
                playerPort: (m['p'] as int?) ?? 0,
                nickname: (m['n'] as String?) ?? 'Player',
                address: (m['a'] as String?) ?? '',
              );
            }));
          notifyListeners();
        case 'in':
          final p = msg['p'];
          final m = msg['m'];
          if (p is! int || m is! int || p < 0 || p > 3) return;
          remoteJoypadMasks[p] = m & 0xFFFFF;
        case 'state':
          final b64 = (msg['b64'] as String?) ?? '';
          if (b64.isNotEmpty && b64.length <= maxStateMessageChars) {
            final bytes = base64Decode(b64);
            if (bytes.isEmpty || bytes.length > maxStateBytes) return;
            _addLog('已收到房主即時存檔同步 (${(bytes.length / 1024).toStringAsFixed(1)} KB)');
            onReceiveStateSync?.call(bytes);
            notifyListeners();
          }
        case 'chat':
          final from = (msg['from'] as String?) ?? '';
          var text = (msg['msg'] as String?) ?? '';
          if (text.length > 300) text = text.substring(0, 300);
          _addLog('$from: $text');
          notifyListeners();
        case 'full':
          statusMessage = (msg['msg'] as String?) ?? '房間已滿';
          disconnect();
      }
    } catch (_) {}
  }

  /// Sends local player's joypad bitmask when changed (zero-spam low-latency delta).
  void sendLocalInputMask(int mask) {
    if (!isConnected || mask == _lastSentLocalMask) return;
    _lastSentLocalMask = mask;
    if (role == NetplayRole.client && _clientSocket != null) {
      _sendJson(_clientSocket!, {'t': 'in', 'm': mask});
    } else if (role == NetplayRole.host) {
      _broadcastJson({'t': 'in', 'p': 0, 'm': mask});
    }
  }

  /// Host broadcasts a save-state snapshot so all joined devices synchronize immediately.
  void broadcastStateSync(Uint8List stateBytes) {
    if (role != NetplayRole.host || stateBytes.isEmpty) return;
    _broadcastJson({'t': 'state', 'b64': base64Encode(stateBytes)});
    _addLog('已推送即時存檔同步給全房 (${(stateBytes.length / 1024).toStringAsFixed(1)} KB)');
    notifyListeners();
  }

  void sendChat(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || !isConnected) return;
    if (role == NetplayRole.host) {
      _addLog('$localNickname: $trimmed');
      _broadcastJson({'t': 'chat', 'from': localNickname, 'msg': trimmed});
      notifyListeners();
    } else if (_clientSocket != null) {
      _sendJson(_clientSocket!, {'t': 'chat', 'msg': trimmed});
    }
  }

  /// Listens on UDP port 55436 to auto-discover nearby Host rooms on the same Wi-Fi LAN.
  Future<void> startLanDiscovery() async {
    discoveredRooms.clear();
    _udpSocket?.close();
    try {
      _udpSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryUdpPort,
        reuseAddress: true,
      );
      _udpSocket!.broadcastEnabled = true;
      _udpSocket!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = _udpSocket?.receive();
        if (dg == null) return;
        try {
          final msg = jsonDecode(utf8.decode(dg.data)) as Map<String, dynamic>;
          if (msg['he_netplay'] == 1) {
            final ip = dg.address.address;
            final port = (msg['port'] as int?) ?? defaultTcpPort;
            discoveredRooms['$ip:$port'] = DiscoveredLanRoom(
              hostIp: ip,
              port: port,
              roomName: (msg['room'] as String?) ?? '掌機模擬器聯網房',
              gameTitle: (msg['game'] as String?) ?? '',
              consoleId: (msg['console'] as String?) ?? '',
              playerCount: (msg['players'] as int?) ?? 1,
              seenAt: DateTime.now(),
            );
            notifyListeners();
          }
        } catch (_) {}
      });
    } catch (_) {}
  }

  Future<void> _startLanBeacon() async {
    _beaconTimer?.cancel();
    _udpSocket?.close();
    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      _udpSocket!.broadcastEnabled = true;
      _beaconTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        if (role != NetplayRole.host || _udpSocket == null) return;
        final payload = utf8.encode(jsonEncode({
          'he_netplay': 1,
          'room': roomName,
          'port': tcpPort,
          'game': activeGameTitle,
          'console': activeConsoleId,
          'players': peers.length,
        }));
        try {
          _udpSocket!.send(payload, InternetAddress('255.255.255.255'), discoveryUdpPort);
        } catch (_) {}
      });
    } catch (_) {}
  }

  void _broadcastPeerList() {
    _broadcastJson({
      't': 'peers',
      'list': peers
          .map((p) => {'p': p.playerPort, 'n': p.nickname, 'a': p.address})
          .toList(),
    });
  }

  void _broadcastJson(Map<String, dynamic> data, {int? excludePort}) {
    final encoded = '${jsonEncode(data)}\n';
    for (final entry in List<MapEntry<int, Socket>>.from(_hostClients.entries)) {
      if (excludePort != null && entry.key == excludePort) continue;
      try {
        entry.value.write(encoded);
      } catch (_) {}
    }
  }

  void _sendJson(Socket sock, Map<String, dynamic> data) {
    try {
      sock.write('${jsonEncode(data)}\n');
    } catch (_) {}
  }

  void _addLog(String line) {
    final now = DateTime.now();
    final ts =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    chatLogs.insert(0, '[$ts] $line');
    if (chatLogs.length > 60) chatLogs.removeLast();
  }

  Future<void> disconnect() async {
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _udpSocket?.close();
    _udpSocket = null;
    final clientSockets = _hostClients.values.toList();
    _hostClients.clear();
    for (final s in clientSockets) {
      try {
        s.destroy();
      } catch (_) {}
    }
    try {
      _clientSocket?.destroy();
    } catch (_) {}
    _clientSocket = null;
    try {
      await _server?.close();
    } catch (_) {}
    _server = null;

    role = NetplayRole.idle;
    assignedPort = 0;
    _lastSentLocalMask = -1;
    remoteJoypadMasks.clear();
    peers.clear();
    statusMessage = '尚未連線';
    notifyListeners();
  }
}

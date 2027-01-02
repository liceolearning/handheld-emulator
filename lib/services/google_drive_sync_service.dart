import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'secure_store.dart';

class CloudSaveEntry {
  CloudSaveEntry({
    required this.fileId,
    required this.name,
    required this.modifiedTime,
    this.sha256,
    this.size = 0,
  });

  final String fileId;
  final String name;
  final DateTime modifiedTime;
  final String? sha256;
  final int size;
}

class _ForegroundResumeWaiter with WidgetsBindingObserver {
  Completer<void>? _resumedCompleter;

  bool get isResumed {
    try {
      final state = WidgetsBinding.instance.lifecycleState;
      return state == null || state == AppLifecycleState.resumed;
    } catch (_) {
      return true;
    }
  }

  Future<void> waitForResumeOrDelay(Duration delay) async {
    if (isResumed) {
      await Future<void>.delayed(delay);
      return;
    }
    _resumedCompleter = Completer<void>();
    try {
      WidgetsBinding.instance.addObserver(this);
      await Future.any<void>([
        _resumedCompleter!.future,
        Future<void>.delayed(delay),
      ]);
    } catch (_) {
      await Future<void>.delayed(delay);
    } finally {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      _resumedCompleter = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _resumedCompleter != null &&
        !_resumedCompleter!.isCompleted) {
      _resumedCompleter!.complete();
    }
  }
}

/// Google Drive REST API v3 sync client strictly using the non-sensitive
/// `https://www.googleapis.com/auth/drive.file` scope (avoids Google CASA audit
/// and keeps Play Store & personal privacy compliance clean).
class GoogleDriveSyncService {
  static const String driveScope = 'https://www.googleapis.com/auth/drive.file';
  static const String rootFolderName = '掌機模擬器存檔';

  static const _kAccessToken = 'gdrive_access_token';
  static const _kRefreshToken = 'gdrive_refresh_token';
  static const _kExpiresAt = 'gdrive_expires_at';
  static const _kUserEmail = 'gdrive_user_email';
  static const _kRootFolderId = 'gdrive_root_folder_id';

  String? _accessToken;
  String? _refreshToken;
  DateTime? _expiresAt;
  String? _userEmail;
  String? _rootFolderId;

  bool get isSignedIn => _accessToken != null && _accessToken!.isNotEmpty;
  String? get userEmail => _userEmail;

  Future<void> loadSavedSession() async {
    final prefs = await SharedPreferences.getInstance();
    // Tokens live in the platform keystore; legacy plaintext prefs are migrated then deleted.
    _accessToken = await SecureStore.readMigrating(prefs, _kAccessToken);
    _refreshToken = await SecureStore.readMigrating(prefs, _kRefreshToken);
    final expMs = prefs.getInt(_kExpiresAt);
    _expiresAt = expMs != null ? DateTime.fromMillisecondsSinceEpoch(expMs) : null;
    _userEmail = prefs.getString(_kUserEmail);
    _rootFolderId = prefs.getString(_kRootFolderId);
  }

  Future<void> signOut() async {
    final prefs = await SharedPreferences.getInstance();
    await SecureStore.removeSecret(prefs, _kAccessToken);
    await SecureStore.removeSecret(prefs, _kRefreshToken);
    await prefs.remove(_kExpiresAt);
    await prefs.remove(_kUserEmail);
    await prefs.remove(_kRootFolderId);
    _accessToken = null;
    _refreshToken = null;
    _expiresAt = null;
    _userEmail = null;
    _rootFolderId = null;
  }

  String _generateCodeVerifier() {
    final rng = Random.secure();
    final bytes = List<int>.generate(48, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  String _codeChallengeS256(String verifier) {
    final digest = sha256.convert(utf8.encode(verifier));
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }

  /// Retries an HTTPS request when Android temporarily blocks background DNS/network
  /// (`SocketException: Failed host lookup`) while switching back from the OAuth browser.
  Future<http.Response> _retryNetworkCall(
    Future<http.Response> Function() requestFn, {
    int maxAttempts = 20,
  }) async {
    final waiter = _ForegroundResumeWaiter();
    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      // On Android, if app is still in background right after external browser callback,
      // wait briefly for the user to switch back so DNS is unblocked.
      if (Platform.isAndroid && !waiter.isResumed && attempt <= 12) {
        await waiter.waitForResumeOrDelay(const Duration(seconds: 2));
      }
      try {
        return await requestFn().timeout(const Duration(seconds: 12));
      } on SocketException catch (e) {
        lastError = e;
      } on http.ClientException catch (e) {
        lastError = e;
      } on TimeoutException catch (e) {
        lastError = e;
      }
      if (attempt < maxAttempts) {
        await waiter.waitForResumeOrDelay(const Duration(milliseconds: 1500));
      }
    }
    throw lastError ?? Exception('網路連線逾時，無法連上 Google 驗證伺服器');
  }

  /// Launches Google OAuth 2.0 PKCE browser sign-in with local loopback redirect,
  /// compatible with both Windows 11 desktop and Android devices (including Samsung One UI
  /// background network restrictions).
  Future<({bool ok, String message})> signInWithOAuth({
    required String clientId,
    String clientSecret = '',
    Future<void> Function()? onAuthCodeReceived,
  }) async {
    if (clientId.trim().isEmpty) {
      return (
        ok: false,
        message: '請先於「設定個人 Google OAuth Client ID」填入您的 Google Cloud 桌面／行動端 Client ID。',
      );
    }

    HttpServer? server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      final redirectUri = 'http://127.0.0.1:$port/oauth2callback';
      final verifier = _generateCodeVerifier();
      final challenge = _codeChallengeS256(verifier);
      final state = _generateCodeVerifier().substring(0, 16);

      final authUrl = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': clientId.trim(),
        'redirect_uri': redirectUri,
        'response_type': 'code',
        'scope': '$driveScope https://www.googleapis.com/auth/userinfo.email',
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'access_type': 'offline',
        'prompt': 'consent',
        'state': state,
      });

      // On Android, prefer inAppBrowserView (Chrome Custom Tabs) so the app stays
      // active in foreground and Android never blocks background DNS lookup.
      var launched = false;
      if (Platform.isAndroid) {
        try {
          launched = await launchUrl(authUrl, mode: LaunchMode.inAppBrowserView);
        } catch (_) {
          launched = false;
        }
      }
      if (!launched) {
        launched = await launchUrl(authUrl, mode: LaunchMode.externalApplication);
      }
      if (!launched) {
        await server.close();
        return (ok: false, message: '無法開啟瀏覽器進行 Google 授權登入。');
      }

      final completer = Completer<String?>();
      server.listen((HttpRequest req) async {
        if (req.uri.path == '/oauth2callback') {
          final code = req.uri.queryParameters['code'];
          final retState = req.uri.queryParameters['state'];
          final err = req.uri.queryParameters['error'];
          req.response.headers.contentType = ContentType.html;
          if (err != null || code == null || retState != state) {
            req.response.write(
              '<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>'
              '<body style="font-family:sans-serif;padding:32px;background:#111827;color:#f3f4f6;">'
              '<h2>授權已取消或失敗</h2><p>您可以關閉此分頁並返回「掌機模擬器」。</p></body></html>',
            );
            await req.response.close();
            if (!completer.isCompleted) completer.complete(null);
          } else {
            req.response.write(
              '<html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head>'
              '<body style="font-family:sans-serif;padding:32px;background:#111827;color:#f3f4f6;">'
              '<h2>已取得 Google 授權碼</h2>'
              '<p>請立即返回「掌機模擬器」App，系統將在返回畫面後自動完成 Google 雲端硬碟登入驗證。</p>'
              '</body></html>',
            );
            await req.response.close();
            if (!completer.isCompleted) completer.complete(code);
          }
        } else {
          req.response.statusCode = 404;
          await req.response.close();
        }
      });

      final code = await completer.future.timeout(
        const Duration(minutes: 3),
        onTimeout: () => null,
      );
      await server.close();

      if (code == null) {
        return (ok: false, message: 'Google 登入逾時或已取消。');
      }

      // Close Chrome Custom Tab if open & bring app to foreground before DNS lookup
      if (Platform.isAndroid) {
        try {
          await closeInAppWebView();
        } catch (_) {}
        if (onAuthCodeReceived != null) {
          await onAuthCodeReceived();
        }
      }

      final body = <String, String>{
        'code': code,
        'client_id': clientId.trim(),
        'redirect_uri': redirectUri,
        'grant_type': 'authorization_code',
        'code_verifier': verifier,
      };
      if (clientSecret.trim().isNotEmpty) {
        body['client_secret'] = clientSecret.trim();
      }

      final tokenResp = await _retryNetworkCall(
        () => http.post(Uri.https('oauth2.googleapis.com', '/token'), body: body),
      );
      if (tokenResp.statusCode != 200) {
        return (ok: false, message: 'Token 交換失敗 (${tokenResp.statusCode}): ${tokenResp.body}');
      }

      final data = jsonDecode(tokenResp.body) as Map<String, dynamic>;
      _accessToken = data['access_token'] as String?;
      _refreshToken = (data['refresh_token'] as String?) ?? _refreshToken;
      final expiresIn = (data['expires_in'] as int?) ?? 3600;
      _expiresAt = DateTime.now().add(Duration(seconds: expiresIn - 60));

      // Fetch user email (also resilient to transient DNS lag)
      try {
        final infoResp = await _retryNetworkCall(
          () => http.get(
            Uri.https('www.googleapis.com', '/oauth2/v2/userinfo'),
            headers: {'Authorization': 'Bearer $_accessToken'},
          ),
          maxAttempts: 4,
        );
        if (infoResp.statusCode == 200) {
          final info = jsonDecode(infoResp.body) as Map<String, dynamic>;
          _userEmail = info['email'] as String?;
        }
      } catch (_) {}

      await _persistTokens();
      await ensureRootFolder();
      return (ok: true, message: '已連接 Google 雲端硬碟 (${_userEmail ?? "OK"})');
    } catch (e) {
      await server?.close();
      final errStr = e.toString();
      if (errStr.contains('Failed host lookup') || errStr.contains('SocketException')) {
        return (
          ok: false,
          message: '無法連線至 Google 驗證伺服器（DNS 查詢失敗）。請確認手機已連網、關閉封鎖 Google 的 DNS/VPN，並在瀏覽器授權後立即切回「掌機模擬器」。\n詳細：$e',
        );
      }
      return (ok: false, message: 'Google 登入發生錯誤：$e');
    }
  }

  Future<void> _persistTokens() async {
    final prefs = await SharedPreferences.getInstance();
    if (_accessToken != null) await SecureStore.writeSecret(prefs, _kAccessToken, _accessToken!);
    if (_refreshToken != null) await SecureStore.writeSecret(prefs, _kRefreshToken, _refreshToken!);
    if (_expiresAt != null) await prefs.setInt(_kExpiresAt, _expiresAt!.millisecondsSinceEpoch);
    if (_userEmail != null) await prefs.setString(_kUserEmail, _userEmail!);
    if (_rootFolderId != null) await prefs.setString(_kRootFolderId, _rootFolderId!);
  }

  Future<bool> _ensureValidToken({
    required String clientId,
    String clientSecret = '',
  }) async {
    if (!isSignedIn) return false;
    if (_expiresAt != null && DateTime.now().isBefore(_expiresAt!)) {
      return true;
    }
    if (_refreshToken == null || clientId.trim().isEmpty) return false;

    final body = <String, String>{
      'client_id': clientId.trim(),
      'refresh_token': _refreshToken!,
      'grant_type': 'refresh_token',
    };
    if (clientSecret.trim().isNotEmpty) {
      body['client_secret'] = clientSecret.trim();
    }

    final resp = await http.post(Uri.https('oauth2.googleapis.com', '/token'), body: body);
    if (resp.statusCode != 200) return false;
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    _accessToken = data['access_token'] as String?;
    final expiresIn = (data['expires_in'] as int?) ?? 3600;
    _expiresAt = DateTime.now().add(Duration(seconds: expiresIn - 60));
    await _persistTokens();
    return isSignedIn;
  }

  Map<String, String> get _authHeaders => {
        'Authorization': 'Bearer $_accessToken',
      };

  Future<String?> _findOrCreateFolder(String name, {String? parentId}) async {
    final qParts = <String>[
      "name = '${name.replaceAll("'", "\\'")}'",
      "mimeType = 'application/vnd.google-apps.folder'",
      'trashed = false',
    ];
    if (parentId != null) {
      qParts.add("'$parentId' in parents");
    }

    final searchUri = Uri.https('www.googleapis.com', '/drive/v3/files', {
      'q': qParts.join(' and '),
      'fields': 'files(id, name)',
      'spaces': 'drive',
    });
    final resp = await http.get(searchUri, headers: _authHeaders);
    if (resp.statusCode == 200) {
      final files = (jsonDecode(resp.body)['files'] as List?) ?? const [];
      if (files.isNotEmpty) {
        return files.first['id'] as String;
      }
    }

    final meta = <String, dynamic>{
      'name': name,
      'mimeType': 'application/vnd.google-apps.folder',
    };
    if (parentId != null) meta['parents'] = [parentId];

    final createResp = await http.post(
      Uri.https('www.googleapis.com', '/drive/v3/files'),
      headers: {..._authHeaders, 'Content-Type': 'application/json'},
      body: jsonEncode(meta),
    );
    if (createResp.statusCode == 200 || createResp.statusCode == 201) {
      return (jsonDecode(createResp.body) as Map<String, dynamic>)['id'] as String?;
    }
    return null;
  }

  Future<String?> ensureRootFolder() async {
    if (!isSignedIn) return null;
    if (_rootFolderId != null) return _rootFolderId;
    _rootFolderId = await _findOrCreateFolder(rootFolderName);
    await _persistTokens();
    return _rootFolderId;
  }

  Future<String?> _ensureGameFolder(String consoleId, String gameHash) async {
    final root = await ensureRootFolder();
    if (root == null) return null;
    final consoleFolder = await _findOrCreateFolder(consoleId, parentId: root);
    if (consoleFolder == null) return null;
    return _findOrCreateFolder(gameHash, parentId: consoleFolder);
  }

  /// Uploads or updates a save file in `/掌機模擬器存檔/<consoleId>/<gameHash>/<fileName>`
  /// with its SHA-256 stored in `appProperties` for conflict detection across devices.
  Future<CloudSaveEntry?> uploadSaveFile({
    required String clientId,
    String clientSecret = '',
    required String consoleId,
    required String gameHash,
    required String fileName,
    required File localFile,
    required String fileSha256,
  }) async {
    final valid = await _ensureValidToken(clientId: clientId, clientSecret: clientSecret);
    if (!valid || !await localFile.exists()) return null;

    final gameFolderId = await _ensureGameFolder(consoleId, gameHash);
    if (gameFolderId == null) return null;

    final existing = await listGameSaves(
      clientId: clientId,
      clientSecret: clientSecret,
      consoleId: consoleId,
      gameHash: gameHash,
    );
    final match = existing.where((e) => e.name == fileName).firstOrNull;
    final bytes = await localFile.readAsBytes();

    final boundary = 'handheld_emu_boundary_${DateTime.now().millisecondsSinceEpoch}';
    final meta = <String, dynamic>{
      'name': fileName,
      'appProperties': {'sha256': fileSha256},
    };
    if (match == null) {
      meta['parents'] = [gameFolderId];
    }

    final bodyBytes = <int>[
      ...utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n'),
      ...utf8.encode(jsonEncode(meta)),
      ...utf8.encode('\r\n--$boundary\r\nContent-Type: application/octet-stream\r\n\r\n'),
      ...bytes,
      ...utf8.encode('\r\n--$boundary--\r\n'),
    ];

    final uri = match == null
        ? Uri.https('www.googleapis.com', '/upload/drive/v3/files', {
            'uploadType': 'multipart',
            'fields': 'id,name,modifiedTime,size,appProperties',
          })
        : Uri.https('www.googleapis.com', '/upload/drive/v3/files/${match.fileId}', {
            'uploadType': 'multipart',
            'fields': 'id,name,modifiedTime,size,appProperties',
          });

    final request = http.Request(match == null ? 'POST' : 'PATCH', uri)
      ..headers.addAll({
        ..._authHeaders,
        'Content-Type': 'multipart/related; boundary=$boundary',
      })
      ..bodyBytes = bodyBytes;

    final streamed = await request.send();
    final respBody = await streamed.stream.bytesToString();
    if (streamed.statusCode == 200 || streamed.statusCode == 201) {
      final json = jsonDecode(respBody) as Map<String, dynamic>;
      return CloudSaveEntry(
        fileId: json['id'] as String,
        name: json['name'] as String,
        modifiedTime: DateTime.tryParse(json['modifiedTime'] as String? ?? '') ?? DateTime.now(),
        sha256: (json['appProperties'] as Map?)?['sha256'] as String? ?? fileSha256,
        size: int.tryParse('${json['size'] ?? bytes.length}') ?? bytes.length,
      );
    }
    return null;
  }

  Future<List<CloudSaveEntry>> listGameSaves({
    required String clientId,
    String clientSecret = '',
    required String consoleId,
    required String gameHash,
  }) async {
    final valid = await _ensureValidToken(clientId: clientId, clientSecret: clientSecret);
    if (!valid) return [];

    final gameFolderId = await _ensureGameFolder(consoleId, gameHash);
    if (gameFolderId == null) return [];

    final uri = Uri.https('www.googleapis.com', '/drive/v3/files', {
      'q': "'$gameFolderId' in parents and trashed = false",
      'fields': 'files(id,name,modifiedTime,size,appProperties)',
      'spaces': 'drive',
    });
    final resp = await http.get(uri, headers: _authHeaders);
    if (resp.statusCode != 200) return [];
    final list = (jsonDecode(resp.body)['files'] as List?) ?? const [];
    return list.map((raw) {
      final m = raw as Map<String, dynamic>;
      return CloudSaveEntry(
        fileId: m['id'] as String,
        name: m['name'] as String,
        modifiedTime: DateTime.tryParse(m['modifiedTime'] as String? ?? '') ?? DateTime.now(),
        sha256: (m['appProperties'] as Map?)?['sha256'] as String?,
        size: int.tryParse('${m['size'] ?? 0}') ?? 0,
      );
    }).toList();
  }

  Future<bool> downloadSaveFile({
    required String clientId,
    String clientSecret = '',
    required String cloudFileId,
    required File destinationFile,
  }) async {
    final valid = await _ensureValidToken(clientId: clientId, clientSecret: clientSecret);
    if (!valid) return false;

    final uri = Uri.https('www.googleapis.com', '/drive/v3/files/$cloudFileId', {
      'alt': 'media',
    });
    final resp = await http.get(uri, headers: _authHeaders);
    if (resp.statusCode != 200) return false;
    await destinationFile.parent.create(recursive: true);
    await destinationFile.writeAsBytes(resp.bodyBytes, flush: true);
    return true;
  }
}

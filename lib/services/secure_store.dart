import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Thin wrapper over the platform keystore (Android Keystore / Windows DPAPI-backed storage)
/// used for OAuth tokens and the user-entered Google `client_secret`.
///
/// Values that used to live in plain `SharedPreferences` are migrated on first read and the old
/// plaintext key is deleted. If the secure store is unavailable (plugin missing, keystore error,
/// unit tests), the plaintext value is left in place rather than losing the user's login, and
/// [lastOperationSecure] reports false so callers/tests can tell.
class SecureStore {
  SecureStore._();

  /// Test hook: replace the backing implementation (return null = failure).
  @visibleForTesting
  static Future<String?> Function(String key)? debugRead;
  @visibleForTesting
  static Future<bool> Function(String key, String value)? debugWrite;
  @visibleForTesting
  static Future<void> Function(String key)? debugDelete;

  static const FlutterSecureStorage _storage = FlutterSecureStorage();
  static bool lastOperationSecure = true;

  static Future<String?> read(String key) async {
    try {
      final r = debugRead != null ? await debugRead!(key) : await _storage.read(key: key);
      lastOperationSecure = true;
      return r;
    } catch (_) {
      lastOperationSecure = false;
      return null;
    }
  }

  static Future<bool> write(String key, String value) async {
    try {
      if (debugWrite != null) {
        final ok = await debugWrite!(key, value);
        lastOperationSecure = ok;
        return ok;
      }
      await _storage.write(key: key, value: value);
      lastOperationSecure = true;
      return true;
    } catch (_) {
      lastOperationSecure = false;
      return false;
    }
  }

  static Future<void> delete(String key) async {
    try {
      if (debugDelete != null) {
        await debugDelete!(key);
      } else {
        await _storage.delete(key: key);
      }
    } catch (_) {}
  }

  /// Reads [key] from secure storage; if absent, migrates a legacy plaintext SharedPreferences
  /// value into secure storage (deleting the plaintext copy only after a verified write).
  static Future<String?> readMigrating(SharedPreferences prefs, String key) async {
    final secure = await read(key);
    if (secure != null && secure.isNotEmpty) {
      if (prefs.containsKey(key)) await prefs.remove(key);
      return secure;
    }
    final legacy = prefs.getString(key);
    if (legacy == null || legacy.isEmpty) return null;
    if (await write(key, legacy) && (await read(key)) == legacy) {
      await prefs.remove(key);
    }
    return legacy;
  }

  /// Writes to secure storage; falls back to SharedPreferences only when the keystore fails.
  static Future<void> writeSecret(SharedPreferences prefs, String key, String value) async {
    if (value.isEmpty) {
      await delete(key);
      await prefs.remove(key);
      return;
    }
    if (await write(key, value)) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, value);
    }
  }

  static Future<void> removeSecret(SharedPreferences prefs, String key) async {
    await delete(key);
    await prefs.remove(key);
  }
}

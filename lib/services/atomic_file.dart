import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _MoveFileExWNative = ffi.Int32 Function(
  ffi.Pointer<Utf16> existingFileName,
  ffi.Pointer<Utf16> newFileName,
  ffi.Uint32 flags,
);
typedef _MoveFileExWDart = int Function(
  ffi.Pointer<Utf16> existingFileName,
  ffi.Pointer<Utf16> newFileName,
  int flags,
);

/// Cross-platform atomic file replacement helper.
///
/// - On Windows: uses Win32 `MoveFileExW` with `MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH`
///   so an existing target file is NEVER deleted before replacement succeeds.
/// - On POSIX (Android/Linux/macOS): uses `rename`, which atomically replaces the target.
/// - Cross-device fallback: streams chunks instead of loading large files into RAM.
class AtomicFile {
  static const int _moveFileReplaceExisting = 0x1;
  static const int _moveFileWriteThrough = 0x8;

  static _MoveFileExWDart? _moveFileExW;
  static bool _win32Resolved = false;

  static _MoveFileExWDart? _resolveMoveFileExW() {
    if (!Platform.isWindows) return null;
    if (!_win32Resolved) {
      _win32Resolved = true;
      try {
        final k32 = ffi.DynamicLibrary.open('kernel32.dll');
        _moveFileExW = k32.lookupFunction<_MoveFileExWNative, _MoveFileExWDart>('MoveFileExW');
      } catch (_) {
        _moveFileExW = null;
      }
    }
    return _moveFileExW;
  }

  static bool _tryWindowsAtomicReplace(String tempPath, String targetPath) {
    final fn = _resolveMoveFileExW();
    if (fn == null) return false;
    final src = tempPath.toNativeUtf16();
    final dst = targetPath.toNativeUtf16();
    try {
      final rc = fn(src, dst, _moveFileReplaceExisting | _moveFileWriteThrough);
      return rc != 0;
    } finally {
      calloc.free(src);
      calloc.free(dst);
    }
  }

  /// Atomically replaces [target] with [tempFile] asynchronously.
  static Future<void> replace(File tempFile, File target) async {
    await target.parent.create(recursive: true);
    if (Platform.isWindows && _tryWindowsAtomicReplace(tempFile.path, target.path)) {
      return;
    }
    try {
      await tempFile.rename(target.path);
      return;
    } catch (_) {
      // Cross-filesystem or platform fallback: stream into a same-dir staging file then rename.
      final staged = File('${target.path}.he_stage_${DateTime.now().microsecondsSinceEpoch}');
      try {
        final sink = staged.openWrite();
        await sink.addStream(tempFile.openRead());
        await sink.flush();
        await sink.close();
        if (Platform.isWindows && _tryWindowsAtomicReplace(staged.path, target.path)) {
          try {
            if (await tempFile.exists()) await tempFile.delete();
          } catch (_) {}
          return;
        }
        await staged.rename(target.path);
        try {
          if (await tempFile.exists()) await tempFile.delete();
        } catch (_) {}
      } catch (_) {
        try {
          if (await staged.exists()) await staged.delete();
        } catch (_) {}
        rethrow;
      }
    }
  }

  /// Atomically replaces [target] with [tempFile] synchronously (used in `dispose()` / lifecycle flush).
  static void replaceSync(File tempFile, File target) {
    target.parent.createSync(recursive: true);
    if (Platform.isWindows && _tryWindowsAtomicReplace(tempFile.path, target.path)) {
      return;
    }
    try {
      tempFile.renameSync(target.path);
    } catch (_) {
      // Last-resort fallback only if rename fails across devices
      tempFile.copySync(target.path);
      try {
        if (tempFile.existsSync()) tempFile.deleteSync();
      } catch (_) {}
    }
  }
}

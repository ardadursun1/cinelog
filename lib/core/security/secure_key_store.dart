import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../database/app_database.dart';

/// OS-backed key store without extra C++ plugin dependencies:
/// - Windows: DPAPI (`CryptProtectData` / `CryptUnprotectData`) stored in
///   `tmdb_api_key.dpapi`.
/// - macOS: Keychain (`security`), falling back to `0600` file if unavailable.
/// - Linux: `secret-tool` (via stdin), falling back to `0600` file if unavailable.
class SecureKeyStore {
  SecureKeyStore._(this._reader, this._writer);

  factory SecureKeyStore.platform({
    Future<Directory> Function()? dirResolver,
  }) {
    final resolveDir = dirResolver ?? AppDatabase.dataDirectory;
    if (Platform.isWindows) {
      return SecureKeyStore._(
        () => _WindowsDpapiStore.read(resolveDir),
        (key) => _WindowsDpapiStore.write(resolveDir, key),
      );
    }
    if (Platform.isMacOS) {
      return SecureKeyStore._(
        () => _MacKeychainStore.read(resolveDir),
        (key) => _MacKeychainStore.write(resolveDir, key),
      );
    }
    return SecureKeyStore._(
      () => _LinuxSecretStore.read(resolveDir),
      (key) => _LinuxSecretStore.write(resolveDir, key),
    );
  }

  factory SecureKeyStore.inMemory([String? initial]) {
    var value = initial;
    return SecureKeyStore._(
      () async => value,
      (key) async {
        final trimmed = key?.trim();
        value = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
      },
    );
  }

  final Future<String?> Function() _reader;
  final Future<void> Function(String? key) _writer;

  Future<String?> readApiKey() => _reader();

  Future<void> writeApiKey(String? key) {
    final trimmed = key?.trim();
    return _writer((trimmed == null || trimmed.isEmpty) ? null : trimmed);
  }
}

// ---------------------------------------------------------------------------
// Windows DPAPI implementation (crypt32.dll + kernel32.dll via dart:ffi)
// ---------------------------------------------------------------------------

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _CryptProtectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Utf16Stub> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptProtectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Utf16Stub> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _CryptUnprotectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Utf16Stub>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptUnprotectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Utf16Stub>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _LocalAllocNative = Pointer<Void> Function(Uint32 uFlags, IntPtr uBytes);
typedef _LocalAllocDart = Pointer<Void> Function(int uFlags, int uBytes);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void> hMem);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void> hMem);

final class Utf16Stub extends Opaque {}

abstract final class _WindowsDpapiStore {
  static const int _cryptProtectUiForbidden = 0x01;
  static const int _lmemZeroInit = 0x0040;
  static const String _fileName = 'tmdb_api_key.dpapi';

  static final DynamicLibrary _crypt32 = DynamicLibrary.open('crypt32.dll');
  static final DynamicLibrary _kernel32 = DynamicLibrary.open('kernel32.dll');

  static final _CryptProtectDataDart _cryptProtectData = _crypt32
      .lookupFunction<_CryptProtectDataNative, _CryptProtectDataDart>(
    'CryptProtectData',
  );
  static final _CryptUnprotectDataDart _cryptUnprotectData = _crypt32
      .lookupFunction<_CryptUnprotectDataNative, _CryptUnprotectDataDart>(
    'CryptUnprotectData',
  );
  static final _LocalAllocDart _localAlloc =
      _kernel32.lookupFunction<_LocalAllocNative, _LocalAllocDart>('LocalAlloc');
  static final _LocalFreeDart _localFree =
      _kernel32.lookupFunction<_LocalFreeNative, _LocalFreeDart>('LocalFree');

  static Future<File> _keyFile(Future<Directory> Function() dirResolver) async {
    final dir = await dirResolver();
    return File(p.join(dir.path, _fileName));
  }

  static Future<String?> read(Future<Directory> Function() dirResolver) async {
    final file = await _keyFile(dirResolver);
    if (!await file.exists()) return null;
    final encrypted = await file.readAsBytes();
    if (encrypted.isEmpty) return null;
    final plainBytes = _unprotect(encrypted);
    if (plainBytes == null) return null;
    try {
      final decoded = utf8.decode(plainBytes).trim();
      return decoded.isEmpty ? null : decoded;
    } on FormatException {
      return null;
    } finally {
      plainBytes.fillRange(0, plainBytes.length, 0);
    }
  }

  static Future<void> write(
    Future<Directory> Function() dirResolver,
    String? key,
  ) async {
    final file = await _keyFile(dirResolver);
    if (key == null || key.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }
    final plainBytes = Uint8List.fromList(utf8.encode(key));
    try {
      final protectedBytes = _protect(plainBytes);
      await _writeAtomicBytes(file, protectedBytes);
    } finally {
      plainBytes.fillRange(0, plainBytes.length, 0);
    }
  }

  static Uint8List _protect(Uint8List plainBytes) {
    final inBuf = _localAlloc(_lmemZeroInit, plainBytes.length).cast<Uint8>();
    final inBlob = _localAlloc(_lmemZeroInit, sizeOf<_DataBlob>())
        .cast<_DataBlob>();
    final outBlob = _localAlloc(_lmemZeroInit, sizeOf<_DataBlob>())
        .cast<_DataBlob>();
    if (inBuf == nullptr || inBlob == nullptr || outBlob == nullptr) {
      if (inBuf != nullptr) _localFree(inBuf.cast());
      if (inBlob != nullptr) _localFree(inBlob.cast());
      if (outBlob != nullptr) _localFree(outBlob.cast());
      throw const FileSystemException('DPAPI buffer allocation failed.');
    }

    try {
      inBuf.asTypedList(plainBytes.length).setAll(0, plainBytes);
      inBlob.ref.cbData = plainBytes.length;
      inBlob.ref.pbData = inBuf;

      final ok = _cryptProtectData(
        inBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        outBlob,
      );
      if (ok == 0) {
        throw const FileSystemException('CryptProtectData failed.');
      }
      final outLen = outBlob.ref.cbData;
      final outPtr = outBlob.ref.pbData;
      final result = Uint8List.fromList(outPtr.asTypedList(outLen));
      return result;
    } finally {
      // Wipe plaintext bytes in native buffer before freeing.
      inBuf.asTypedList(plainBytes.length).fillRange(0, plainBytes.length, 0);
      if (outBlob.ref.pbData != nullptr) {
        _localFree(outBlob.ref.pbData.cast());
      }
      _localFree(inBuf.cast());
      _localFree(inBlob.cast());
      _localFree(outBlob.cast());
    }
  }

  static Uint8List? _unprotect(Uint8List encryptedBytes) {
    final inBuf =
        _localAlloc(_lmemZeroInit, encryptedBytes.length).cast<Uint8>();
    final inBlob = _localAlloc(_lmemZeroInit, sizeOf<_DataBlob>())
        .cast<_DataBlob>();
    final outBlob = _localAlloc(_lmemZeroInit, sizeOf<_DataBlob>())
        .cast<_DataBlob>();
    if (inBuf == nullptr || inBlob == nullptr || outBlob == nullptr) {
      if (inBuf != nullptr) _localFree(inBuf.cast());
      if (inBlob != nullptr) _localFree(inBlob.cast());
      if (outBlob != nullptr) _localFree(outBlob.cast());
      return null;
    }

    try {
      inBuf.asTypedList(encryptedBytes.length).setAll(0, encryptedBytes);
      inBlob.ref.cbData = encryptedBytes.length;
      inBlob.ref.pbData = inBuf;

      final ok = _cryptUnprotectData(
        inBlob,
        nullptr,
        nullptr,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        outBlob,
      );
      if (ok == 0) return null;
      final outLen = outBlob.ref.cbData;
      final outPtr = outBlob.ref.pbData;
      final result = Uint8List.fromList(outPtr.asTypedList(outLen));
      // Wipe decrypted bytes in native buffer before freeing.
      outPtr.asTypedList(outLen).fillRange(0, outLen, 0);
      return result;
    } finally {
      if (outBlob.ref.pbData != nullptr) {
        _localFree(outBlob.ref.pbData.cast());
      }
      _localFree(inBuf.cast());
      _localFree(inBlob.cast());
      _localFree(outBlob.cast());
    }
  }
}

// ---------------------------------------------------------------------------
// macOS Keychain implementation (with 0600 file fallback)
// ---------------------------------------------------------------------------

abstract final class _MacKeychainStore {
  static const String _service = 'dev.movietracker.cinelog';
  static const String _account = 'tmdb_api_key';

  static Future<String?> read(Future<Directory> Function() dirResolver) async {
    try {
      final result = await Process.run('/usr/bin/security', [
        'find-generic-password',
        '-s',
        _service,
        '-a',
        _account,
        '-w',
      ]);
      if (result.exitCode == 0) {
        final value = (result.stdout as String).trim();
        if (value.isNotEmpty) return value;
      }
    } catch (_) {}
    return _PosixFallbackStore.read(dirResolver);
  }

  static Future<void> write(
    Future<Directory> Function() dirResolver,
    String? key,
  ) async {
    if (key == null || key.isEmpty) {
      try {
        await Process.run('/usr/bin/security', [
          'delete-generic-password',
          '-s',
          _service,
          '-a',
          _account,
        ]);
      } catch (_) {}
      await _PosixFallbackStore.write(dirResolver, null);
      return;
    }

    if (key.contains('\r') || key.contains('\n')) {
      throw ArgumentError('API key must not contain newline characters');
    }

    try {
      final escapedKey = key.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
      final process = await Process.start('/usr/bin/security', ['-i']);
      process.stdin.write(
        'add-generic-password -U -s "$_service" -a "$_account" -w "$escapedKey"\n',
      );
      await process.stdin.close();
      final exitCode = await process.exitCode;
      if (exitCode == 0) {
        await _PosixFallbackStore.write(dirResolver, null);
        return;
      }
    } catch (_) {}
    await _PosixFallbackStore.write(dirResolver, key);
  }
}

// ---------------------------------------------------------------------------
// Linux secret-tool implementation (stdin secret passing + 0600 fallback)
// ---------------------------------------------------------------------------

abstract final class _LinuxSecretStore {
  static const String _attrService = 'dev.movietracker.cinelog';
  static const String _attrAccount = 'tmdb_api_key';

  static Future<String?> read(Future<Directory> Function() dirResolver) async {
    try {
      final result = await Process.run('secret-tool', [
        'lookup',
        'service',
        _attrService,
        'account',
        _attrAccount,
      ]);
      if (result.exitCode == 0) {
        final value = (result.stdout as String).trim();
        if (value.isNotEmpty) return value;
      }
    } catch (_) {}
    return _PosixFallbackStore.read(dirResolver);
  }

  static Future<void> write(
    Future<Directory> Function() dirResolver,
    String? key,
  ) async {
    if (key == null || key.isEmpty) {
      try {
        await Process.run('secret-tool', [
          'clear',
          'service',
          _attrService,
          'account',
          _attrAccount,
        ]);
      } catch (_) {}
      await _PosixFallbackStore.write(dirResolver, null);
      return;
    }

    try {
      final process = await Process.start('secret-tool', [
        'store',
        '--label=CineLog TMDB API Key',
        'service',
        _attrService,
        'account',
        _attrAccount,
      ]);
      process.stdin.write(key);
      await process.stdin.close();
      final exitCode = await process.exitCode;
      if (exitCode == 0) {
        await _PosixFallbackStore.write(dirResolver, null);
        return;
      }
    } catch (_) {}
    await _PosixFallbackStore.write(dirResolver, key);
  }
}

abstract final class _PosixFallbackStore {
  static const String _fileName = '.tmdb_key';

  static Future<File> _keyFile(Future<Directory> Function() dirResolver) async {
    final dir = await dirResolver();
    return File(p.join(dir.path, _fileName));
  }

  static Future<String?> read(Future<Directory> Function() dirResolver) async {
    final file = await _keyFile(dirResolver);
    if (!await file.exists()) return null;
    final value = (await file.readAsString()).trim();
    return value.isEmpty ? null : value;
  }

  static Future<void> write(
    Future<Directory> Function() dirResolver,
    String? key,
  ) async {
    final file = await _keyFile(dirResolver);
    if (key == null || key.isEmpty) {
      if (await file.exists()) await file.delete();
      return;
    }
    final bytes = Uint8List.fromList(utf8.encode(key));
    final tmp = File('${file.path}.tmp');
    try {
      // Create empty file and lock down permissions BEFORE writing secret bytes.
      await tmp.writeAsBytes(const [], flush: true);
      try {
        await Process.run('chmod', ['600', tmp.path]);
      } catch (_) {}
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }
}

Future<void> _writeAtomicBytes(File target, Uint8List bytes) async {
  final tmp = File('${target.path}.tmp');
  try {
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(target.path);
  } catch (_) {
    if (await tmp.exists()) {
      try {
        await tmp.delete();
      } catch (_) {}
    }
    rethrow;
  }
}

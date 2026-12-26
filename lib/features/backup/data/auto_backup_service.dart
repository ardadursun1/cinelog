import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart' as raw_sqlite;

import '../../../core/database/app_database.dart';

/// Writes atomic rolling backups to `AppData/backups/` and retains only the
/// newest [maxBackups] snapshots.
class AutoBackupService {
  AutoBackupService({
    Future<Directory> Function()? backupsDirResolver,
    this.maxBackups = 5,
  }) : _backupsDirResolver = backupsDirResolver ?? _defaultBackupsDir;

  final Future<Directory> Function() _backupsDirResolver;
  final int maxBackups;
  final Set<String> _completedUpgrades = {};

  static int _sequence = 0;

  static String _upgradeKey(File dbFile, int from, int to) =>
      '${p.normalize(dbFile.path)}|$from->$to';

  bool hasBackedUpUpgrade(File dbFile, int from, int to) =>
      _completedUpgrades.contains(_upgradeKey(dbFile, from, to));

  /// Creates a WAL-consistent snapshot via `VACUUM INTO` before Drift opens
  /// [dbFile] for a schema upgrade (`0 < user_version < targetSchemaVersion`).
  /// Falls back to an atomic file copy if `VACUUM INTO` fails.
  Future<File?> backupBeforeUpgradeIfNeeded(
    File dbFile, {
    required int targetSchemaVersion,
  }) async {
    if (!await dbFile.exists()) return null;
    if (await dbFile.length() == 0) return null;

    int userVersion = 0;
    raw_sqlite.Database? rawDb;
    try {
      rawDb = raw_sqlite.sqlite3.open(dbFile.path);
      final rs = rawDb.select('PRAGMA user_version;');
      if (rs.isNotEmpty) {
        final v = rs.first.values.first;
        if (v is int) userVersion = v;
      }

      if (userVersion <= 0 || userVersion >= targetSchemaVersion) {
        rawDb.close();
        rawDb = null;
        return null;
      }

      final dir = await _ensureDir();
      final targetPath = p.join(
        dir.path,
        'cinelog_v${userVersion}_to_v${targetSchemaVersion}_${_timestamp()}.sqlite',
      );
      final tmpFile = File('$targetPath.tmp');
      final targetFile = File(targetPath);

      try {
        final escapedTmp = tmpFile.path.replaceAll("'", "''");
        rawDb.execute("VACUUM INTO '$escapedTmp';");
        rawDb.close();
        rawDb = null;
        await tmpFile.rename(targetFile.path);
        _completedUpgrades.add(
          _upgradeKey(dbFile, userVersion, targetSchemaVersion),
        );
        await _pruneOldBackups(dir);
        return targetFile;
      } catch (_) {
        rawDb?.close();
        rawDb = null;
        if (await tmpFile.exists()) {
          try {
            await tmpFile.delete();
          } catch (_) {}
        }
        final fallback = await backupDatabaseFile(
          dbFile,
          reason: 'v${userVersion}_to_v$targetSchemaVersion',
        );
        if (fallback != null) {
          _completedUpgrades.add(
            _upgradeKey(dbFile, userVersion, targetSchemaVersion),
          );
        }
        return fallback;
      }
    } catch (_) {
      rawDb?.close();
      return null;
    }
  }

  static Future<Directory> _defaultBackupsDir() async {
    final base = await AppDatabase.dataDirectory();
    final dir = Directory(p.join(base.path, 'backups'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> _ensureDir() async {
    final dir = await _backupsDirResolver();
    await dir.create(recursive: true);
    return dir;
  }

  static String _sanitizeReason(String reason) {
    final cleaned = reason.replaceAll(RegExp(r'[^A-Za-z0-9_\-]'), '_');
    return cleaned.isEmpty ? 'backup' : cleaned;
  }

  static String _timestamp() {
    final now = DateTime.now().toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    String three(int n) => n.toString().padLeft(3, '0');
    final seq = (_sequence++ % 1000).toString().padLeft(3, '0');
    return '${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}_'
        '${three(now.millisecond)}_$seq';
  }

  /// Atomically copies [sourceDbFile] into the backups directory and prunes
  /// older backups beyond [maxBackups]. Returns `null` if [sourceDbFile] does
  /// not exist or is empty.
  Future<File?> backupDatabaseFile(
    File sourceDbFile, {
    String reason = 'upgrade',
  }) async {
    if (!await sourceDbFile.exists()) return null;
    if (await sourceDbFile.length() == 0) return null;

    final dir = await _ensureDir();
    final safeReason = _sanitizeReason(reason);
    final targetPath = p.join(
      dir.path,
      'cinelog_${safeReason}_${_timestamp()}.sqlite',
    );
    final tmpFile = File('$targetPath.tmp');
    final targetFile = File(targetPath);

    try {
      await sourceDbFile.copy(tmpFile.path);
      await tmpFile.rename(targetFile.path);
    } catch (_) {
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
      rethrow;
    }

    await _pruneOldBackups(dir);
    return targetFile;
  }

  /// Atomically writes [jsonContent] into the backups directory and prunes
  /// older backups beyond [maxBackups].
  Future<File?> backupJsonSnapshot(
    String jsonContent, {
    String reason = 'import',
  }) async {
    if (jsonContent.trim().isEmpty) return null;

    final dir = await _ensureDir();
    final safeReason = _sanitizeReason(reason);
    final targetPath = p.join(
      dir.path,
      'cinelog_${safeReason}_${_timestamp()}.json',
    );
    final tmpFile = File('$targetPath.tmp');
    final targetFile = File(targetPath);

    try {
      await tmpFile.writeAsString(jsonContent, flush: true);
      await tmpFile.rename(targetFile.path);
    } catch (_) {
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
      rethrow;
    }

    await _pruneOldBackups(dir);
    return targetFile;
  }

  /// Returns backup files sorted newest first.
  Future<List<File>> listBackups() async {
    final dir = await _ensureDir();
    final files = <File>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File && _isBackupFileName(p.basename(entity.path))) {
        files.add(entity);
      }
    }
    files.sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    return files;
  }

  static bool _isBackupFileName(String name) =>
      name.startsWith('cinelog_') &&
      (name.endsWith('.sqlite') || name.endsWith('.json'));

  Future<void> _pruneOldBackups(Directory dir) async {
    final files = await listBackups();
    if (files.length <= maxBackups) return;
    for (final old in files.skip(maxBackups)) {
      try {
        await old.delete();
      } catch (_) {}
    }
  }
}

final autoBackupServiceProvider =
    Provider<AutoBackupService>((ref) => AutoBackupService());

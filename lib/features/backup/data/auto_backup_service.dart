import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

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

  static int _sequence = 0;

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

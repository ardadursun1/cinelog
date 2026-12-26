import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../features/backup/data/auto_backup_service.dart';
import '../../features/library/domain/watch_status.dart';
import '../models/media_type.dart';
import '../settings/app_settings_providers.dart';
import 'settings_dao.dart';
import 'tables.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [
    LibraryItems,
    ItemGenres,
    TvSeasons,
    WatchedEpisodes,
    AppSettings,
    ItemPeople,
    WatchLogs,
    CustomLists,
    CustomListItems,
    ItemTags,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(
    super.executor, {
    this.dbFile,
    this.autoBackup,
  });

  static const String fileName = 'movie_tracker.sqlite';

  final File? dbFile;
  final AutoBackupService? autoBackup;

  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await _createIndexes();
        },
        onUpgrade: (m, from, to) async {
          final file = dbFile;
          if (file != null &&
              !(autoBackup?.hasBackedUpUpgrade(file, from, to) ?? false)) {
            await autoBackup?.backupDatabaseFile(
              file,
              reason: 'v${from}_to_v$to',
            );
          }

          if (from < 2) {
            await m.addColumn(libraryItems, libraryItems.runtimeMinutes);
          }

          if (from < 3) {
            await m.addColumn(libraryItems, libraryItems.isFavorite);
            await m.addColumn(libraryItems, libraryItems.backdropPath);
            await m.addColumn(libraryItems, libraryItems.rewatchCount);
            await m.addColumn(libraryItems, libraryItems.nextAirDate);
            await m.addColumn(libraryItems, libraryItems.seriesStatus);
            await m.addColumn(tvSeasons, tvSeasons.airDate);

            await m.createTable(itemPeople);
            await m.createTable(watchLogs);
            await m.createTable(customLists);
            await m.createTable(customListItems);
            await m.createTable(itemTags);

            await _migrateFavoritesFromSettings();
          }

          await _createIndexes();
        },
        beforeOpen: (details) async {
          await customStatement('PRAGMA foreign_keys = ON');
          await customStatement('PRAGMA journal_mode = WAL');
          await customStatement('PRAGMA synchronous = NORMAL');
        },
      );

  Future<void> _migrateFavoritesFromSettings() async {
    final row = await customSelect(
      'SELECT value FROM app_settings WHERE name = ?1',
      variables: [Variable.withString(SettingKeys.favoriteTitles)],
    ).getSingleOrNull();
    final raw = row?.readNullable<String>('value');
    if (raw != null && raw.isNotEmpty) {
      final keys = parseFavoriteTitleKeys(raw);
      for (final key in keys) {
        await customStatement(
          'UPDATE library_items SET is_favorite = 1 '
          'WHERE tmdb_id = ?1 AND media_type = ?2',
          [key.tmdbId, key.mediaType.name],
        );
      }
    }
    await customStatement(
      'DELETE FROM app_settings WHERE name = ?1',
      [SettingKeys.favoriteTitles],
    );
  }

  Future<void> _createIndexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_library_items_status '
      'ON library_items (status)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_library_items_added_at '
      'ON library_items (added_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_library_items_favorite '
      'ON library_items (is_favorite)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_watch_logs_item_date '
      'ON watch_logs (item_id, watched_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_item_tags_tag '
      'ON item_tags (tag)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_item_people_person '
      'ON item_people (person_id)',
    );
  }

  static Future<Directory> dataDirectory() async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return dir;
  }

  static Future<File> defaultDatabaseFile() async {
    final dir = await dataDirectory();
    return File(p.join(dir.path, fileName));
  }

  static QueryExecutor openFile(File file) =>
      NativeDatabase.createInBackground(file);

  static QueryExecutor openDefault() => LazyDatabase(() async {
        final file = await defaultDatabaseFile();
        return openFile(file);
      });
}

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final autoBackup = ref.watch(autoBackupServiceProvider);
  final executor = LazyDatabase(() async {
    final file = await AppDatabase.defaultDatabaseFile();
    await autoBackup.backupBeforeUpgradeIfNeeded(file, targetSchemaVersion: 3);
    return AppDatabase.openFile(file);
  });
  final db = AppDatabase(executor, autoBackup: autoBackup);
  ref.onDispose(db.close);
  return db;
});

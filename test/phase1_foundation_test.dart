import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_tracker/core/database/app_database.dart';
import 'package:movie_tracker/core/database/settings_dao.dart';
import 'package:movie_tracker/core/models/media_type.dart';
import 'package:movie_tracker/core/models/title_summary.dart';
import 'package:movie_tracker/core/network/tmdb_models.dart';
import 'package:movie_tracker/core/security/secure_key_store.dart';
import 'package:movie_tracker/core/settings/app_settings_providers.dart';
import 'package:movie_tracker/features/backup/data/auto_backup_service.dart';
import 'package:movie_tracker/features/backup/data/backup_codec.dart';
import 'package:movie_tracker/features/backup/data/backup_service.dart';
import 'package:movie_tracker/features/library/data/library_dao.dart';
import 'package:movie_tracker/features/library/domain/watch_status.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart' as raw_sqlite;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Phase 1 — Schema v3 migration, SecureKeyStore, AutoBackup & Codec v2',
      () {
    test('migrates v2 SQLite database to v3 preserving favorites and creating '
        'new tables + auto backup', () async {
      final tempDir = await Directory.systemTemp.createTemp('cinelog_mig_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      final dbFile = File(p.join(tempDir.path, 'movie_tracker.sqlite'));
      final backupDir = Directory(p.join(tempDir.path, 'backups'));

      // Build a genuine schema v2 SQLite database.
      final rawDb = raw_sqlite.sqlite3.open(dbFile.path);
      rawDb.execute('''
        CREATE TABLE library_items (
          id INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT,
          tmdb_id INTEGER NOT NULL,
          media_type TEXT NOT NULL,
          title TEXT NOT NULL,
          original_title TEXT NOT NULL DEFAULT '',
          poster_path TEXT NULL,
          overview TEXT NOT NULL DEFAULT '',
          release_year INTEGER NULL,
          runtime_minutes INTEGER NULL,
          status TEXT NOT NULL,
          user_rating INTEGER NULL CHECK (user_rating BETWEEN 1 AND 10),
          note TEXT NULL,
          added_at INTEGER NOT NULL,
          updated_at INTEGER NOT NULL,
          watched_at INTEGER NULL,
          UNIQUE (tmdb_id, media_type)
        );
        CREATE TABLE item_genres (
          item_id INTEGER NOT NULL REFERENCES library_items (id) ON DELETE CASCADE,
          genre_id INTEGER NOT NULL,
          genre_name TEXT NOT NULL,
          PRIMARY KEY (item_id, genre_id)
        );
        CREATE TABLE tv_seasons (
          item_id INTEGER NOT NULL REFERENCES library_items (id) ON DELETE CASCADE,
          season_number INTEGER NOT NULL,
          episode_count INTEGER NOT NULL,
          name TEXT NOT NULL DEFAULT '',
          PRIMARY KEY (item_id, season_number)
        );
        CREATE TABLE watched_episodes (
          item_id INTEGER NOT NULL REFERENCES library_items (id) ON DELETE CASCADE,
          season_number INTEGER NOT NULL,
          episode_number INTEGER NOT NULL,
          watched_at INTEGER NOT NULL,
          PRIMARY KEY (item_id, season_number, episode_number)
        );
        CREATE TABLE app_settings (
          name TEXT NOT NULL PRIMARY KEY,
          value TEXT NOT NULL
        );
        INSERT INTO library_items
          (tmdb_id, media_type, title, status, added_at, updated_at)
        VALUES
          (550, 'movie', 'Fight Club', 'watched', 1700000000, 1700000000);
        INSERT INTO library_items
          (tmdb_id, media_type, title, status, added_at, updated_at)
        VALUES
          (1396, 'tv', 'Breaking Bad', 'watching', 1700000000, 1700000000);
        INSERT INTO app_settings (name, value)
        VALUES ('favorite_titles', 'movie:550');
        PRAGMA user_version = 2;
      ''');
      rawDb.close();

      final autoBackup = AutoBackupService(
        backupsDirResolver: () async => backupDir,
        maxBackups: 5,
      );
      final db = AppDatabase(
        NativeDatabase(dbFile),
        dbFile: dbFile,
        autoBackup: autoBackup,
      );
      addTearDown(db.close);

      final items = await db.select(db.libraryItems).get();
      expect(items, hasLength(2));

      final fightClub = items.firstWhere((e) => e.tmdbId == 550);
      final breakingBad = items.firstWhere((e) => e.tmdbId == 1396);
      expect(fightClub.isFavorite, isTrue);
      expect(breakingBad.isFavorite, isFalse);
      expect(fightClub.rewatchCount, 0);

      // Legacy favorite_titles row should be removed from app_settings.
      final legacyFav =
          await SettingsDao(db).watch(SettingKeys.favoriteTitles).first;
      expect(legacyFav, isNull);

      // Auto-backup created before upgrade.
      final backups = await autoBackup.listBackups();
      expect(backups, hasLength(1));
      expect(p.basename(backups.single.path), contains('v2_to_v3'));

      // Verify new tables are usable.
      final listId = await db.into(db.customLists).insert(
            CustomListsCompanion.insert(
              name: 'Favori Bilim Kurgu',
              createdAt: DateTime(2026, 1, 1),
            ),
          );
      await db.into(db.customListItems).insert(
            CustomListItemsCompanion.insert(
              listId: listId,
              itemId: fightClub.id,
              addedAt: DateTime(2026, 1, 1),
            ),
          );
      await db.into(db.itemTags).insert(
            ItemTagsCompanion.insert(itemId: fightClub.id, tag: 'kült'),
          );
      await db.into(db.watchLogs).insert(
            WatchLogsCompanion.insert(
              itemId: fightClub.id,
              watchedAt: DateTime(2026, 1, 2),
              userRating: const Value(10),
              note: const Value('İkinci izleme'),
              isRewatch: const Value(true),
            ),
          );
      await db.into(db.itemPeople).insert(
            ItemPeopleCompanion.insert(
              itemId: fightClub.id,
              personId: 7467,
              name: 'David Fincher',
              role: 'Director',
            ),
          );

      final logs = await db.select(db.watchLogs).get();
      expect(logs, hasLength(1));
      expect(logs.single.isRewatch, isTrue);
    });

    test('AutoBackupService rotates snapshots to keep newest 5', () async {
      final tempDir = await Directory.systemTemp.createTemp('cinelog_rot_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final service = AutoBackupService(
        backupsDirResolver: () async => tempDir,
        maxBackups: 5,
      );

      for (var i = 1; i <= 7; i++) {
        await service.backupJsonSnapshot('{"n":$i}', reason: 'test_$i');
      }

      final remaining = await service.listBackups();
      expect(remaining, hasLength(5));
      expect(await remaining.first.readAsString(), '{"n":7}');
      expect(await remaining.last.readAsString(), '{"n":3}');
    });

    test('SecureKeyStore migrates legacy plaintext SQLite key and wipes row',
        () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final memoryStore = SecureKeyStore.inMemory();

      await SettingsDao(db).write(SettingKeys.tmdbApiKey, 'LEGACY_PLAIN_KEY');

      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(memoryStore),
        ],
      );
      addTearDown(container.dispose);

      final loaded = await container.read(storedApiKeyProvider.future);
      expect(loaded, 'LEGACY_PLAIN_KEY');
      expect(await memoryStore.readApiKey(), 'LEGACY_PLAIN_KEY');
      expect(
        await SettingsDao(db).watch(SettingKeys.tmdbApiKey).first,
        isNull,
      );

      await container.read(storedApiKeyProvider.notifier).saveKey('NEW_KEY_99');
      expect(await memoryStore.readApiKey(), 'NEW_KEY_99');
      expect(
        await SettingsDao(db).watch(SettingKeys.tmdbApiKey).first,
        isNull,
      );
    });

    if (Platform.isWindows) {
      test('Windows DPAPI SecureKeyStore encrypts on disk and round-trips',
          () async {
        final tempDir = await Directory.systemTemp.createTemp('cinelog_dpapi_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });
        final store = SecureKeyStore.platform(dirResolver: () async => tempDir);

        expect(await store.readApiKey(), isNull);
        await store.writeApiKey('MY_SUPER_SECRET_TMDB_KEY');
        expect(await store.readApiKey(), 'MY_SUPER_SECRET_TMDB_KEY');

        final dpapiFile = File(p.join(tempDir.path, 'tmdb_api_key.dpapi'));
        expect(await dpapiFile.exists(), isTrue);
        final rawBytes = await dpapiFile.readAsBytes();
        expect(
          String.fromCharCodes(rawBytes).contains('MY_SUPER_SECRET_TMDB_KEY'),
          isFalse,
        );

        await store.writeApiKey(null);
        expect(await store.readApiKey(), isNull);
        expect(await dpapiFile.exists(), isFalse);
      });
    }

    test('BackupCodec decodes v1 backups and round-trips v2 fields', () async {
      final v1Json = jsonEncode({
        'app': 'movie_tracker',
        'schemaVersion': 1,
        'exportedAt': '2025-01-01T00:00:00.000Z',
        'items': [
          {
            'tmdbId': 550,
            'mediaType': 'movie',
            'title': 'Fight Club',
            'status': 'watched',
            'userRating': 9,
            'isFavorite': true,
          },
        ],
      });
      final decodedV1 = BackupCodec.decode(v1Json);
      expect(decodedV1.schemaVersion, 1);
      expect(decodedV1.errors, isEmpty);
      expect(decodedV1.items.single.isFavorite, isTrue);

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = LibraryDao(db);

      final id = await dao.add(
        const TitleSummary(
          tmdbId: 27205,
          mediaType: MediaType.movie,
          title: 'Inception',
          releaseYear: 2010,
          genres: [Genre(878, 'Bilim Kurgu')],
        ),
        WatchStatus.onHold,
        isFavorite: true,
      );
      await db.into(db.itemTags).insert(
            ItemTagsCompanion.insert(itemId: id, tag: 'nolan'),
          );
      await db.into(db.watchLogs).insert(
            WatchLogsCompanion.insert(
              itemId: id,
              watchedAt: DateTime(2026, 2, 10),
              userRating: const Value(9),
              note: const Value('IMAX'),
              isRewatch: const Value(true),
            ),
          );
      await db.into(db.itemPeople).insert(
            ItemPeopleCompanion.insert(
              itemId: id,
              personId: 525,
              name: 'Christopher Nolan',
              role: 'Director',
              profilePath: const Value('/nolan.jpg'),
            ),
          );
      final listId = await db.into(db.customLists).insert(
            CustomListsCompanion.insert(
              name: 'Mind-Bending',
              createdAt: DateTime(2026, 2, 1),
            ),
          );
      await db.into(db.customListItems).insert(
            CustomListItemsCompanion.insert(
              listId: listId,
              itemId: id,
              addedAt: DateTime(2026, 2, 1),
            ),
          );

      final backupDir = await Directory.systemTemp.createTemp('cinelog_bak_');
      addTearDown(() async {
        if (await backupDir.exists()) await backupDir.delete(recursive: true);
      });
      final autoBackup = AutoBackupService(
        backupsDirResolver: () async => backupDir,
      );

      final exported = await BackupService(db, autoBackup).exportJson();
      expect(exported, contains('"schemaVersion": 2'));

      final db2 = AppDatabase(NativeDatabase.memory());
      addTearDown(db2.close);
      final res = await BackupService(db2, autoBackup).importJson(exported);
      expect(res.inserted, 1);
      expect(res.errors, isEmpty);

      final item2 = (await db2.select(db2.libraryItems).get()).single;
      expect(item2.status, WatchStatus.onHold);
      expect(item2.isFavorite, isTrue);
      expect((await db2.select(db2.itemTags).get()).single.tag, 'nolan');
      expect((await db2.select(db2.watchLogs).get()).single.isRewatch, isTrue);
      expect(
        (await db2.select(db2.itemPeople).get()).single.name,
        'Christopher Nolan',
      );
      expect(
        (await db2.select(db2.customLists).get()).single.name,
        'Mind-Bending',
      );
      expect(await db2.select(db2.customListItems).get(), hasLength(1));

      // Overwrite import on non-empty DB should create a safety snapshot first.
      await BackupService(db2, autoBackup).importJson(
        exported,
        overwriteExisting: true,
      );
      final safetySnapshots = await autoBackup.listBackups();
      expect(safetySnapshots, hasLength(1));
      expect(p.basename(safetySnapshots.single.path), contains('pre_overwrite'));

      // Verify SeasonInfo airDate parsing.
      final s = SeasonInfo.tryParse({
        'season_number': 1,
        'episode_count': 8,
        'name': 'Season 1',
        'air_date': '2024-05-01',
      });
      expect(s?.airDate, '2024-05-01');
    });
  });
}

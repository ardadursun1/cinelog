import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_tracker/core/database/app_database.dart';
import 'package:movie_tracker/core/l10n/app_language.dart';
import 'package:movie_tracker/core/models/media_type.dart';
import 'package:movie_tracker/core/models/title_summary.dart';
import 'package:movie_tracker/core/network/tmdb_client.dart';
import 'package:movie_tracker/features/backup/data/auto_backup_service.dart';
import 'package:movie_tracker/features/backup/data/backup_service.dart';
import 'package:movie_tracker/features/backup/data/imdb_import_service.dart';
import 'package:movie_tracker/features/diary/data/watch_log_dao.dart';
import 'package:movie_tracker/features/episodes/data/episode_dao.dart';
import 'package:movie_tracker/features/library/data/library_dao.dart';
import 'package:movie_tracker/features/library/data/library_service.dart';
import 'package:movie_tracker/features/library/domain/library_entry.dart';
import 'package:movie_tracker/features/library/domain/library_filter.dart';
import 'package:movie_tracker/features/library/domain/watch_status.dart';
import 'package:movie_tracker/features/lists/data/custom_list_dao.dart';
import 'package:movie_tracker/features/lists/data/item_tag_dao.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart' as raw_sqlite;

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this._handler);

  final ResponseBody Function(RequestOptions options) _handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      _handler(options);
}

ResponseBody _jsonResponse(Object payload) => ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Pre-release audit regression fixes', () {
    test(
      '1. Undo restores tags, list memberships (skipping deleted lists), '
      'watch_logs, and item_people without FK errors',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final libraryDao = LibraryDao(db);
        final episodeDao = EpisodeDao(db, libraryDao);
        final service = LibraryService(db, libraryDao, episodeDao, () => null);
        final listDao = CustomListDao(db);
        final tagDao = ItemTagDao(db);
        final logDao = WatchLogDao(db);

        final id = await libraryDao.add(
          const TitleSummary(
            tmdbId: 550,
            mediaType: MediaType.movie,
            title: 'Fight Club',
            originalTitle: 'Fight Club',
            overview: '',
            releaseYear: 1999,
          ),
          WatchStatus.watched,
        );
        final keptListId = await listDao.createList('Favorites');
        final deletedListId = await listDao.createList('Temp List');
        await listDao.setMembership(listId: keptListId, itemId: id, member: true);
        await listDao.setMembership(
          listId: deletedListId,
          itemId: id,
          member: true,
        );
        await tagDao.addTag(id, 'classic');
        await logDao.logWatch(
          id,
          watchedAt: DateTime(2025, 2, 10),
          userRating: 10,
          note: 'Great rewatch',
          isRewatch: true,
        );
        await libraryDao.replacePeople(id, [
          ItemPeopleCompanion.insert(
            itemId: id,
            personId: 7467,
            name: 'David Fincher',
            role: 'Director',
          ),
        ]);

        final snapshot = await service.removeWithSnapshot(id);
        expect(snapshot, isNotNull);

        // Simulate one custom list being deleted before Undo is clicked.
        await listDao.deleteList(deletedListId);

        await service.restoreRemoved(snapshot!);

        final restored = await libraryDao.findByKey(
          (tmdbId: 550, mediaType: MediaType.movie),
        );
        expect(restored, isNotNull);
        expect(await tagDao.watchTagsForItem(restored!.id).first, ['classic']);
        expect(
          await listDao.watchListIdsForItem(restored.id).first,
          {keptListId},
        );
        final logs = await logDao.watchLogsForItem(restored.id).first;
        expect(logs, hasLength(1));
        expect(logs.single.note, 'Great rewatch');
        expect(logs.single.isRewatch, isTrue);
        final people = await db.select(db.itemPeople).get();
        expect(people, hasLength(1));
        expect(people.single.name, 'David Fincher');
        expect(people.single.itemId, restored.id);

        // removeIfUnmodifiedPlanned must NOT remove an item with tags/lists/logs.
        final plannedId = await libraryDao.add(
          const TitleSummary(
            tmdbId: 999,
            mediaType: MediaType.movie,
            title: 'Protected',
            originalTitle: 'Protected',
            overview: '',
          ),
          WatchStatus.planned,
        );
        await tagDao.addTag(plannedId, 'keep');
        await service.removeIfUnmodifiedPlanned(
          (tmdbId: 999, mediaType: MediaType.movie),
        );
        expect(await libraryDao.findById(plannedId), isNotNull);
      },
    );

    test(
      '2. AutoBackupService.backupBeforeUpgradeIfNeeded backs up v2 WAL DB '
      'and skips v3 DB',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('cinelog_wal_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });

        final dbFile = File(p.join(tempDir.path, 'movie_tracker.sqlite'));
        final backupDir = Directory(p.join(tempDir.path, 'backups'));

        final rawDb = raw_sqlite.sqlite3.open(dbFile.path);
        rawDb.execute('PRAGMA journal_mode = WAL;');
        rawDb.execute('CREATE TABLE t (id INTEGER PRIMARY KEY, name TEXT);');
        rawDb.execute("INSERT INTO t (name) VALUES ('kept-in-wal');");
        rawDb.execute('PRAGMA user_version = 2;');
        rawDb.close();

        final autoBackup = AutoBackupService(
          backupsDirResolver: () async => backupDir,
        );

        final created = await autoBackup.backupBeforeUpgradeIfNeeded(
          dbFile,
          targetSchemaVersion: 3,
        );
        expect(created, isNotNull);
        expect(await created!.exists(), isTrue);
        expect(autoBackup.hasBackedUpUpgrade(dbFile, 2, 3), isTrue);

        // Verify the backed-up file contains the row written under WAL.
        final checkDb = raw_sqlite.sqlite3.open(created.path);
        final rows = checkDb.select('SELECT name FROM t;');
        checkDb.close();
        expect(rows.single['name'], 'kept-in-wal');

        // Already at target version 3 -> should NOT create another backup.
        final v3Db = raw_sqlite.sqlite3.open(dbFile.path);
        v3Db.execute('PRAGMA user_version = 3;');
        v3Db.close();
        final skipped = await autoBackup.backupBeforeUpgradeIfNeeded(
          dbFile,
          targetSchemaVersion: 3,
        );
        expect(skipped, isNull);
      },
    );

    test(
      '3. BackupService merge import does not duplicate watch_logs across runs',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final libraryDao = LibraryDao(db);
        final logDao = WatchLogDao(db);
        final backupService = BackupService(db);

        final id = await libraryDao.add(
          const TitleSummary(
            tmdbId: 13,
            mediaType: MediaType.movie,
            title: 'Forrest Gump',
            originalTitle: 'Forrest Gump',
            overview: '',
            releaseYear: 1994,
          ),
          WatchStatus.watched,
        );
        await logDao.logWatch(
          id,
          watchedAt: DateTime(2025, 1, 15, 20, 0),
          userRating: 9,
          note: 'Classic',
        );

        final exported = await backupService.exportJson();
        await backupService.importJson(exported, overwriteExisting: false);
        await backupService.importJson(exported, overwriteExisting: false);

        final logs = await db.select(db.watchLogs).get();
        expect(logs, hasLength(1));
      },
    );

    test(
      '4. Watched TV show shows New Episode badge when a new aired season appears',
      () {
        final now = DateTime(2026, 6, 15);
        final item = LibraryItem(
          id: 1,
          tmdbId: 95396,
          mediaType: MediaType.tv,
          title: 'Severance',
          originalTitle: 'Severance',
          overview: '',
          status: WatchStatus.watched,
          isFavorite: false,
          rewatchCount: 0,
          addedAt: DateTime(2024, 1, 1),
          updatedAt: DateTime(2026, 1, 1),
          seriesStatus: 'Returning Series',
        );
        final entry = LibraryEntry(
          item: item,
          genres: const [],
          watchedEpisodeCount: 9,
          totalEpisodeCount: 19,
          seasonCounts: const [(1, 9), (2, 10)],
          seasonAirDates: {
            1: DateTime(2022, 2, 18),
            2: DateTime(2026, 1, 17),
          },
        );
        expect(entry.airedEpisodeCount(now), 19);
        expect(entry.airingBadgeFor(AppLanguage.tr, now: now), 'Yeni Bölüm');
        expect(entry.airingBadgeFor(AppLanguage.en, now: now), 'New Episode');
      },
    );

    test(
      '5. ImdbImportService marks watched_episodes for watched TV shows',
      () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final libraryDao = LibraryDao(db);

        final dio = Dio()
          ..httpClientAdapter = _StubAdapter((options) {
            if (options.path.startsWith('genre/')) {
              return _jsonResponse({'genres': <Object>[]});
            }
            if (options.path == 'find/tt0903747') {
              return _jsonResponse({
                'movie_results': <Object>[],
                'tv_results': [
                  {
                    'id': 1396,
                    'name': 'Breaking Bad',
                    'first_air_date': '2008-01-20',
                  },
                ],
              });
            }
            if (options.path == 'tv/1396') {
              return _jsonResponse({
                'seasons': [
                  {'season_number': 1, 'episode_count': 3, 'name': 'Season 1'},
                ],
              });
            }
            return _jsonResponse({'page': 1, 'total_pages': 1, 'results': <Object>[]});
          });
        final client = TmdbClient('dummy-key', dio: dio);
        addTearDown(client.close);

        final service = ImdbImportService(db, () => client);
        const csv = '''
Const,Your Rating,Date Rated,Title,Title Type,Year
tt0903747,10,2024-03-01,Breaking Bad,tvSeries,2008
''';
        await service.importCsvFiles([(fileName: 'ratings.csv', content: csv)]);

        final item = await libraryDao.findByKey(
          (tmdbId: 1396, mediaType: MediaType.tv),
        );
        expect(item, isNotNull);
        final episodes = await db.select(db.watchedEpisodes).get();
        expect(episodes, hasLength(3));
      },
    );

    test(
      '6. LibraryFilter sorts Turkish titles alphabetically',
      () {
        LibraryEntry makeEntry(int id, String title) => LibraryEntry(
              item: LibraryItem(
                id: id,
                tmdbId: id,
                mediaType: MediaType.movie,
                title: title,
                originalTitle: title,
                overview: '',
                status: WatchStatus.watched,
                isFavorite: false,
                rewatchCount: 0,
                addedAt: DateTime(2026, 1, 1),
                updatedAt: DateTime(2026, 1, 1),
              ),
              genres: const [],
              watchedEpisodeCount: 0,
              totalEpisodeCount: 0,
            );

        final entries = [
          makeEntry(1, 'Zorro'),
          makeEntry(2, 'Ütopya'),
          makeEntry(3, 'Şeytan'),
          makeEntry(4, 'Ölümsüz'),
          makeEntry(5, 'Işık'),
          makeEntry(6, 'İntikam'),
          makeEntry(7, 'Çember'),
          makeEntry(8, 'Cem'),
          makeEntry(9, 'Salı'),
          makeEntry(10, 'Uzak'),
          makeEntry(11, 'Oyun'),
        ];

        final sorted = const LibraryFilter(sort: LibrarySort.titleAsc)
            .apply(entries)
            .map((e) => e.item.title)
            .toList();

        expect(sorted, [
          'Cem',
          'Çember',
          'Işık',
          'İntikam',
          'Oyun',
          'Ölümsüz',
          'Salı',
          'Şeytan',
          'Uzak',
          'Ütopya',
          'Zorro',
        ]);
      },
    );
  });
}

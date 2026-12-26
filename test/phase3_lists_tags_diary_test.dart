import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_tracker/core/database/app_database.dart';
import 'package:movie_tracker/core/models/media_type.dart';
import 'package:movie_tracker/core/models/title_summary.dart';
import 'package:movie_tracker/features/backup/data/letterboxd_codec.dart';
import 'package:movie_tracker/features/backup/data/letterboxd_import_service.dart';
import 'package:movie_tracker/features/diary/data/watch_log_dao.dart';
import 'package:movie_tracker/features/episodes/data/episode_dao.dart';
import 'package:movie_tracker/features/library/data/library_dao.dart';
import 'package:movie_tracker/features/library/domain/library_filter.dart';
import 'package:movie_tracker/features/library/domain/watch_status.dart';
import 'package:movie_tracker/features/lists/data/custom_list_dao.dart';
import 'package:movie_tracker/features/lists/data/item_tag_dao.dart';
import 'package:movie_tracker/core/network/tmdb_client.dart';

TitleSummary _movie(int tmdbId, String title, {int year = 2020}) => TitleSummary(
      tmdbId: tmdbId,
      mediaType: MediaType.movie,
      title: title,
      originalTitle: title,
      overview: '',
      releaseYear: year,
    );

TitleSummary _tv(int tmdbId, String title, {int year = 2020}) => TitleSummary(
      tmdbId: tmdbId,
      mediaType: MediaType.tv,
      title: title,
      originalTitle: title,
      overview: '',
      releaseYear: year,
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late AppDatabase db;
  late LibraryDao libraryDao;
  late EpisodeDao episodeDao;
  late CustomListDao listDao;
  late ItemTagDao tagDao;
  late WatchLogDao watchLogDao;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    libraryDao = LibraryDao(db);
    episodeDao = EpisodeDao(db, libraryDao);
    listDao = CustomListDao(db);
    tagDao = ItemTagDao(db);
    watchLogDao = WatchLogDao(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('CustomListDao & LibraryFilter', () {
    test('supports create, rename, membership, filter, and cascade delete',
        () async {
      final id1 = await libraryDao.add(_movie(1, 'Heat', year: 1995), WatchStatus.watched);
      final id2 = await libraryDao.add(_movie(2, 'Collateral', year: 2004), WatchStatus.planned);

      final listId = await listDao.createList('Michael Mann');
      await listDao.setMembership(listId: listId, itemId: id1, member: true);

      var lists = await listDao.watchLists().first;
      expect(lists, hasLength(1));
      expect(lists.single.list.name, 'Michael Mann');
      expect(lists.single.itemIds, {id1});

      await listDao.renameList(listId, 'Mann Classics');
      lists = await listDao.watchLists().first;
      expect(lists.single.list.name, 'Mann Classics');

      final entries = await libraryDao.watchEntries().first;
      final filtered = LibraryFilter(customListId: listId).apply(entries);
      expect(filtered.map((e) => e.item.id).toList(), [id1]);

      await listDao.deleteList(listId);
      final afterDelete = await listDao.watchLists().first;
      expect(afterDelete, isEmpty);
      // Items stay in library.
      expect(await libraryDao.findById(id1), isNotNull);
      expect(await libraryDao.findById(id2), isNotNull);
    });
  });

  group('ItemTagDao & Turkish Search', () {
    test('sanitizes tags, filters by tag, and matches in search query',
        () async {
      expect(ItemTagDao.sanitizeTag('  ##kült   bilim  '), 'kült bilim');
      expect(ItemTagDao.sanitizeTag('   ###  '), isNull);

      final id = await libraryDao.add(_movie(10, 'Stalker', year: 1979), WatchStatus.watched);
      await tagDao.addTag(id, '#kült');
      await tagDao.addTag(id, 'Karanlık');

      final tags = await tagDao.watchTagsForItem(id).first;
      expect(tags, ['Karanlık', 'kült']);

      final entries = await libraryDao.watchEntries().first;
      expect(
        const LibraryFilter(tag: 'kült').apply(entries).map((e) => e.item.id),
        [id],
      );
      expect(
        const LibraryFilter(searchQuery: 'kult').apply(entries).map((e) => e.item.id),
        [id],
      );
      expect(
        const LibraryFilter(searchQuery: 'karanlik')
            .apply(entries)
            .map((e) => e.item.id),
        [id],
      );

      await tagDao.removeTag(id, 'kült');
      expect(await tagDao.watchTagsForItem(id).first, ['Karanlık']);
    });
  });

  group('WatchLogDao & Diary timeline', () {
    test('logs watches and rewatches, updates rewatchCount, and merges diary',
        () async {
      final movieId =
          await libraryDao.add(_movie(20, 'Blade Runner', year: 1982), WatchStatus.planned);
      final unloggedId =
          await libraryDao.add(_movie(21, 'Arrival', year: 2016), WatchStatus.watched);
      final tvId =
          await libraryDao.add(_tv(30, 'Severance', year: 2022), WatchStatus.watching);

      await watchLogDao.logWatch(
        movieId,
        watchedAt: DateTime(2025, 1, 10),
        userRating: 9,
        note: 'First watch',
      );
      final rewatchLogId = await watchLogDao.logWatch(
        movieId,
        watchedAt: DateTime(2025, 5, 20),
        userRating: 10,
        note: 'Final Cut rewatch',
        isRewatch: true,
      );

      var movie = await libraryDao.findById(movieId);
      expect(movie!.status, WatchStatus.watched);
      expect(movie.rewatchCount, 1);
      expect(movie.watchedAt, DateTime(2025, 5, 20));

      final customDate = DateTime(2024, 11, 3);
      await watchLogDao.updateWatchedAt(unloggedId, customDate);
      await episodeDao.setEpisode(tvId, (1, 1), watched: true);

      final diary = await watchLogDao.watchDiaryEntries().first;
      expect(diary.any((e) => e.itemId == movieId && e.isRewatch), isTrue);
      expect(diary.any((e) => e.itemId == movieId && !e.isRewatch), isTrue);
      expect(diary.any((e) => e.itemId == unloggedId && e.date == customDate), isTrue);
      expect(diary.any((e) => e.itemId == tvId && e.episodeCode == 'S01E01'), isTrue);

      await watchLogDao.deleteLog(rewatchLogId);
      movie = await libraryDao.findById(movieId);
      expect(movie!.rewatchCount, 0);
    });
  });

  group('Letterboxd diary.csv → watch_logs', () {
    test('parses Rewatch flag and avoids duplicate logs on re-import', () async {
      final movieId = await libraryDao.add(
        _movie(550, 'Fight Club', year: 1999),
        WatchStatus.watched,
      );

      const diaryCsv = '''
Date,Name,Year,Letterboxd URI,Rating,Rewatch,Tags,Watched Date
2024-02-01,Fight Club,1999,https://boxd.it/fc1,4.5,,classic,2024-01-31
2025-03-10,Fight Club,1999,https://boxd.it/fc2,5,Yes,rewatch,2025-03-09
''';

      final parsed = LetterboxdCodec.decodeCsvFiles([
        (fileName: 'diary.csv', content: diaryCsv),
      ]);
      expect(parsed.entries, hasLength(1));
      expect(parsed.entries.single.diaryLogs, hasLength(2));
      expect(parsed.entries.single.diaryLogs.last.isRewatch, isTrue);
      expect(parsed.entries.single.diaryLogs.last.userRating, 10);

      // Stub client is never called because local title+year match succeeds.
      final stubDio = Dio()..httpClientAdapter = _EmptyGenresAdapter();
      final service = LetterboxdImportService(
        db,
        () => TmdbClient('dummy-key', dio: stubDio),
      );

      final first = await service.importCsvFiles([
        (fileName: 'diary.csv', content: diaryCsv),
      ]);
      expect(first.updated, 1);

      final second = await service.importCsvFiles([
        (fileName: 'diary.csv', content: diaryCsv),
      ]);
      expect(second.unchanged, 1);

      final logs = await watchLogDao.watchLogsForItem(movieId).first;
      expect(logs, hasLength(2));
      final item = await libraryDao.findById(movieId);
      expect(item!.rewatchCount, 1);
    });
  });
}

class _EmptyGenresAdapter implements HttpClientAdapter {
  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode({'genres': <Object>[]}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }
}

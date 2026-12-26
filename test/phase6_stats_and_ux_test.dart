import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_tracker/core/database/app_database.dart';
import 'package:movie_tracker/core/models/media_type.dart';
import 'package:movie_tracker/core/models/title_summary.dart';
import 'package:movie_tracker/core/network/tmdb_models.dart';
import 'package:movie_tracker/features/diary/data/watch_log_dao.dart';
import 'package:movie_tracker/features/library/data/library_dao.dart';
import 'package:movie_tracker/features/library/domain/watch_status.dart';
import 'package:movie_tracker/features/stats/data/stats_dao.dart';

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Phase 6 — Advanced Statistics & Backdrop Header', () {
    test('StatsDao computes period filters, rating histogram, heatmap, '
        'and top directors/actors', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final libraryDao = LibraryDao(db);
      final watchLogDao = WatchLogDao(db);
      final statsDao = StatsDao(db);

      final now = DateTime(2026, 6, 15);
      final m1 = await libraryDao.add(
        const TitleSummary(
          tmdbId: 1,
          mediaType: MediaType.movie,
          title: 'Movie One',
          originalTitle: 'Movie One',
          overview: '',
          releaseYear: 2020,
          runtimeMinutes: 120,
        ),
        WatchStatus.watched,
      );
      await libraryDao.setRating(m1, 9);
      await watchLogDao.updateWatchedAt(m1, DateTime(2026, 6, 10));

      final m2 = await libraryDao.add(
        const TitleSummary(
          tmdbId: 2,
          mediaType: MediaType.movie,
          title: 'Movie Two',
          originalTitle: 'Movie Two',
          overview: '',
          releaseYear: 2022,
          runtimeMinutes: 100,
        ),
        WatchStatus.watched,
      );
      await libraryDao.setRating(m2, 7);
      await watchLogDao.updateWatchedAt(m2, DateTime(2026, 2, 5));

      final m3 = await libraryDao.add(
        const TitleSummary(
          tmdbId: 3,
          mediaType: MediaType.movie,
          title: 'Old Classic',
          originalTitle: 'Old Classic',
          overview: '',
          releaseYear: 1995,
          runtimeMinutes: 90,
        ),
        WatchStatus.watched,
      );
      await libraryDao.setRating(m3, 10);
      await watchLogDao.updateWatchedAt(m3, DateTime(2024, 3, 20));

      await db.batch((b) => b.insertAll(db.itemPeople, [
            ItemPeopleCompanion.insert(
              itemId: m1,
              personId: 100,
              name: 'Director A',
              role: 'Director',
            ),
            ItemPeopleCompanion.insert(
              itemId: m2,
              personId: 100,
              name: 'Director A',
              role: 'Director',
            ),
            ItemPeopleCompanion.insert(
              itemId: m1,
              personId: 200,
              name: 'Actor X',
              role: 'Cast',
            ),
            ItemPeopleCompanion.insert(
              itemId: m3,
              personId: 200,
              name: 'Actor X',
              role: 'Cast',
            ),
          ]));

      final allTime = await statsDao
          .watchStats(period: StatsPeriod.allTime, now: now)
          .first;
      expect(allTime.count(WatchStatus.watched), 3);
      expect(allTime.estimatedWatchMinutes, 310);
      expect(allTime.ratingDistribution[9], 1);
      expect(allTime.ratingDistribution[7], 1);
      expect(allTime.ratingDistribution[10], 1);
      expect(allTime.averageRating, closeTo((9 + 7 + 10) / 3, 0.001));
      expect(allTime.dailyActivity[DateTime(2026, 6, 10)], 1);
      expect(allTime.dailyActivity[DateTime(2026, 2, 5)], 1);
      expect(allTime.dailyActivity[DateTime(2024, 3, 20)], isNull); // > 52w
      expect(allTime.topDirectors.single.name, 'Director A');
      expect(allTime.topDirectors.single.count, 2);
      expect(allTime.topActors.single.name, 'Actor X');
      expect(allTime.topActors.single.count, 2);

      final thisYear = await statsDao
          .watchStats(period: StatsPeriod.thisYear, now: now)
          .first;
      expect(thisYear.count(WatchStatus.watched), 2);
      expect(thisYear.averageRating, closeTo(8.0, 0.001));

      final last30 = await statsDao
          .watchStats(period: StatsPeriod.last30Days, now: now)
          .first;
      expect(last30.count(WatchStatus.watched), 1);
      expect(last30.averageRating, closeTo(9.0, 0.001));
    });

    test('RichTitleDetails.fromJson parses and sanitizes backdrop_path', () {
      final valid = RichTitleDetails.fromJson(
        {'backdrop_path': '/validBackdrop123.jpg'},
        mediaType: MediaType.movie,
      );
      expect(valid.backdropPath, '/validBackdrop123.jpg');

      final invalid = RichTitleDetails.fromJson(
        {'backdrop_path': 'https://evil.example/x.jpg'},
        mediaType: MediaType.movie,
      );
      expect(invalid.backdropPath, isNull);
    });
  });
}

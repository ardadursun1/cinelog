import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/l10n/app_language.dart';
import '../../../core/models/media_type.dart';
import '../../../core/models/tmdb_genres.dart';
import '../../library/domain/watch_status.dart';

enum StatsPeriod {
  allTime('Tüm Zamanlar', 'All Time'),
  thisYear('Bu Yıl', 'This Year'),
  last30Days('Son 30 Gün', 'Last 30 Days');

  const StatsPeriod(this.labelTr, this.labelEn);

  final String labelTr;
  final String labelEn;

  String labelFor(AppLanguage lang) => lang.isEn ? labelEn : labelTr;
}

class CountByLabel<T> {
  const CountByLabel(this.label, this.count);

  final T label;
  final int count;
}

class GenreCountRow {
  const GenreCountRow({
    required this.genreId,
    required this.fallbackName,
    required this.count,
  });

  final int genreId;
  final String fallbackName;
  final int count;
}

class PersonStatRow {
  const PersonStatRow({
    required this.personId,
    required this.name,
    required this.role,
    this.profilePath,
    required this.count,
  });

  final int personId;
  final String name;
  final String role;
  final String? profilePath;
  final int count;
}

class LibraryStats {
  const LibraryStats({
    required this.counts,
    required this.watchedEpisodes,
    required this.estimatedWatchMinutes,
    required this.genreRows,
    required this.releaseYears,
    this.ratingDistribution = const {},
    this.averageRating,
    this.dailyActivity = const {},
    this.topDirectors = const [],
    this.topActors = const [],
  });

  static const int avgMovieMinutes = 115;
  static const int avgEpisodeMinutes = 42;

  final Map<(WatchStatus, MediaType), int> counts;
  final int watchedEpisodes;
  final int estimatedWatchMinutes;
  final List<GenreCountRow> genreRows;
  final List<CountByLabel<int>> releaseYears;
  final Map<int, int> ratingDistribution;
  final double? averageRating;
  final Map<DateTime, int> dailyActivity;
  final List<PersonStatRow> topDirectors;
  final List<PersonStatRow> topActors;

  List<CountByLabel<String>> get genres => genresFor(AppLanguage.tr);

  /// Merges genre counts using localized canonical names so titles added under
  /// different app languages never split into duplicate rows.
  List<CountByLabel<String>> genresFor(AppLanguage lang) {
    final merged = <String, int>{};
    for (final row in genreRows) {
      final name = localizedGenreName(row.genreId, row.fallbackName, lang);
      merged[name] = (merged[name] ?? 0) + row.count;
    }
    final list = [
      for (final e in merged.entries) CountByLabel(e.key, e.value),
    ]..sort((a, b) {
        final cmp = b.count.compareTo(a.count);
        return cmp != 0 ? cmp : a.label.compareTo(b.label);
      });
    return list;
  }

  int count(WatchStatus status, [MediaType? type]) => counts.entries
      .where((e) => e.key.$1 == status && (type == null || e.key.$2 == type))
      .fold(0, (sum, e) => sum + e.value);

  int get totalItems => counts.values.fold(0, (a, b) => a + b);

  String watchTimePrimaryLabelFor(AppLanguage lang) {
    final mins = estimatedWatchMinutes;
    if (mins == 0) return lang.pick('0 saat', '0 hrs');
    if (mins < 60) return lang.pick('$mins dk', '$mins min');
    final hrs = (mins / 60).round();
    return lang.pick('$hrs saat', '$hrs hrs');
  }

  String watchTimeSubtitleFor(AppLanguage lang) {
    final mins = estimatedWatchMinutes;
    if (mins >= 1440) {
      final days = mins ~/ 1440;
      final remHours = (mins % 1440) ~/ 60;
      return lang.pick(
        'Yaklaşık $days gün $remHours saat',
        'Approx. $days d $remHours h',
      );
    }
    return lang.pick(
      'Gerçek süreler (bilinmiyorsa ~115/42 dk)',
      'Actual runtimes (fallback ~115/42m)',
    );
  }
}

class StatsDao {
  StatsDao(this._db);

  final AppDatabase _db;

  Stream<LibraryStats> watchStats({
    StatsPeriod period = StatsPeriod.allTime,
    DateTime? now,
  }) async* {
    yield await _compute(period: period, now: now);
    final updates = _db.tableUpdates(TableUpdateQuery.onAllTables([
      _db.libraryItems,
      _db.itemGenres,
      _db.tvSeasons,
      _db.watchedEpisodes,
      _db.watchLogs,
      _db.itemPeople,
    ]));
    await for (final _ in updates) {
      yield await _compute(period: period, now: now);
    }
  }

  static DateTime _dayKey(DateTime dt) => DateTime(dt.year, dt.month, dt.day);

  static DateTime? _cutoffFor(StatsPeriod period, DateTime now) =>
      switch (period) {
        StatsPeriod.allTime => null,
        StatsPeriod.thisYear => DateTime(now.year, 1, 1),
        StatsPeriod.last30Days =>
          DateTime(now.year, now.month, now.day).subtract(
            const Duration(days: 29),
          ),
      };

  Future<LibraryStats> _compute({
    required StatsPeriod period,
    DateTime? now,
  }) async {
    final refNow = now ?? DateTime.now();
    final cutoff = _cutoffFor(period, refNow);
    final heatmapStart = _dayKey(refNow).subtract(const Duration(days: 364));

    bool inPeriod(DateTime? dt) {
      if (cutoff == null) return true;
      if (dt == null) return false;
      return !dt.isBefore(cutoff);
    }

    final results = await Future.wait([
      _db.select(_db.libraryItems).get(),
      _db.select(_db.itemGenres).get(),
      _db.select(_db.tvSeasons).get(),
      _db.select(_db.watchedEpisodes).get(),
      _db.select(_db.watchLogs).get(),
      _db.select(_db.itemPeople).get(),
    ]);

    final items = results[0] as List<LibraryItem>;
    final genreRows = results[1] as List<ItemGenre>;
    final seasonRows = results[2] as List<TvSeason>;
    final episodeRows = results[3] as List<WatchedEpisode>;
    final watchLogs = results[4] as List<WatchLog>;
    final peopleRows = results[5] as List<ItemPerson>;

    final itemsById = <int, LibraryItem>{for (final i in items) i.id: i};
    final itemsWithLogs = <int>{for (final l in watchLogs) l.itemId};
    final itemsWithEpisodes = <int>{for (final e in episodeRows) e.itemId};

    // Status/type counts: for period-filtered views, filter watched items by
    // their watch date (falling back to updatedAt).
    final counts = <(WatchStatus, MediaType), int>{};
    final watchedItemIdsInPeriod = <int>{};
    var movieMinutes = 0;

    final ratingDist = <int, int>{for (var r = 1; r <= 10; r++) r: 0};
    var ratingSum = 0;
    var ratingCount = 0;

    final yearCounts = <int, int>{};

    for (final item in items) {
      if (item.status == WatchStatus.watched) {
        final effectiveDate = item.watchedAt ?? item.updatedAt;
        if (!inPeriod(effectiveDate)) continue;
        watchedItemIdsInPeriod.add(item.id);
        if (item.mediaType == MediaType.movie) {
          movieMinutes += item.runtimeMinutes ?? LibraryStats.avgMovieMinutes;
        }
        if (item.releaseYear != null) {
          yearCounts[item.releaseYear!] =
              (yearCounts[item.releaseYear!] ?? 0) + 1;
        }
      } else if (period != StatsPeriod.allTime) {
        if (!inPeriod(item.updatedAt)) continue;
      }

      final pair = (item.status, item.mediaType);
      counts[pair] = (counts[pair] ?? 0) + 1;

      final rating = item.userRating;
      if (rating != null && rating >= 1 && rating <= 10) {
        ratingDist[rating] = (ratingDist[rating] ?? 0) + 1;
        ratingSum += rating;
        ratingCount++;
      }
    }

    // Episodes & watch time
    var epCount = 0;
    var epMinutes = 0;
    final dailyActivity = <DateTime, int>{};

    void recordActivity(DateTime dt) {
      final day = _dayKey(dt);
      if (!day.isBefore(heatmapStart) && !day.isAfter(_dayKey(refNow))) {
        dailyActivity[day] = (dailyActivity[day] ?? 0) + 1;
      }
    }

    for (final ep in episodeRows) {
      recordActivity(ep.watchedAt);
      if (!inPeriod(ep.watchedAt)) continue;
      final item = itemsById[ep.itemId];
      epCount++;
      epMinutes += item?.runtimeMinutes ?? LibraryStats.avgEpisodeMinutes;
    }

    for (final s in seasonRows) {
      if (s.seasonNumber <= 0 || s.episodeCount <= 0) continue;
      final item = itemsById[s.itemId];
      if (item == null ||
          item.mediaType != MediaType.tv ||
          !watchedItemIdsInPeriod.contains(item.id) ||
          itemsWithEpisodes.contains(item.id)) {
        continue;
      }
      epCount += s.episodeCount;
      epMinutes +=
          s.episodeCount * (item.runtimeMinutes ?? LibraryStats.avgEpisodeMinutes);
    }

    // Daily activity from watch logs + unlogged watched items
    for (final log in watchLogs) {
      recordActivity(log.watchedAt);
    }
    for (final item in items) {
      if (item.status == WatchStatus.watched &&
          item.watchedAt != null &&
          !itemsWithLogs.contains(item.id)) {
        recordActivity(item.watchedAt!);
      }
    }

    // Genre counts for watched items in period
    final genreCounts = <int, ({String name, int count})>{};
    for (final g in genreRows) {
      if (!watchedItemIdsInPeriod.contains(g.itemId)) continue;
      final prev = genreCounts[g.genreId];
      if (prev == null) {
        genreCounts[g.genreId] = (name: g.genreName, count: 1);
      } else {
        genreCounts[g.genreId] = (name: prev.name, count: prev.count + 1);
      }
    }

    // Top directors/creators & top actors from item_people for watched items in period
    final directorAgg = <int, ({String name, String role, String? profile, Set<int> items})>{};
    final actorAgg = <int, ({String name, String? profile, Set<int> items})>{};
    for (final p in peopleRows) {
      if (!watchedItemIdsInPeriod.contains(p.itemId)) continue;
      if (p.role == 'Director' || p.role == 'Creator') {
        final existing = directorAgg[p.personId];
        if (existing == null) {
          directorAgg[p.personId] = (
            name: p.name,
            role: p.role,
            profile: p.profilePath,
            items: {p.itemId},
          );
        } else {
          existing.items.add(p.itemId);
        }
      } else if (p.role == 'Cast') {
        final existing = actorAgg[p.personId];
        if (existing == null) {
          actorAgg[p.personId] = (
            name: p.name,
            profile: p.profilePath,
            items: {p.itemId},
          );
        } else {
          existing.items.add(p.itemId);
        }
      }
    }

    final topDirectors = [
      for (final e in directorAgg.entries)
        PersonStatRow(
          personId: e.key,
          name: e.value.name,
          role: e.value.role,
          profilePath: e.value.profile,
          count: e.value.items.length,
        ),
    ]..sort((a, b) {
        final c = b.count.compareTo(a.count);
        return c != 0 ? c : a.name.compareTo(b.name);
      });

    final topActors = [
      for (final e in actorAgg.entries)
        PersonStatRow(
          personId: e.key,
          name: e.value.name,
          role: 'Cast',
          profilePath: e.value.profile,
          count: e.value.items.length,
        ),
    ]..sort((a, b) {
        final c = b.count.compareTo(a.count);
        return c != 0 ? c : a.name.compareTo(b.name);
      });

    final sortedYears = yearCounts.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));

    return LibraryStats(
      counts: counts,
      watchedEpisodes: epCount,
      estimatedWatchMinutes: movieMinutes + epMinutes,
      genreRows: [
        for (final e in genreCounts.entries)
          GenreCountRow(
            genreId: e.key,
            fallbackName: e.value.name,
            count: e.value.count,
          ),
      ],
      releaseYears: [
        for (final e in sortedYears) CountByLabel(e.key, e.value),
      ],
      ratingDistribution: ratingDist,
      averageRating: ratingCount > 0 ? ratingSum / ratingCount : null,
      dailyActivity: dailyActivity,
      topDirectors: topDirectors.take(10).toList(),
      topActors: topActors.take(10).toList(),
    );
  }
}

final statsDaoProvider = Provider<StatsDao>(
  (ref) => StatsDao(ref.watch(appDatabaseProvider)),
);

final statsProvider = StreamProvider<LibraryStats>(
  (ref) => ref.watch(statsDaoProvider).watchStats(),
);

final statsByPeriodProvider =
    StreamProvider.family<LibraryStats, StatsPeriod>(
  (ref, period) => ref.watch(statsDaoProvider).watchStats(period: period),
);

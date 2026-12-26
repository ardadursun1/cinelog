import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/models/media_type.dart';
import '../../../core/network/tmdb_client.dart';
import '../../../core/network/tmdb_providers.dart';
import '../../library/domain/watch_status.dart';

class AiringCheckResult {
  const AiringCheckResult({
    required this.checked,
    required this.updated,
    required this.newEpisodesFound,
  });

  final int checked;
  final int updated;
  final int newEpisodesFound;
}

class AiringTrackerService {
  AiringTrackerService(
    this._db,
    this._clientFactory, {
    this.concurrency = 4,
  }) : assert(concurrency >= 1 && concurrency <= 8);

  final AppDatabase _db;
  final TmdbClient? Function() _clientFactory;
  final int concurrency;

  static bool isTrackableShow(LibraryItem item) {
    if (item.mediaType != MediaType.tv) return false;
    if (item.status == WatchStatus.watching) return true;
    if (item.status == WatchStatus.watched) {
      final st = item.seriesStatus;
      return st == null ||
          st == 'Returning Series' ||
          st == 'In Production';
    }
    return false;
  }

  /// Checks trackable TV shows in the library for updated season counts,
  /// `seriesStatus`, `nextAirDate`, and newly aired unwatched episodes.
  Future<AiringCheckResult> checkLibraryShows({
    CancelToken? cancelToken,
  }) async {
    final client = _clientFactory();
    if (client == null) {
      return const AiringCheckResult(
        checked: 0,
        updated: 0,
        newEpisodesFound: 0,
      );
    }

    final tvRows = await (_db.select(_db.libraryItems)
          ..where((t) => t.mediaType.equalsValue(MediaType.tv)))
        .get();
    final targets = tvRows.where(isTrackableShow).toList();
    if (targets.isEmpty) {
      return const AiringCheckResult(
        checked: 0,
        updated: 0,
        newEpisodesFound: 0,
      );
    }

    final watchedRows = await _db.select(_db.watchedEpisodes).get();
    final watchedByItem = <int, Set<(int, int)>>{};
    for (final w in watchedRows) {
      (watchedByItem[w.itemId] ??= <(int, int)>{})
          .add((w.seasonNumber, w.episodeNumber));
    }

    var nextIndex = 0;
    var checked = 0;
    var updated = 0;
    var newEpisodesFound = 0;

    Future<void> worker() async {
      while (!(cancelToken?.isCancelled ?? false)) {
        final idx = nextIndex++;
        if (idx >= targets.length) break;
        final item = targets[idx];
        checked++;

        try {
          final status = await client.fetchTvAiringStatus(
            item.tmdbId,
            cancelToken: cancelToken,
          );
          if (cancelToken?.isCancelled ?? false) break;

          final statusChanged = status.seriesStatus != item.seriesStatus;
          final nextAirChanged = status.nextAirDate != item.nextAirDate;

          if (statusChanged || nextAirChanged || status.seasons.isNotEmpty) {
            await _db.transaction(() async {
              if (statusChanged || nextAirChanged) {
                await (_db.update(_db.libraryItems)
                      ..where((t) => t.id.equals(item.id)))
                    .write(
                  LibraryItemsCompanion(
                    seriesStatus: Value(status.seriesStatus),
                    nextAirDate: Value(status.nextAirDate),
                    updatedAt: Value(DateTime.now()),
                  ),
                );
              }
              if (status.seasons.isNotEmpty) {
                final numbers = status.seasons.map((s) => s.number).toList();
                await (_db.delete(_db.tvSeasons)
                      ..where((t) =>
                          t.itemId.equals(item.id) &
                          t.seasonNumber.isNotIn(numbers)))
                    .go();
                await _db.batch(
                  (b) => b.insertAllOnConflictUpdate(_db.tvSeasons, [
                    for (final s in status.seasons)
                      TvSeasonsCompanion.insert(
                        itemId: item.id,
                        seasonNumber: s.number,
                        episodeCount: s.episodeCount,
                        name: Value(s.name),
                        airDate: Value(s.airDate),
                      ),
                  ]),
                );
              }
            });
            updated++;
          }

          if (status.lastAiredSeason != null &&
              status.lastAiredEpisode != null) {
            final watchedSet = watchedByItem[item.id] ?? const <(int, int)>{};
            if (!watchedSet.contains(
              (status.lastAiredSeason!, status.lastAiredEpisode!),
            )) {
              newEpisodesFound++;
            }
          }
        } on TmdbException catch (e) {
          if (e.kind == TmdbErrorKind.cancelled) break;
          // Skip individual failures gracefully so other shows still update.
        } catch (_) {
          // Ignore transient per-show errors.
        }
      }
    }

    final workers = targets.length < concurrency ? targets.length : concurrency;
    await Future.wait([for (var w = 0; w < workers; w++) worker()]);

    return AiringCheckResult(
      checked: checked,
      updated: updated,
      newEpisodesFound: newEpisodesFound,
    );
  }
}

final airingTrackerServiceProvider = Provider<AiringTrackerService>(
  (ref) => AiringTrackerService(
    ref.watch(appDatabaseProvider),
    () => ref.read(tmdbClientProvider),
  ),
);

/// Guards the automatic background airing check so it runs at most once per
/// app session rather than on every tab switch.
class AiringSessionGuard extends Notifier<bool> {
  @override
  bool build() => false;

  bool claim() {
    if (state) return false;
    state = true;
    return true;
  }
}

final airingSessionGuardProvider =
    NotifierProvider<AiringSessionGuard, bool>(AiringSessionGuard.new);

import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/models/media_type.dart';
import '../../../core/network/tmdb_client.dart';
import '../../../core/network/tmdb_models.dart';
import '../../../core/network/tmdb_providers.dart';

typedef MetadataProgressCallback = void Function(
  int processed,
  int total,
  String currentTitle,
);

class MetadataRefreshResult {
  const MetadataRefreshResult({
    required this.total,
    required this.updated,
    required this.failed,
  });

  final int total;
  final int updated;
  final int failed;
}

/// Refreshes localizable TMDB metadata (title, overview, runtime, backdrop,
/// genres, cast/directors, TV seasons, airing status) for all library entries
/// without touching user status, ratings, notes, favorites, or watch history.
class MetadataRefreshService {
  MetadataRefreshService(
    this._db,
    this._clientFactory, {
    this.concurrency = 4,
  }) : assert(concurrency >= 1 && concurrency <= 10);

  final AppDatabase _db;
  final TmdbClient? Function() _clientFactory;
  final int concurrency;

  Future<MetadataRefreshResult> refreshAll({
    CancelToken? cancelToken,
    MetadataProgressCallback? onProgress,
  }) async {
    final client = _clientFactory();
    if (client == null) {
      throw const TmdbException(TmdbErrorKind.missingKey);
    }

    final rows = await _db.select(_db.libraryItems).get();
    if (rows.isEmpty) {
      return const MetadataRefreshResult(total: 0, updated: 0, failed: 0);
    }

    final total = rows.length;
    final snapshots = List<({LibraryItem row, TitleMetadataSnapshot data})?>.filled(
      total,
      null,
    );
    var failed = 0;
    var nextIndex = 0;
    var processed = 0;
    TmdbException? fatalError;

    Future<void> worker() async {
      while (fatalError == null && !(cancelToken?.isCancelled ?? false)) {
        final idx = nextIndex++;
        if (idx >= total) break;
        final row = rows[idx];

        try {
          final data = await client.fetchFullMetadata(
            (tmdbId: row.tmdbId, mediaType: row.mediaType),
            cancelToken: cancelToken,
          );
          snapshots[idx] = (row: row, data: data);
        } on TmdbException catch (e) {
          if (e.kind == TmdbErrorKind.cancelled) {
            fatalError ??= e;
            break;
          }
          if (e.kind == TmdbErrorKind.unauthorized ||
              e.kind == TmdbErrorKind.missingKey ||
              e.kind == TmdbErrorKind.network ||
              e.kind == TmdbErrorKind.timeout) {
            fatalError ??= e;
            cancelToken?.cancel();
            break;
          }
          failed++;
        }

        processed++;
        onProgress?.call(processed, total, row.title);
      }
    }

    final workerCount = total < concurrency ? total : concurrency;
    await Future.wait([
      for (var w = 0; w < workerCount; w++) worker(),
    ]);

    if (fatalError != null) throw fatalError!;
    if (cancelToken?.isCancelled ?? false) {
      throw const TmdbException(TmdbErrorKind.cancelled);
    }

    final valid = snapshots.nonNulls.toList();
    final now = DateTime.now();

    await _db.transaction(() async {
      for (final entry in valid) {
        final row = entry.row;
        final meta = entry.data;
        final id = row.id;

        await (_db.update(_db.libraryItems)..where((t) => t.id.equals(id)))
            .write(
          LibraryItemsCompanion(
            title: meta.title.isNotEmpty ? Value(meta.title) : const Value.absent(),
            originalTitle: meta.originalTitle.isNotEmpty
                ? Value(meta.originalTitle)
                : const Value.absent(),
            posterPath: Value(meta.posterPath ?? row.posterPath),
            backdropPath: Value(meta.backdropPath ?? row.backdropPath),
            overview: meta.overview.isNotEmpty
                ? Value(meta.overview)
                : const Value.absent(),
            releaseYear: Value(meta.releaseYear ?? row.releaseYear),
            runtimeMinutes: Value(meta.runtimeMinutes ?? row.runtimeMinutes),
            seriesStatus: Value(meta.seriesStatus ?? row.seriesStatus),
            nextAirDate: Value(meta.nextAirDate),
            updatedAt: Value(now),
          ),
        );

        if (meta.genres.isNotEmpty) {
          await (_db.delete(_db.itemGenres)..where((t) => t.itemId.equals(id)))
              .go();
        }
        if (meta.people.isNotEmpty) {
          await (_db.delete(_db.itemPeople)..where((t) => t.itemId.equals(id)))
              .go();
        }

        await _db.batch((b) {
          if (meta.genres.isNotEmpty) {
            b.insertAll(
              _db.itemGenres,
              [
                for (final g in meta.genres)
                  ItemGenresCompanion.insert(
                    itemId: id,
                    genreId: g.id,
                    genreName: g.name,
                  ),
              ],
              mode: InsertMode.insertOrReplace,
            );
          }
          if (meta.people.isNotEmpty) {
            b.insertAll(
              _db.itemPeople,
              [
                for (final p in meta.people)
                  ItemPeopleCompanion.insert(
                    itemId: id,
                    personId: p.personId,
                    name: p.name,
                    role: p.role,
                    profilePath: Value(p.profilePath),
                  ),
              ],
              mode: InsertMode.insertOrReplace,
            );
          }
          if (row.mediaType == MediaType.tv && meta.seasons.isNotEmpty) {
            b.insertAllOnConflictUpdate(_db.tvSeasons, [
              for (final s in meta.seasons)
                TvSeasonsCompanion.insert(
                  itemId: id,
                  seasonNumber: s.number,
                  episodeCount: s.episodeCount,
                  name: Value(s.name),
                  airDate: Value(s.airDate),
                ),
            ]);
          }
        });
      }
    });

    return MetadataRefreshResult(
      total: total,
      updated: valid.length,
      failed: failed,
    );
  }
}

final metadataRefreshServiceProvider = Provider<MetadataRefreshService>(
  (ref) => MetadataRefreshService(
    ref.watch(appDatabaseProvider),
    () => ref.read(tmdbClientProvider),
  ),
);

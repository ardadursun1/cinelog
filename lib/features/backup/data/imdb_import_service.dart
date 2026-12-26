import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/models/media_type.dart';
import '../../../core/models/title_summary.dart';
import '../../../core/network/tmdb_client.dart';
import '../../../core/network/tmdb_models.dart';
import '../../../core/network/tmdb_providers.dart';
import '../../../core/utils/tr_normalize.dart';
import '../../library/domain/watch_status.dart';
import '../domain/unmatched_import_entry.dart';
import 'imdb_codec.dart';

typedef ImdbProgressCallback = void Function(
  int processed,
  int total,
  String currentTitle,
);

class ImdbImportResult {
  const ImdbImportResult({
    required this.inserted,
    required this.updated,
    required this.unchanged,
    required this.unmatchedEntries,
    required this.skippedRows,
  });

  final int inserted;
  final int updated;
  final int unchanged;
  final List<UnmatchedImportEntry> unmatchedEntries;
  final int skippedRows;

  List<String> get unmatchedTitles =>
      [for (final e in unmatchedEntries) e.displayLabel];
}

class ImdbImportService {
  ImdbImportService(
    this._db,
    this._clientFactory, {
    this.concurrency = 5,
  }) : assert(concurrency >= 1 && concurrency <= 12);

  final AppDatabase _db;
  final TmdbClient? Function() _clientFactory;
  final int concurrency;

  Future<ImdbImportResult> importCsvFiles(
    List<({String fileName, String content})> files, {
    CancelToken? cancelToken,
    ImdbProgressCallback? onProgress,
  }) async {
    final parsed = ImdbCodec.decodeCsvFiles(files);
    final client = _clientFactory();
    if (client == null) {
      throw const TmdbException(TmdbErrorKind.missingKey);
    }

    final existingRows = await _db.select(_db.libraryItems).get();
    final existingByKey = <TitleKey, LibraryItem>{
      for (final row in existingRows)
        (tmdbId: row.tmdbId, mediaType: row.mediaType): row,
    };
    final localLookup = _buildLocalTitleLookup(existingRows);
    final genreMap = await _fetchGenreMapBestEffort(client);

    if (cancelToken?.isCancelled ?? false) {
      throw const TmdbException(TmdbErrorKind.cancelled);
    }

    final entries = parsed.entries;
    final total = entries.length;
    final resolvedSlots = List<_ResolvedImdbItem?>.filled(total, null);
    final unmatchedSlots = List<UnmatchedImportEntry?>.filled(total, null);

    var nextIndex = 0;
    var processed = 0;
    TmdbException? fatalError;

    Future<void> worker() async {
      while (fatalError == null && !(cancelToken?.isCancelled ?? false)) {
        final idx = nextIndex++;
        if (idx >= total) break;
        final entry = entries[idx];

        try {
          final localMatch = _findLocalMatch(entry, localLookup);
          if (localMatch != null) {
            resolvedSlots[idx] = _ResolvedImdbItem(
              entry: entry.toUnmatched(),
              summary: TitleSummary(
                tmdbId: localMatch.tmdbId,
                mediaType: localMatch.mediaType,
                title: localMatch.title,
                originalTitle: localMatch.originalTitle,
                posterPath: localMatch.posterPath,
                overview: localMatch.overview,
                releaseYear: localMatch.releaseYear,
              ),
              seasons: const [],
            );
          } else {
            final match = await _resolveOnTmdb(
              client,
              entry,
              genreMap: genreMap,
              cancelToken: cancelToken,
            );
            if (match == null) {
              unmatchedSlots[idx] = entry.toUnmatched();
            } else {
              var seasons = const <SeasonInfo>[];
              if (match.mediaType == MediaType.tv &&
                  !existingByKey.containsKey(match.key)) {
                seasons = await _fetchSeasonsBestEffort(
                  client,
                  match.tmdbId,
                  cancelToken: cancelToken,
                );
              }
              resolvedSlots[idx] = _ResolvedImdbItem(
                entry: entry.toUnmatched(),
                summary: match,
                seasons: seasons,
              );
            }
          }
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
          unmatchedSlots[idx] = entry.toUnmatched();
        }

        processed++;
        onProgress?.call(processed, total, entry.displayLabel);
      }
    }

    final workerCount = total < concurrency ? total : concurrency;
    await Future.wait([for (var w = 0; w < workerCount; w++) worker()]);

    if (fatalError != null) throw fatalError!;
    if (cancelToken?.isCancelled ?? false) {
      throw const TmdbException(TmdbErrorKind.cancelled);
    }

    final mergedByKey = <TitleKey, _ResolvedImdbItem>{};
    for (final item in resolvedSlots.nonNulls) {
      final key = item.summary.key;
      final prev = mergedByKey[key];
      if (prev == null) {
        mergedByKey[key] = item;
      } else {
        mergedByKey[key] = _mergeDuplicate(prev, item);
      }
    }

    final counts = await _persistResolvedItems(mergedByKey.values.toList());
    return ImdbImportResult(
      inserted: counts.inserted,
      updated: counts.updated,
      unchanged: counts.unchanged,
      unmatchedEntries: unmatchedSlots.nonNulls.toList(),
      skippedRows: parsed.skippedRows,
    );
  }

  /// Inserts or non-destructively merges a user-selected manual TMDB match
  /// while preserving the original CSV rating, note, dates, and favorite flag.
  Future<void> saveManualMatch(
    UnmatchedImportEntry entry,
    TmdbSearchItem match, {
    Map<MediaType, Map<int, String>> genreMap = const {},
  }) async {
    final summary = match.toSummary(genreMap[match.mediaType] ?? const {});
    var seasons = const <SeasonInfo>[];
    final client = _clientFactory();
    if (client != null && match.mediaType == MediaType.tv) {
      seasons = await _fetchSeasonsBestEffort(client, match.id);
    }
    await _persistResolvedItems([
      _ResolvedImdbItem(entry: entry, summary: summary, seasons: seasons),
    ]);
  }

  static Map<String, List<LibraryItem>> _buildLocalTitleLookup(
    List<LibraryItem> items,
  ) {
    final map = <String, List<LibraryItem>>{};
    for (final item in items) {
      final yearPart = item.releaseYear?.toString() ?? '';
      final normTitle = normalizeTitleKey(item.title);
      if (normTitle.isNotEmpty) {
        (map['$normTitle|$yearPart'] ??= []).add(item);
      }
      final normOrig = normalizeTitleKey(item.originalTitle);
      if (normOrig.isNotEmpty && normOrig != normTitle) {
        (map['$normOrig|$yearPart'] ??= []).add(item);
      }
    }
    return map;
  }

  static LibraryItem? _findLocalMatch(
    ImdbEntry entry,
    Map<String, List<LibraryItem>> localLookup,
  ) {
    if (entry.year == null) return null;
    final key = '${normalizeTitleKey(entry.title)}|${entry.year}';
    final matches = localLookup[key];
    if (matches == null || matches.length != 1) return null;
    final candidate = matches.single;
    if (entry.preferredMediaType != null &&
        candidate.mediaType != entry.preferredMediaType) {
      return null;
    }
    return candidate;
  }

  Future<Map<MediaType, Map<int, String>>> _fetchGenreMapBestEffort(
    TmdbClient client,
  ) async {
    try {
      final results = await Future.wait([
        client.fetchGenres(MediaType.movie),
        client.fetchGenres(MediaType.tv),
      ]);
      return {
        MediaType.movie: {for (final g in results[0]) g.id: g.name},
        MediaType.tv: {for (final g in results[1]) g.id: g.name},
      };
    } on TmdbException catch (e) {
      if (e.kind == TmdbErrorKind.unauthorized ||
          e.kind == TmdbErrorKind.missingKey) {
        rethrow;
      }
      return const {};
    }
  }

  Future<List<SeasonInfo>> _fetchSeasonsBestEffort(
    TmdbClient client,
    int tvId, {
    CancelToken? cancelToken,
  }) async {
    try {
      return await _withRateLimitRetry(
        () => client.fetchTvSeasons(tvId),
        cancelToken: cancelToken,
      );
    } on TmdbException {
      return const [];
    }
  }

  Future<TitleSummary?> _resolveOnTmdb(
    TmdbClient client,
    ImdbEntry entry, {
    required Map<MediaType, Map<int, String>> genreMap,
    CancelToken? cancelToken,
  }) async {
    if (entry.imdbId != null) {
      final found = await _withRateLimitRetry(
        () => client.findByImdbId(entry.imdbId!, cancelToken: cancelToken),
        cancelToken: cancelToken,
      );
      if (found != null) {
        return found.toSummary(genreMap[found.mediaType] ?? const {});
      }
    }

    TmdbSearchItem? best;
    if (entry.preferredMediaType != MediaType.tv && entry.year != null) {
      final page = await _withRateLimitRetry(
        () => client.searchMovies(
          entry.title,
          year: entry.year,
          cancelToken: cancelToken,
        ),
        cancelToken: cancelToken,
      );
      best = _pickBestCandidate(entry, page.results);
    }

    if (best == null) {
      final multiPage = await _withRateLimitRetry(
        () => client.searchMulti(entry.title, cancelToken: cancelToken),
        cancelToken: cancelToken,
      );
      best = _pickBestCandidate(entry, multiPage.results);
    }

    if (best == null) return null;
    return best.toSummary(genreMap[best.mediaType] ?? const {});
  }

  static TmdbSearchItem? _pickBestCandidate(
    ImdbEntry entry,
    List<TmdbSearchItem> candidates,
  ) {
    if (candidates.isEmpty) return null;
    final targetNorm = normalizeTitleKey(entry.title);

    TmdbSearchItem? bestItem;
    var bestScore = -100000;

    for (var i = 0; i < candidates.length; i++) {
      final c = candidates[i];
      var score = 0;
      if (i == 0) {
        score += 45;
      } else if (i == 1) {
        score += 25;
      } else if (i < 5) {
        score += 10;
      }

      if (entry.preferredMediaType != null) {
        score += c.mediaType == entry.preferredMediaType ? 30 : -20;
      }

      final candTitle = normalizeTitleKey(c.title);
      final candOrig = normalizeTitleKey(c.originalTitle);
      if (targetNorm.isNotEmpty) {
        if (candTitle == targetNorm || candOrig == targetNorm) {
          score += 90;
        } else if (candTitle.startsWith(targetNorm) ||
            candOrig.startsWith(targetNorm)) {
          score += 35;
        }
      }

      if (entry.year != null) {
        if (c.year == null) {
          score -= 25;
        } else {
          final diff = (c.year! - entry.year!).abs();
          if (diff == 0) {
            score += 85;
          } else if (diff == 1) {
            score += 45;
          } else if (diff == 2) {
            score += 15;
          } else {
            score -= 75;
          }
        }
      }

      if (score > bestScore) {
        bestScore = score;
        bestItem = c;
      }
    }

    return bestScore < 10 ? null : bestItem;
  }

  Future<T> _withRateLimitRetry<T>(
    Future<T> Function() action, {
    CancelToken? cancelToken,
  }) async {
    const delays = [
      Duration(milliseconds: 1200),
      Duration(milliseconds: 2500),
    ];
    for (var attempt = 0;; attempt++) {
      try {
        return await action();
      } on TmdbException catch (e) {
        if (e.kind == TmdbErrorKind.rateLimited && attempt < delays.length) {
          await Future<void>.delayed(delays[attempt]);
          if (cancelToken?.isCancelled ?? false) {
            throw const TmdbException(TmdbErrorKind.cancelled);
          }
          continue;
        }
        rethrow;
      }
    }
  }

  static _ResolvedImdbItem _mergeDuplicate(
    _ResolvedImdbItem a,
    _ResolvedImdbItem b,
  ) {
    final x = a.entry;
    final y = b.entry;
    final status =
        (x.status == WatchStatus.watched || y.status == WatchStatus.watched)
            ? WatchStatus.watched
            : WatchStatus.planned;
    return _ResolvedImdbItem(
      summary: a.summary,
      seasons: a.seasons.isNotEmpty ? a.seasons : b.seasons,
      entry: UnmatchedImportEntry(
        title: x.title,
        year: x.year ?? y.year,
        imdbId: x.imdbId ?? y.imdbId,
        status: status,
        userRating: y.userRating ?? x.userRating,
        note: y.note ?? x.note,
        isFavorite: x.isFavorite || y.isFavorite,
        addedAt: _earlierDate(x.addedAt, y.addedAt),
        watchedAt: _laterDate(x.watchedAt, y.watchedAt),
      ),
    );
  }

  static DateTime? _earlierDate(DateTime? a, DateTime? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a.isBefore(b) ? a : b;
  }

  static DateTime? _laterDate(DateTime? a, DateTime? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a.isAfter(b) ? a : b;
  }

  Future<({int inserted, int updated, int unchanged})> _persistResolvedItems(
    List<_ResolvedImdbItem> items,
  ) async {
    var inserted = 0;
    var updated = 0;
    var unchanged = 0;

    await _db.transaction(() async {
      final existingRows = await _db.select(_db.libraryItems).get();
      final existingByKey = <TitleKey, LibraryItem>{
        for (final row in existingRows)
          (tmdbId: row.tmdbId, mediaType: row.mediaType): row,
      };
      final now = DateTime.now();

      for (final resolved in items) {
        final summary = resolved.summary;
        final entry = resolved.entry;
        final existing = existingByKey[summary.key];

        if (existing == null) {
          final addedAt = entry.addedAt ?? entry.watchedAt ?? now;
          final watchedAt = entry.status == WatchStatus.watched
              ? (entry.watchedAt ?? addedAt)
              : null;
          final newId = await _db.into(_db.libraryItems).insert(
                LibraryItemsCompanion.insert(
                  tmdbId: summary.tmdbId,
                  mediaType: summary.mediaType,
                  title: summary.title,
                  originalTitle: Value(summary.originalTitle),
                  posterPath: Value(summary.posterPath),
                  overview: Value(summary.overview),
                  releaseYear: Value(summary.releaseYear),
                  status: entry.status,
                  isFavorite: Value(entry.isFavorite),
                  userRating: Value(entry.userRating),
                  note: Value(entry.note),
                  addedAt: addedAt,
                  updatedAt: now,
                  watchedAt: Value(watchedAt),
                ),
              );

          await _db.batch((b) {
            if (summary.genres.isNotEmpty) {
              b.insertAll(
                _db.itemGenres,
                [
                  for (final g in summary.genres)
                    ItemGenresCompanion.insert(
                      itemId: newId,
                      genreId: g.id,
                      genreName: g.name,
                    ),
                ],
                mode: InsertMode.insertOrIgnore,
              );
            }
            if (summary.mediaType == MediaType.tv &&
                resolved.seasons.isNotEmpty) {
              b.insertAllOnConflictUpdate(_db.tvSeasons, [
                for (final s in resolved.seasons)
                  TvSeasonsCompanion.insert(
                    itemId: newId,
                    seasonNumber: s.number,
                    episodeCount: s.episodeCount,
                    name: Value(s.name),
                    airDate: Value(s.airDate),
                  ),
              ]);
              if (entry.status == WatchStatus.watched) {
                final epWatchedAt = watchedAt ?? now;
                b.insertAll(
                  _db.watchedEpisodes,
                  [
                    for (final s in resolved.seasons)
                      for (var ep = 1; ep <= s.episodeCount; ep++)
                        WatchedEpisodesCompanion.insert(
                          itemId: newId,
                          seasonNumber: s.number,
                          episodeNumber: ep,
                          watchedAt: epWatchedAt,
                        ),
                  ],
                  mode: InsertMode.insertOrIgnore,
                );
              }
            }
          });
          inserted++;
        } else {
          final mergedStatus = (existing.status == WatchStatus.watched ||
                  entry.status == WatchStatus.watched)
              ? WatchStatus.watched
              : existing.status;
          final mergedFavorite = existing.isFavorite || entry.isFavorite;
          final mergedRating = entry.userRating ?? existing.userRating;
          final mergedNote = entry.note ?? existing.note;
          final mergedWatchedAt = mergedStatus == WatchStatus.watched
              ? (entry.watchedAt ?? existing.watchedAt ?? now)
              : existing.watchedAt;

          final hasChanges = mergedStatus != existing.status ||
              mergedFavorite != existing.isFavorite ||
              mergedRating != existing.userRating ||
              mergedNote != existing.note ||
              mergedWatchedAt != existing.watchedAt;

          if (hasChanges) {
            await (_db.update(_db.libraryItems)
                  ..where((t) => t.id.equals(existing.id)))
                .write(
              LibraryItemsCompanion(
                status: Value(mergedStatus),
                isFavorite: Value(mergedFavorite),
                userRating: Value(mergedRating),
                note: Value(mergedNote),
                watchedAt: Value(mergedWatchedAt),
                updatedAt: Value(now),
              ),
            );
            if (summary.mediaType == MediaType.tv &&
                existing.status != WatchStatus.watched &&
                mergedStatus == WatchStatus.watched) {
              final seasons = resolved.seasons.isNotEmpty
                  ? resolved.seasons
                  : [
                      for (final s in await (_db.select(_db.tvSeasons)
                            ..where((t) => t.itemId.equals(existing.id)))
                          .get())
                        SeasonInfo(
                          number: s.seasonNumber,
                          episodeCount: s.episodeCount,
                          name: s.name,
                          airDate: s.airDate,
                        ),
                    ];
              if (seasons.isNotEmpty) {
                final epWatchedAt = mergedWatchedAt ?? now;
                await _db.batch(
                  (b) => b.insertAll(
                    _db.watchedEpisodes,
                    [
                      for (final s in seasons)
                        for (var ep = 1; ep <= s.episodeCount; ep++)
                          WatchedEpisodesCompanion.insert(
                            itemId: existing.id,
                            seasonNumber: s.number,
                            episodeNumber: ep,
                            watchedAt: epWatchedAt,
                          ),
                    ],
                    mode: InsertMode.insertOrIgnore,
                  ),
                );
              }
            }
            updated++;
          } else {
            unchanged++;
          }
        }
      }
    });

    return (inserted: inserted, updated: updated, unchanged: unchanged);
  }
}

class _ResolvedImdbItem {
  const _ResolvedImdbItem({
    required this.entry,
    required this.summary,
    required this.seasons,
  });

  final UnmatchedImportEntry entry;
  final TitleSummary summary;
  final List<SeasonInfo> seasons;
}

final imdbImportServiceProvider = Provider<ImdbImportService>((ref) {
  return ImdbImportService(
    ref.watch(appDatabaseProvider),
    () => ref.read(tmdbClientProvider),
  );
});

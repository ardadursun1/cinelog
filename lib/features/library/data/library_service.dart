import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/models/media_type.dart';
import '../../../core/models/title_summary.dart';
import '../../../core/network/tmdb_client.dart';
import '../../episodes/data/episode_dao.dart';
import '../domain/watch_status.dart';
import 'library_dao.dart';

class AddResult {
  const AddResult(this.itemId, {this.seasonError});

  final int itemId;

  /// Set when the title was saved but TV season info could not be fetched.
  final TmdbException? seasonError;
}

class RemovedLibrarySnapshot {
  const RemovedLibrarySnapshot({
    required this.item,
    required this.genres,
    required this.seasons,
    required this.episodes,
    required this.wasFavorite,
    this.tags = const [],
    this.listItems = const [],
    this.watchLogs = const [],
    this.people = const [],
  });

  final LibraryItem item;
  final List<ItemGenre> genres;
  final List<TvSeason> seasons;
  final List<WatchedEpisode> episodes;
  final bool wasFavorite;
  final List<ItemTag> tags;
  final List<CustomListItem> listItems;
  final List<WatchLog> watchLogs;
  final List<ItemPerson> people;
}

enum QuickStatusOutcome { added, updated, removed }

class QuickStatusResult {
  const QuickStatusResult({
    required this.outcome,
    this.removedSnapshot,
    this.seasonError,
  });

  final QuickStatusOutcome outcome;
  final RemovedLibrarySnapshot? removedSnapshot;
  final TmdbException? seasonError;
}

/// Coordinates library writes that also need TMDB (e.g. TV seasons) or
/// multi-table snapshots.
class LibraryService {
  LibraryService(this._db, this._library, this._episodes, this._client);

  final AppDatabase _db;
  final LibraryDao _library;
  final EpisodeDao _episodes;
  final TmdbClient? Function() _client;

  Future<AddResult> add(
    TitleSummary summary,
    WatchStatus status, {
    bool isFavorite = false,
  }) async {
    final id = await _library.add(summary, status, isFavorite: isFavorite);
    if (summary.mediaType != MediaType.tv) return AddResult(id);
    try {
      await refreshSeasons(id, summary.tmdbId);
      if (status == WatchStatus.watched) {
        await _episodes.markAll(id);
      }
      return AddResult(id);
    } on TmdbException catch (e) {
      return AddResult(id, seasonError: e);
    }
  }

  Future<AddResult> setOrAddStatus(
    TitleSummary summary,
    WatchStatus status,
  ) async {
    final existing = await _library.findByKey(summary.key);
    if (existing != null) {
      await _library.setStatus(existing.id, status);
      return AddResult(existing.id);
    }
    return add(summary, status);
  }

  /// Adds the title if absent, switches its status if different, or removes it
  /// (returning a full undo snapshot) when [targetStatus] is clicked a second time.
  Future<QuickStatusResult> toggleQuickStatus(
    TitleSummary summary,
    WatchStatus targetStatus,
  ) async {
    final existing = await _library.findByKey(summary.key);
    if (existing == null) {
      final res = await add(summary, targetStatus);
      return QuickStatusResult(
        outcome: QuickStatusOutcome.added,
        seasonError: res.seasonError,
      );
    }
    if (existing.status != targetStatus) {
      await _library.setStatus(existing.id, targetStatus);
      return const QuickStatusResult(outcome: QuickStatusOutcome.updated);
    }
    final snapshot = await removeWithSnapshot(existing.id);
    return QuickStatusResult(
      outcome: QuickStatusOutcome.removed,
      removedSnapshot: snapshot,
    );
  }

  /// Atomically removes an item while returning a complete snapshot so the
  /// action can be undone without data loss.
  Future<RemovedLibrarySnapshot?> removeWithSnapshot(int itemId) =>
      _db.transaction(() async {
        final item = await _library.findById(itemId);
        if (item == null) return null;

        final genres = await (_db.select(_db.itemGenres)
              ..where((t) => t.itemId.equals(itemId)))
            .get();
        final seasons = await (_db.select(_db.tvSeasons)
              ..where((t) => t.itemId.equals(itemId)))
            .get();
        final episodes = await (_db.select(_db.watchedEpisodes)
              ..where((t) => t.itemId.equals(itemId)))
            .get();
        final tags = await (_db.select(_db.itemTags)
              ..where((t) => t.itemId.equals(itemId)))
            .get();
        final listItems = await (_db.select(_db.customListItems)
              ..where((t) => t.itemId.equals(itemId)))
            .get();
        final watchLogs = await (_db.select(_db.watchLogs)
              ..where((t) => t.itemId.equals(itemId)))
            .get();
        final people = await (_db.select(_db.itemPeople)
              ..where((t) => t.itemId.equals(itemId)))
            .get();

        final wasFavorite = item.isFavorite;
        await _library.remove(itemId);

        return RemovedLibrarySnapshot(
          item: item,
          genres: genres,
          seasons: seasons,
          episodes: episodes,
          wasFavorite: wasFavorite,
          tags: tags,
          listItems: listItems,
          watchLogs: watchLogs,
          people: people,
        );
      });

  Future<void> restoreRemoved(RemovedLibrarySnapshot snapshot) =>
      _db.transaction(() async {
        final src = snapshot.item;
        final key = (tmdbId: src.tmdbId, mediaType: src.mediaType);
        final existing = await _library.findByKey(key);

        final int targetId;
        if (existing != null) {
          targetId = existing.id;
          await (_db.update(_db.libraryItems)
                ..where((t) => t.id.equals(targetId)))
              .write(
            LibraryItemsCompanion(
              title: Value(src.title),
              originalTitle: Value(src.originalTitle),
              posterPath: Value(src.posterPath),
              backdropPath: Value(src.backdropPath),
              overview: Value(src.overview),
              releaseYear: Value(src.releaseYear),
              runtimeMinutes: Value(src.runtimeMinutes),
              status: Value(src.status),
              isFavorite: Value(snapshot.wasFavorite || existing.isFavorite),
              rewatchCount: Value(src.rewatchCount),
              userRating: Value(src.userRating),
              note: Value(src.note),
              addedAt: Value(src.addedAt),
              updatedAt: Value(DateTime.now()),
              watchedAt: Value(src.watchedAt),
              nextAirDate: Value(src.nextAirDate),
              seriesStatus: Value(src.seriesStatus),
            ),
          );
        } else {
          targetId = await _db.into(_db.libraryItems).insert(
                LibraryItemsCompanion.insert(
                  tmdbId: src.tmdbId,
                  mediaType: src.mediaType,
                  title: src.title,
                  originalTitle: Value(src.originalTitle),
                  posterPath: Value(src.posterPath),
                  backdropPath: Value(src.backdropPath),
                  overview: Value(src.overview),
                  releaseYear: Value(src.releaseYear),
                  runtimeMinutes: Value(src.runtimeMinutes),
                  status: src.status,
                  isFavorite: Value(snapshot.wasFavorite),
                  rewatchCount: Value(src.rewatchCount),
                  userRating: Value(src.userRating),
                  note: Value(src.note),
                  addedAt: src.addedAt,
                  updatedAt: src.updatedAt,
                  watchedAt: Value(src.watchedAt),
                  nextAirDate: Value(src.nextAirDate),
                  seriesStatus: Value(src.seriesStatus),
                ),
              );
        }

        final existingListIds = snapshot.listItems.isEmpty
            ? const <int>{}
            : {
                for (final l in await _db.select(_db.customLists).get()) l.id,
              };

        await _db.batch((b) {
          if (snapshot.genres.isNotEmpty) {
            b.insertAll(
              _db.itemGenres,
              [
                for (final g in snapshot.genres)
                  ItemGenresCompanion.insert(
                    itemId: targetId,
                    genreId: g.genreId,
                    genreName: g.genreName,
                  ),
              ],
              mode: InsertMode.insertOrReplace,
            );
          }
          if (snapshot.seasons.isNotEmpty) {
            b.insertAllOnConflictUpdate(_db.tvSeasons, [
              for (final s in snapshot.seasons)
                TvSeasonsCompanion.insert(
                  itemId: targetId,
                  seasonNumber: s.seasonNumber,
                  episodeCount: s.episodeCount,
                  name: Value(s.name),
                  airDate: Value(s.airDate),
                ),
            ]);
          }
          if (snapshot.episodes.isNotEmpty) {
            b.insertAll(
              _db.watchedEpisodes,
              [
                for (final e in snapshot.episodes)
                  WatchedEpisodesCompanion.insert(
                    itemId: targetId,
                    seasonNumber: e.seasonNumber,
                    episodeNumber: e.episodeNumber,
                    watchedAt: e.watchedAt,
                  ),
              ],
              mode: InsertMode.insertOrIgnore,
            );
          }
          if (snapshot.tags.isNotEmpty) {
            b.insertAll(
              _db.itemTags,
              [
                for (final t in snapshot.tags)
                  ItemTagsCompanion.insert(itemId: targetId, tag: t.tag),
              ],
              mode: InsertMode.insertOrIgnore,
            );
          }
          final validListItems = [
            for (final li in snapshot.listItems)
              if (existingListIds.contains(li.listId)) li,
          ];
          if (validListItems.isNotEmpty) {
            b.insertAll(
              _db.customListItems,
              [
                for (final li in validListItems)
                  CustomListItemsCompanion.insert(
                    listId: li.listId,
                    itemId: targetId,
                    addedAt: li.addedAt,
                  ),
              ],
              mode: InsertMode.insertOrIgnore,
            );
          }
          if (snapshot.watchLogs.isNotEmpty) {
            b.insertAll(
              _db.watchLogs,
              [
                for (final wl in snapshot.watchLogs)
                  WatchLogsCompanion.insert(
                    itemId: targetId,
                    watchedAt: wl.watchedAt,
                    userRating: Value(wl.userRating),
                    note: Value(wl.note),
                    isRewatch: Value(wl.isRewatch),
                  ),
              ],
            );
          }
          if (snapshot.people.isNotEmpty) {
            b.insertAll(
              _db.itemPeople,
              [
                for (final p in snapshot.people)
                  ItemPeopleCompanion.insert(
                    itemId: targetId,
                    personId: p.personId,
                    name: p.name,
                    role: p.role,
                    profilePath: Value(p.profilePath),
                  ),
              ],
              mode: InsertMode.insertOrReplace,
            );
          }
        });
      });

  /// Silently removes an auto-created `planned` entry when the user un-favorites
  /// a title right after favoriting it, provided no rating/note/episodes/tags/
  /// list memberships/watch logs exist.
  Future<void> removeIfUnmodifiedPlanned(TitleKey key) =>
      _db.transaction(() async {
        final item = await _library.findByKey(key);
        if (item == null ||
            item.status != WatchStatus.planned ||
            item.userRating != null ||
            (item.note != null && item.note!.isNotEmpty)) {
          return;
        }
        final hasEpisodes = await (_db.select(_db.watchedEpisodes)
              ..where((t) => t.itemId.equals(item.id))
              ..limit(1))
            .getSingleOrNull();
        if (hasEpisodes != null) return;
        final hasTags = await (_db.select(_db.itemTags)
              ..where((t) => t.itemId.equals(item.id))
              ..limit(1))
            .getSingleOrNull();
        if (hasTags != null) return;
        final hasListItems = await (_db.select(_db.customListItems)
              ..where((t) => t.itemId.equals(item.id))
              ..limit(1))
            .getSingleOrNull();
        if (hasListItems != null) return;
        final hasLogs = await (_db.select(_db.watchLogs)
              ..where((t) => t.itemId.equals(item.id))
              ..limit(1))
            .getSingleOrNull();
        if (hasLogs != null) return;
        await _library.remove(item.id);
      });

  Future<void> refreshSeasons(int itemId, int tmdbId) async {
    final client = _client();
    if (client == null) {
      throw const TmdbException(TmdbErrorKind.missingKey);
    }
    final seasons = await client.fetchTvSeasons(tmdbId);
    await _episodes.replaceSeasons(itemId, seasons);
  }
}

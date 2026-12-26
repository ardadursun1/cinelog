import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/models/media_type.dart';
import '../../../core/models/title_summary.dart';
import '../../../core/network/tmdb_models.dart';
import '../../library/domain/watch_status.dart';
import 'auto_backup_service.dart';
import 'backup_codec.dart';

class ImportResult {
  const ImportResult({
    required this.inserted,
    required this.updated,
    required this.errors,
  });

  final int inserted;
  final int updated;
  final List<String> errors;
}

class _BackupSnapshot {
  const _BackupSnapshot(this.items, this.customLists);

  final List<BackupItem> items;
  final List<BackupCustomList> customLists;
}

class BackupService {
  BackupService(this._db, [this._autoBackup]);

  final AppDatabase _db;
  final AutoBackupService? _autoBackup;

  Future<_BackupSnapshot> _readAll() async {
    final items = await _db.select(_db.libraryItems).get();
    final genres = await _db.select(_db.itemGenres).get();
    final seasons = await _db.select(_db.tvSeasons).get();
    final episodes = await _db.select(_db.watchedEpisodes).get();
    final tags = await _db.select(_db.itemTags).get();
    final logs = await _db.select(_db.watchLogs).get();
    final people = await _db.select(_db.itemPeople).get();
    final lists = await (_db.select(_db.customLists)
          ..orderBy([(t) => OrderingTerm.asc(t.sortOrder)]))
        .get();
    final listItems = await _db.select(_db.customListItems).get();

    final keyById = <int, TitleKey>{
      for (final i in items) i.id: (tmdbId: i.tmdbId, mediaType: i.mediaType),
    };

    final genresBy = <int, List<Genre>>{};
    for (final g in genres) {
      (genresBy[g.itemId] ??= []).add(Genre(g.genreId, g.genreName));
    }
    final seasonsBy = <int, List<SeasonInfo>>{};
    for (final s in seasons) {
      (seasonsBy[s.itemId] ??= []).add(SeasonInfo(
        number: s.seasonNumber,
        episodeCount: s.episodeCount,
        name: s.name,
        airDate: s.airDate,
      ));
    }
    final episodesBy = <int, List<BackupEpisode>>{};
    for (final e in episodes) {
      (episodesBy[e.itemId] ??= [])
          .add(BackupEpisode(e.seasonNumber, e.episodeNumber, e.watchedAt));
    }
    final tagsBy = <int, List<String>>{};
    for (final t in tags) {
      (tagsBy[t.itemId] ??= []).add(t.tag);
    }
    final logsBy = <int, List<BackupWatchLog>>{};
    for (final l in logs) {
      (logsBy[l.itemId] ??= []).add(
        BackupWatchLog(
          watchedAt: l.watchedAt,
          userRating: l.userRating,
          note: l.note,
          isRewatch: l.isRewatch,
        ),
      );
    }
    final peopleBy = <int, List<BackupPerson>>{};
    for (final p in people) {
      (peopleBy[p.itemId] ??= []).add(
        BackupPerson(
          personId: p.personId,
          name: p.name,
          role: p.role,
          profilePath: p.profilePath,
        ),
      );
    }
    final listItemsBy = <int, List<BackupCustomListItem>>{};
    for (final li in listItems) {
      final key = keyById[li.itemId];
      if (key == null) continue;
      (listItemsBy[li.listId] ??= []).add(
        BackupCustomListItem(
          tmdbId: key.tmdbId,
          mediaType: key.mediaType,
          addedAt: li.addedAt,
        ),
      );
    }

    return _BackupSnapshot(
      [
        for (final i in items)
          BackupItem(
            tmdbId: i.tmdbId,
            mediaType: i.mediaType,
            title: i.title,
            originalTitle: i.originalTitle,
            posterPath: i.posterPath,
            backdropPath: i.backdropPath,
            overview: i.overview,
            releaseYear: i.releaseYear,
            runtimeMinutes: i.runtimeMinutes,
            status: i.status,
            userRating: i.userRating,
            note: i.note,
            isFavorite: i.isFavorite,
            rewatchCount: i.rewatchCount,
            addedAt: i.addedAt,
            updatedAt: i.updatedAt,
            watchedAt: i.watchedAt,
            nextAirDate: i.nextAirDate,
            seriesStatus: i.seriesStatus,
            genres: genresBy[i.id] ?? const [],
            seasons: seasonsBy[i.id] ?? const [],
            episodes: episodesBy[i.id] ?? const [],
            tags: tagsBy[i.id] ?? const [],
            watchLogs: logsBy[i.id] ?? const [],
            people: peopleBy[i.id] ?? const [],
          ),
      ],
      [
        for (final l in lists)
          BackupCustomList(
            name: l.name,
            iconName: l.iconName,
            sortOrder: l.sortOrder,
            createdAt: l.createdAt,
            items: listItemsBy[l.id] ?? const [],
          ),
      ],
    );
  }

  Future<String> exportJson() async {
    final snapshot = await _readAll();
    return BackupCodec.encode(
      snapshot.items,
      customLists: snapshot.customLists,
    );
  }

  /// Writes to a temp file first and renames, so an interrupted export never
  /// leaves a truncated backup at [path]. Returns the item count.
  Future<int> exportToFile(String path) async {
    final snapshot = await _readAll();
    final json = BackupCodec.encode(
      snapshot.items,
      customLists: snapshot.customLists,
    );
    final tmp = File('$path.tmp');
    try {
      await tmp.writeAsString(json, flush: true);
      await tmp.rename(path);
    } catch (_) {
      if (await tmp.exists()) await tmp.delete();
      rethrow;
    }
    return snapshot.items.length;
  }

  static int _statusPriority(WatchStatus status) => switch (status) {
        WatchStatus.planned => 0,
        WatchStatus.dropped => 1,
        WatchStatus.onHold => 2,
        WatchStatus.watching => 3,
        WatchStatus.watched => 4,
      };

  /// Imports a JSON backup (`v1` or `v2`) inside one transaction.
  /// When [overwriteExisting] is `true`, conflicting entries are overwritten
  /// with backup values after taking an automatic safety snapshot (if an
  /// [AutoBackupService] is attached and the library is non-empty).
  /// When `false`, existing ratings, notes, favorites, and higher-priority
  /// statuses are preserved and only missing fields are filled in.
  /// Throws [BackupFormatException] for unusable files.
  Future<ImportResult> importJson(
    String source, {
    bool overwriteExisting = true,
  }) async {
    final decoded = BackupCodec.decode(source);

    if (overwriteExisting && _autoBackup != null) {
      final existingCount = await _db.select(_db.libraryItems).get();
      if (existingCount.isNotEmpty) {
        final safetyJson = await exportJson();
        await _autoBackup.backupJsonSnapshot(
          safetyJson,
          reason: 'pre_overwrite',
        );
      }
    }

    var inserted = 0;
    var updated = 0;

    await _db.transaction(() async {
      final existing = <TitleKey, LibraryItem>{
        for (final row in await _db.select(_db.libraryItems).get())
          (tmdbId: row.tmdbId, mediaType: row.mediaType): row,
      };
      final itemIdByKey = <TitleKey, int>{
        for (final entry in existing.entries) entry.key: entry.value.id,
      };
      final existingWatchLogSigs = <int, Set<String>>{};
      if (!overwriteExisting) {
        for (final l in await _db.select(_db.watchLogs).get()) {
          (existingWatchLogSigs[l.itemId] ??= <String>{}).add(
            _watchLogSignature(l.watchedAt, l.isRewatch, l.userRating, l.note),
          );
        }
      }

      for (final item in decoded.items) {
        final key = (tmdbId: item.tmdbId, mediaType: item.mediaType);
        final existingRow = existing[key];
        final int id;
        if (existingRow != null) {
          id = existingRow.id;
          final LibraryItemsCompanion updateCompanion;
          if (overwriteExisting) {
            updateCompanion = _toCompanion(
              item,
              fallbackRuntime: existingRow.runtimeMinutes,
              fallbackBackdrop: existingRow.backdropPath,
            );
          } else {
            final mergedStatus =
                _statusPriority(item.status) > _statusPriority(existingRow.status)
                    ? item.status
                    : existingRow.status;
            final mergedRewatch = item.rewatchCount > existingRow.rewatchCount
                ? item.rewatchCount
                : existingRow.rewatchCount;
            updateCompanion = LibraryItemsCompanion(
              status: Value(mergedStatus),
              isFavorite: Value(existingRow.isFavorite || item.isFavorite),
              rewatchCount: Value(mergedRewatch),
              userRating: Value(existingRow.userRating ?? item.userRating),
              note: Value(existingRow.note ?? item.note),
              runtimeMinutes:
                  Value(existingRow.runtimeMinutes ?? item.runtimeMinutes),
              backdropPath:
                  Value(existingRow.backdropPath ?? item.backdropPath),
              nextAirDate: Value(existingRow.nextAirDate ?? item.nextAirDate),
              seriesStatus:
                  Value(existingRow.seriesStatus ?? item.seriesStatus),
              watchedAt: Value(existingRow.watchedAt ?? item.watchedAt),
              updatedAt: Value(DateTime.now()),
            );
          }
          await (_db.update(_db.libraryItems)..where((t) => t.id.equals(id)))
              .write(updateCompanion);
          updated++;
        } else {
          final companion = _toCompanion(item);
          id = await _db.into(_db.libraryItems).insert(companion);
          inserted++;
        }
        itemIdByKey[key] = id;

        if (existingRow == null || overwriteExisting) {
          await (_db.delete(_db.itemGenres)..where((t) => t.itemId.equals(id)))
              .go();
          if (item.tags.isNotEmpty || overwriteExisting) {
            await (_db.delete(_db.itemTags)..where((t) => t.itemId.equals(id)))
                .go();
          }
          if (item.watchLogs.isNotEmpty || overwriteExisting) {
            await (_db.delete(_db.watchLogs)..where((t) => t.itemId.equals(id)))
                .go();
          }
          if (item.people.isNotEmpty || overwriteExisting) {
            await (_db.delete(_db.itemPeople)
                  ..where((t) => t.itemId.equals(id)))
                .go();
          }
        }

        await _db.batch((b) {
          b.insertAll(
            _db.itemGenres,
            [
              for (final g in item.genres)
                ItemGenresCompanion.insert(
                  itemId: id,
                  genreId: g.id,
                  genreName: g.name,
                ),
            ],
            mode: overwriteExisting
                ? InsertMode.insertOrReplace
                : InsertMode.insertOrIgnore,
          );
          if (item.tags.isNotEmpty) {
            b.insertAll(
              _db.itemTags,
              [
                for (final tag in item.tags)
                  ItemTagsCompanion.insert(itemId: id, tag: tag),
              ],
              mode: InsertMode.insertOrIgnore,
            );
          }
          if (item.people.isNotEmpty) {
            b.insertAll(
              _db.itemPeople,
              [
                for (final p in item.people)
                  ItemPeopleCompanion.insert(
                    itemId: id,
                    personId: p.personId,
                    name: p.name,
                    role: p.role,
                    profilePath: Value(p.profilePath),
                  ),
              ],
              mode: overwriteExisting
                  ? InsertMode.insertOrReplace
                  : InsertMode.insertOrIgnore,
            );
          }
          if (item.watchLogs.isNotEmpty) {
            final sigs = existingWatchLogSigs.putIfAbsent(id, () => <String>{});
            final toInsert = <WatchLogsCompanion>[];
            for (final l in item.watchLogs) {
              if (!overwriteExisting) {
                final sig = _watchLogSignature(
                  l.watchedAt,
                  l.isRewatch,
                  l.userRating,
                  l.note,
                );
                if (!sigs.add(sig)) continue;
              }
              toInsert.add(
                WatchLogsCompanion.insert(
                  itemId: id,
                  watchedAt: l.watchedAt,
                  userRating: Value(l.userRating),
                  note: Value(l.note),
                  isRewatch: Value(l.isRewatch),
                ),
              );
            }
            if (toInsert.isNotEmpty) {
              b.insertAll(_db.watchLogs, toInsert);
            }
          }
          if (item.mediaType == MediaType.tv) {
            b.insertAllOnConflictUpdate(_db.tvSeasons, [
              for (final s in item.seasons)
                TvSeasonsCompanion.insert(
                  itemId: id,
                  seasonNumber: s.number,
                  episodeCount: s.episodeCount,
                  name: Value(s.name),
                  airDate: Value(s.airDate),
                ),
            ]);
            b.insertAll(
              _db.watchedEpisodes,
              [
                for (final e in item.episodes)
                  WatchedEpisodesCompanion.insert(
                    itemId: id,
                    seasonNumber: e.season,
                    episodeNumber: e.episode,
                    watchedAt: e.watchedAt,
                  ),
              ],
              mode: InsertMode.insertOrIgnore,
            );
          }
        });
      }

      if (decoded.customLists.isNotEmpty) {
        final existingLists = {
          for (final l in await _db.select(_db.customLists).get()) l.name: l.id,
        };
        for (final list in decoded.customLists) {
          var listId = existingLists[list.name];
          if (listId == null) {
            listId = await _db.into(_db.customLists).insert(
                  CustomListsCompanion.insert(
                    name: list.name,
                    iconName: Value(list.iconName),
                    sortOrder: Value(list.sortOrder),
                    createdAt: list.createdAt,
                  ),
                );
            existingLists[list.name] = listId;
          } else if (overwriteExisting) {
            await (_db.update(_db.customLists)
                  ..where((t) => t.id.equals(listId!)))
                .write(
              CustomListsCompanion(
                iconName: Value(list.iconName),
                sortOrder: Value(list.sortOrder),
              ),
            );
            await (_db.delete(_db.customListItems)
                  ..where((t) => t.listId.equals(listId!)))
                .go();
          }

          final entries = <CustomListItemsCompanion>[];
          for (final li in list.items) {
            final itemId =
                itemIdByKey[(tmdbId: li.tmdbId, mediaType: li.mediaType)];
            if (itemId != null) {
              entries.add(
                CustomListItemsCompanion.insert(
                  listId: listId,
                  itemId: itemId,
                  addedAt: li.addedAt,
                ),
              );
            }
          }
          if (entries.isNotEmpty) {
            await _db.batch(
              (b) => b.insertAll(
                _db.customListItems,
                entries,
                mode: InsertMode.insertOrIgnore,
              ),
            );
          }
        }
      }
    });

    return ImportResult(
      inserted: inserted,
      updated: updated,
      errors: decoded.errors,
    );
  }

  static String _watchLogSignature(
    DateTime watchedAt,
    bool isRewatch,
    int? userRating,
    String? note,
  ) =>
      '${watchedAt.toUtc().millisecondsSinceEpoch}|${isRewatch ? 1 : 0}|'
      '${userRating ?? ''}|${note ?? ''}';

  static LibraryItemsCompanion _toCompanion(
    BackupItem i, {
    int? fallbackRuntime,
    String? fallbackBackdrop,
  }) =>
      LibraryItemsCompanion.insert(
        tmdbId: i.tmdbId,
        mediaType: i.mediaType,
        title: i.title,
        originalTitle: Value(i.originalTitle),
        posterPath: Value(i.posterPath),
        backdropPath: Value(i.backdropPath ?? fallbackBackdrop),
        overview: Value(i.overview),
        releaseYear: Value(i.releaseYear),
        runtimeMinutes: Value(i.runtimeMinutes ?? fallbackRuntime),
        status: i.status,
        isFavorite: Value(i.isFavorite),
        rewatchCount: Value(i.rewatchCount),
        userRating: Value(i.userRating),
        note: Value(i.note),
        addedAt: i.addedAt,
        updatedAt: i.updatedAt,
        watchedAt: Value(i.watchedAt),
        nextAirDate: Value(i.nextAirDate),
        seriesStatus: Value(i.seriesStatus),
      );
}

final backupServiceProvider = Provider<BackupService>(
  (ref) => BackupService(
    ref.watch(appDatabaseProvider),
    ref.watch(autoBackupServiceProvider),
  ),
);

import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/tables.dart';
import '../../../core/models/title_summary.dart';
import '../../library/domain/library_entry.dart';
import '../../library/domain/watch_status.dart';

class DiaryEntry {
  const DiaryEntry({
    required this.itemId,
    required this.summary,
    required this.date,
    this.userRating,
    this.note,
    this.isRewatch = false,
    this.watchLogId,
    this.episodeCode,
  });

  final int itemId;
  final TitleSummary summary;
  final DateTime date;
  final int? userRating;
  final String? note;
  final bool isRewatch;
  final int? watchLogId;
  final String? episodeCode;

  bool get isEpisode => episodeCode != null;
}

class WatchLogDao {
  WatchLogDao(this._db);

  final AppDatabase _db;

  Stream<List<WatchLog>> watchLogsForItem(int itemId) =>
      (_db.select(_db.watchLogs)
            ..where((t) => t.itemId.equals(itemId))
            ..orderBy([
              (t) => OrderingTerm.desc(t.watchedAt),
              (t) => OrderingTerm.desc(t.id),
            ]))
          .watch();

  /// Inserts a watch log entry. If [isRewatch] is true, increments the parent
  /// item's `rewatchCount`. Always promotes status to `watched` and updates
  /// `watchedAt` when null or newer.
  Future<int> logWatch(
    int itemId, {
    required DateTime watchedAt,
    int? userRating,
    String? note,
    bool isRewatch = false,
  }) {
    if (userRating != null && (userRating < 1 || userRating > 10)) {
      throw ArgumentError.value(
        userRating,
        'userRating',
        'must be between 1 and 10',
      );
    }
    final trimmedNote = note?.trim();
    final safeNote = (trimmedNote == null || trimmedNote.isEmpty)
        ? null
        : (trimmedNote.length <= kNoteMaxLength
            ? trimmedNote
            : trimmedNote.substring(0, kNoteMaxLength));

    return _db.transaction(() async {
      final item = await (_db.select(_db.libraryItems)
            ..where((t) => t.id.equals(itemId)))
          .getSingleOrNull();
      if (item == null) {
        throw StateError('Library item $itemId not found');
      }

      final logId = await _db.into(_db.watchLogs).insert(
            WatchLogsCompanion.insert(
              itemId: itemId,
              watchedAt: watchedAt,
              userRating: Value(userRating),
              note: Value(safeNote),
              isRewatch: Value(isRewatch),
            ),
          );

      final nextWatchedAt =
          item.watchedAt == null || watchedAt.isAfter(item.watchedAt!)
              ? watchedAt
              : item.watchedAt;
      final nextRewatchCount =
          isRewatch ? item.rewatchCount + 1 : item.rewatchCount;

      await (_db.update(_db.libraryItems)..where((t) => t.id.equals(itemId)))
          .write(
        LibraryItemsCompanion(
          status: const Value(WatchStatus.watched),
          watchedAt: Value(nextWatchedAt),
          rewatchCount: Value(nextRewatchCount),
          updatedAt: Value(DateTime.now()),
        ),
      );
      return logId;
    });
  }

  Future<void> deleteLog(int logId) => _db.transaction(() async {
        final log = await (_db.select(_db.watchLogs)
              ..where((t) => t.id.equals(logId)))
            .getSingleOrNull();
        if (log == null) return;

        await (_db.delete(_db.watchLogs)..where((t) => t.id.equals(logId)))
            .go();

        if (log.isRewatch) {
          final item = await (_db.select(_db.libraryItems)
                ..where((t) => t.id.equals(log.itemId)))
              .getSingleOrNull();
          if (item != null) {
            final nextCount =
                item.rewatchCount > 0 ? item.rewatchCount - 1 : 0;
            await (_db.update(_db.libraryItems)
                  ..where((t) => t.id.equals(item.id)))
                .write(
              LibraryItemsCompanion(
                rewatchCount: Value(nextCount),
                updatedAt: Value(DateTime.now()),
              ),
            );
          }
        }
      });

  Future<void> updateWatchedAt(int itemId, DateTime? watchedAt) =>
      (_db.update(_db.libraryItems)..where((t) => t.id.equals(itemId))).write(
        LibraryItemsCompanion(
          watchedAt: Value(watchedAt),
          updatedAt: Value(DateTime.now()),
        ),
      );

  /// Streams a unified chronological timeline combining:
  /// (a) explicit `watch_logs`,
  /// (b) `watched` library items with `watchedAt != null` that have no logs,
  /// (c) `watched_episodes`.
  Stream<List<DiaryEntry>> watchDiaryEntries() async* {
    yield await _loadDiaryEntries();
    final updates = _db.tableUpdates(
      TableUpdateQuery.onAllTables([
        _db.libraryItems,
        _db.watchLogs,
        _db.watchedEpisodes,
        _db.itemGenres,
      ]),
    );
    await for (final _ in updates) {
      yield await _loadDiaryEntries();
    }
  }

  Future<List<DiaryEntry>> _loadDiaryEntries() async {
    final results = await Future.wait([
      _db.select(_db.libraryItems).get(),
      _db.select(_db.watchLogs).get(),
      _db.select(_db.watchedEpisodes).get(),
      _db.select(_db.itemGenres).get(),
    ]);

    final items = results[0] as List<LibraryItem>;
    if (items.isEmpty) return const [];

    final logs = results[1] as List<WatchLog>;
    final episodes = results[2] as List<WatchedEpisode>;
    final genreRows = results[3] as List<ItemGenre>;

    final genresByItem = <int, List<Genre>>{};
    for (final g in genreRows) {
      (genresByItem[g.itemId] ??= []).add(Genre(g.genreId, g.genreName));
    }

    final itemsById = <int, LibraryItem>{
      for (final item in items) item.id: item,
    };
    final summaryById = <int, TitleSummary>{
      for (final item in items)
        item.id: TitleSummary(
          tmdbId: item.tmdbId,
          mediaType: item.mediaType,
          title: item.title,
          originalTitle: item.originalTitle,
          posterPath: item.posterPath,
          overview: item.overview,
          releaseYear: item.releaseYear,
          runtimeMinutes: item.runtimeMinutes,
          genres: genresByItem[item.id] ?? const [],
        ),
    };

    final diary = <DiaryEntry>[];
    final itemsWithLogs = <int>{};

    for (final log in logs) {
      final item = itemsById[log.itemId];
      final summary = summaryById[log.itemId];
      if (item == null || summary == null) continue;
      itemsWithLogs.add(log.itemId);
      diary.add(
        DiaryEntry(
          itemId: log.itemId,
          summary: summary,
          date: log.watchedAt,
          userRating: log.userRating ?? item.userRating,
          note: log.note ?? item.note,
          isRewatch: log.isRewatch,
          watchLogId: log.id,
        ),
      );
    }

    for (final item in items) {
      if (item.status == WatchStatus.watched &&
          item.watchedAt != null &&
          !itemsWithLogs.contains(item.id)) {
        final summary = summaryById[item.id]!;
        diary.add(
          DiaryEntry(
            itemId: item.id,
            summary: summary,
            date: item.watchedAt!,
            userRating: item.userRating,
            note: item.note,
          ),
        );
      }
    }

    for (final ep in episodes) {
      final summary = summaryById[ep.itemId];
      if (summary == null) continue;
      diary.add(
        DiaryEntry(
          itemId: ep.itemId,
          summary: summary,
          date: ep.watchedAt,
          episodeCode: formatEpisodeCode(ep.seasonNumber, ep.episodeNumber),
        ),
      );
    }

    diary.sort((a, b) => b.date.compareTo(a.date));
    return diary;
  }
}

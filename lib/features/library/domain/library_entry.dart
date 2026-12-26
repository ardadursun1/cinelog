import '../../../core/database/app_database.dart';
import '../../../core/l10n/app_language.dart';
import '../../../core/models/media_type.dart';
import '../../../core/models/title_summary.dart';
import 'watch_status.dart';

String formatEpisodeCode(int season, int episode) {
  final s = season.toString().padLeft(2, '0');
  final e = episode.toString().padLeft(2, '0');
  return 'S${s}E$e';
}

class LibraryEntry {
  const LibraryEntry({
    required this.item,
    required this.genres,
    required this.watchedEpisodeCount,
    required this.totalEpisodeCount,
    this.seasonCounts = const [],
    this.seasonAirDates = const {},
    this.watchedEpisodes = const {},
    this.tags = const [],
    this.customListIds = const {},
    this.lastSeason,
    this.lastEpisode,
  });

  final LibraryItem item;
  final List<Genre> genres;
  final List<(int season, int episodeCount)> seasonCounts;
  final Map<int, DateTime> seasonAirDates;
  final Set<(int season, int episode)> watchedEpisodes;
  final List<String> tags;
  final Set<int> customListIds;
  final int watchedEpisodeCount;
  final int totalEpisodeCount;
  final int? lastSeason;
  final int? lastEpisode;

  TitleKey get key => (tmdbId: item.tmdbId, mediaType: item.mediaType);

  bool get isTv => item.mediaType == MediaType.tv;

  String? get progressLabel {
    if (!isTv || item.status == WatchStatus.planned) return null;
    if (lastSeason == null || lastEpisode == null) return null;
    final position = formatEpisodeCode(lastSeason!, lastEpisode!);
    return totalEpisodeCount > 0
        ? '$position · $watchedEpisodeCount/$totalEpisodeCount'
        : position;
  }

  /// Total episode count across seasons whose air date is null or `<= today`.
  int airedEpisodeCount([DateTime? now]) {
    if (seasonCounts.isEmpty) return 0;
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    var total = 0;
    for (final (sNum, epCount) in seasonCounts) {
      final seasonAir = seasonAirDates[sNum];
      if (seasonAir != null) {
        final airDay = DateTime(seasonAir.year, seasonAir.month, seasonAir.day);
        if (airDay.isAfter(today)) continue;
      }
      total += epCount;
    }
    return total;
  }

  /// Returns a compact airing badge label for TV shows when `nextAirDate` is known
  /// or when a previously watched show has newly aired unwatched episodes.
  String? airingBadgeFor(AppLanguage lang, {DateTime? now}) {
    if (!isTv) return null;
    final ref = now ?? DateTime.now();
    final today = DateTime(ref.year, ref.month, ref.day);
    final nextAir = item.nextAirDate;
    if (nextAir != null) {
      final airDay = DateTime(nextAir.year, nextAir.month, nextAir.day);
      if (airDay.isAfter(today)) {
        final d = nextAir.day.toString().padLeft(2, '0');
        final m = nextAir.month.toString().padLeft(2, '0');
        return lang.pick('Yeni Bölüm: $d.$m', 'Next Ep: $d.$m');
      }
    }
    if (item.status == WatchStatus.watching &&
        nextAir != null &&
        nextEpisode != null) {
      return lang.pick('Yeni Bölüm', 'New Episode');
    }
    if (item.status == WatchStatus.watched &&
        watchedEpisodeCount > 0 &&
        airedEpisodeCount(ref) > watchedEpisodeCount) {
      return lang.pick('Yeni Bölüm', 'New Episode');
    }
    return null;
  }

  /// Returns the first unwatched `(season, episode)` in chronological order
  /// (skipping unaired future seasons and never skipping gaps between watched
  /// episodes), or `null` if it is a movie or already completed.
  (int season, int episode)? get nextEpisode {
    if (!isTv ||
        item.status == WatchStatus.watched ||
        item.status == WatchStatus.dropped) {
      return null;
    }
    if (totalEpisodeCount > 0 && watchedEpisodeCount >= totalEpisodeCount) {
      return null;
    }

    if (seasonCounts.isNotEmpty) {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      for (final (sNum, epCount) in seasonCounts) {
        final seasonAir = seasonAirDates[sNum];
        if (seasonAir != null) {
          final airDay = DateTime(seasonAir.year, seasonAir.month, seasonAir.day);
          if (airDay.isAfter(today)) continue;
        }
        for (var ep = 1; ep <= epCount; ep++) {
          if (!watchedEpisodes.contains((sNum, ep))) {
            return (sNum, ep);
          }
        }
      }
      return null;
    }

    final lastS = lastSeason;
    final lastE = lastEpisode;
    if (lastS == null || lastE == null) {
      return (1, 1);
    }
    return (lastS, lastE + 1);
  }

  String? get nextEpisodeLabel {
    final next = nextEpisode;
    if (next == null) return null;
    return '${formatEpisodeCode(next.$1, next.$2)} → ✓';
  }

  TitleSummary toSummary() => TitleSummary(
        tmdbId: item.tmdbId,
        mediaType: item.mediaType,
        title: item.title,
        originalTitle: item.originalTitle,
        posterPath: item.posterPath,
        overview: item.overview,
        releaseYear: item.releaseYear,
        runtimeMinutes: item.runtimeMinutes,
        genres: genres,
      );
}

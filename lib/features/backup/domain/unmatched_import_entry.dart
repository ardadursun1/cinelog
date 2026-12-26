import '../../library/domain/watch_status.dart';

/// Carries original import metadata (rating, note, dates, favorite flag) for
/// an entry that could not be matched automatically on TMDB so the user can
/// resolve it manually without losing data.
class UnmatchedImportEntry {
  const UnmatchedImportEntry({
    required this.title,
    this.year,
    this.imdbId,
    required this.status,
    this.userRating,
    this.note,
    this.isFavorite = false,
    this.addedAt,
    this.watchedAt,
  });

  final String title;
  final int? year;
  final String? imdbId;
  final WatchStatus status;
  final int? userRating;
  final String? note;
  final bool isFavorite;
  final DateTime? addedAt;
  final DateTime? watchedAt;

  String get displayLabel => year != null ? '$title ($year)' : title;
}

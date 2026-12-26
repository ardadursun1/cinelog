import '../../../core/database/tables.dart';
import '../../../core/l10n/app_language.dart';
import '../../../core/models/media_type.dart';
import '../../../core/network/tmdb_models.dart';
import '../../../core/utils/tr_normalize.dart';
import '../../library/domain/watch_status.dart';
import '../domain/unmatched_import_entry.dart';
import 'letterboxd_codec.dart';

enum ImdbFileKind {
  watchlist,
  list,
  ratings,
}

class ImdbFormatException implements Exception {
  const ImdbFormatException(this.messageTr, this.messageEn);

  final String messageTr;
  final String messageEn;

  String messageFor(AppLanguage lang) => lang.pick(messageTr, messageEn);

  @override
  String toString() => 'ImdbFormatException: $messageEn';
}

class ImdbEntry {
  const ImdbEntry({
    this.imdbId,
    required this.title,
    this.year,
    this.preferredMediaType,
    required this.status,
    this.userRating,
    this.note,
    this.addedAt,
    this.watchedAt,
  });

  final String? imdbId;
  final String title;
  final int? year;
  final MediaType? preferredMediaType;
  final WatchStatus status;
  final int? userRating;
  final String? note;
  final DateTime? addedAt;
  final DateTime? watchedAt;

  String get displayLabel => year != null ? '$title ($year)' : title;

  UnmatchedImportEntry toUnmatched() => UnmatchedImportEntry(
        title: title,
        year: year,
        imdbId: imdbId,
        status: status,
        userRating: userRating,
        note: note,
        addedAt: addedAt,
        watchedAt: watchedAt,
      );
}

class ImdbParseResult {
  const ImdbParseResult({
    required this.entries,
    required this.skippedRows,
  });

  final List<ImdbEntry> entries;
  final int skippedRows;
}

/// Zero-dependency IMDb CSV parser (`ratings.csv`, `watchlist.csv`, `list.csv`)
/// reusing the RFC 4180 CSV parser from [LetterboxdCodec].
abstract final class ImdbCodec {
  static final RegExp _imdbIdPattern = RegExp(r'^tt\d{5,12}$');
  static const int _maxTitleLength = 500;

  static ImdbParseResult decodeCsvFiles(
    List<({String fileName, String content})> files,
  ) {
    if (files.isEmpty) {
      throw const ImdbFormatException(
        'İçe aktarılacak IMDb CSV dosyası seçilmedi.',
        'No IMDb CSV files selected for import.',
      );
    }

    final classified = <({ImdbFileKind kind, List<List<String>> rows})>[];
    for (final file in files) {
      final rows = LetterboxdCodec.parseCsv(file.content);
      if (rows.isEmpty) continue;
      final kind = classifyCsv(file.fileName, rows.first);
      if (kind != null) {
        classified.add((kind: kind, rows: rows));
      }
    }

    if (classified.isEmpty) {
      throw const ImdbFormatException(
        'Seçilen CSV dosyası geçerli bir IMDb dışa aktarma formatında değil (Const, Title, Your Rating vb.).',
        'Selected CSV file does not match a valid IMDb export format (Const, Title, Your Rating, etc.).',
      );
    }

    const order = [
      ImdbFileKind.watchlist,
      ImdbFileKind.list,
      ImdbFileKind.ratings,
    ];
    classified.sort(
      (a, b) => order.indexOf(a.kind).compareTo(order.indexOf(b.kind)),
    );

    final accumulators = <String, _ImdbAccumulator>{};
    var skippedRows = 0;

    for (final file in classified) {
      final rows = file.rows;
      if (rows.length <= 1) continue;

      final headerIndex = <String, int>{};
      final headers = rows.first;
      for (var c = 0; c < headers.length; c++) {
        headerIndex.putIfAbsent(_normalizeHeader(headers[c]), () => c);
      }

      String? cellAt(List<String> row, List<String> candidates) {
        for (final key in candidates) {
          final idx = headerIndex[key];
          if (idx != null && idx < row.length) {
            final v = row[idx].trim();
            if (v.isNotEmpty) return v;
          }
        }
        return null;
      }

      for (var r = 1; r < rows.length; r++) {
        final row = rows[r];
        final rawConst = cellAt(row, const ['const', 'imdbid', 'id']);
        final validImdbId = _sanitizeImdbId(rawConst);
        final rawTitle = cellAt(row, const ['title', 'originaltitle', 'name']);

        if ((rawTitle == null || rawTitle.isEmpty) && validImdbId == null) {
          skippedRows++;
          continue;
        }

        final title = _clipText(
          rawTitle ?? validImdbId!,
          _maxTitleLength,
        );
        final rawYear = cellAt(row, const ['year']);
        final parsedYear = rawYear != null ? int.tryParse(rawYear) : null;
        final year = isValidYear(parsedYear) ? parsedYear : null;
        final preferredType = _parseTitleType(
          cellAt(row, const ['titletype', 'type']),
        );

        final dedupKey = validImdbId != null
            ? 'imdb:$validImdbId'
            : '${normalizeTitleKey(title)}|${year ?? ''}';

        final acc = accumulators.putIfAbsent(
          dedupKey,
          () => _ImdbAccumulator(
            imdbId: validImdbId,
            title: title,
            year: year,
            preferredMediaType: preferredType,
          ),
        );
        acc.imdbId ??= validImdbId;
        acc.year ??= year;
        acc.preferredMediaType ??= preferredType;

        final dateRated = _parseDate(cellAt(row, const ['daterated']));
        final created = _parseDate(
          cellAt(row, const ['created', 'dateadded', 'modified']),
        );
        final rating = _parseRating(
          cellAt(row, const ['yourrating', 'rating']),
        );
        final note = _cleanNote(
          cellAt(row, const ['description', 'comment', 'note', 'review']),
        );

        acc.recordEarliestAdded(created ?? dateRated);
        if (note != null && acc.note == null) {
          acc.note = note;
        }

        switch (file.kind) {
          case ImdbFileKind.watchlist:
          case ImdbFileKind.list:
            acc.markPlanned();
            if (rating != null) {
              acc.markWatched(dateRated ?? created);
              acc.rating = rating;
            }
          case ImdbFileKind.ratings:
            acc.markWatched(dateRated ?? created);
            if (rating != null) {
              acc.rating = rating;
            }
        }
      }
    }

    final entries = [for (final acc in accumulators.values) acc.build()];
    if (entries.isEmpty) {
      throw const ImdbFormatException(
        'Seçilen IMDb dosyasında içe aktarılabilecek kayıt bulunamadı.',
        'No importable entries were found in the selected IMDb file.',
      );
    }

    return ImdbParseResult(entries: entries, skippedRows: skippedRows);
  }

  static ImdbFileKind? classifyCsv(String fileName, List<String> rawHeaders) {
    final headers = {for (final h in rawHeaders) _normalizeHeader(h)};
    final hasIdentity = headers.contains('const') || headers.contains('title');
    if (!hasIdentity) return null;

    final lowerName =
        fileName.replaceAll('\\', '/').split('/').last.toLowerCase();
    if (lowerName.contains('watchlist')) return ImdbFileKind.watchlist;
    if (headers.contains('yourrating') ||
        headers.contains('daterated') ||
        lowerName.contains('rating')) {
      return ImdbFileKind.ratings;
    }
    if (headers.contains('const') ||
        headers.contains('titletype') ||
        headers.contains('created')) {
      return lowerName.contains('list') ? ImdbFileKind.list : ImdbFileKind.watchlist;
    }
    return null;
  }

  static MediaType? _parseTitleType(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final norm = _normalizeHeader(raw);
    if (norm == 'tvseries' ||
        norm == 'tvminiseries' ||
        norm == 'tvepisode' ||
        norm == 'tvspecial' ||
        norm == 'tvshort') {
      return MediaType.tv;
    }
    if (norm == 'movie' ||
        norm == 'tvmovie' ||
        norm == 'short' ||
        norm == 'video' ||
        norm == 'documentary') {
      return MediaType.movie;
    }
    return null;
  }

  static String? _sanitizeImdbId(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim().toLowerCase();
    return _imdbIdPattern.hasMatch(trimmed) ? trimmed : null;
  }

  static int? _parseRating(String? raw) {
    if (raw == null) return null;
    final val = double.tryParse(raw.replaceAll(',', '.'));
    if (val == null || val < 1 || val > 10) return null;
    return val.round().clamp(1, 10);
  }

  static DateTime? _parseDate(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null || parsed.year < 1900 || parsed.year > 2100) return null;
    return parsed.isUtc ? parsed.toLocal() : parsed;
  }

  static String? _cleanNote(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.length <= kNoteMaxLength) return trimmed;
    return '${trimmed.substring(0, kNoteMaxLength - 1).trimRight()}…';
  }

  static String _normalizeHeader(String raw) =>
      raw.trim().toLowerCase().replaceAll(RegExp(r'[\s_\-]+'), '');

  static String _clipText(String value, int maxLength) {
    final trimmed = value.trim();
    return trimmed.length <= maxLength
        ? trimmed
        : trimmed.substring(0, maxLength);
  }
}

class _ImdbAccumulator {
  _ImdbAccumulator({
    this.imdbId,
    required this.title,
    this.year,
    this.preferredMediaType,
  });

  String? imdbId;
  final String title;
  int? year;
  MediaType? preferredMediaType;

  bool _hasWatched = false;
  bool _hasPlanned = false;
  int? rating;
  String? note;
  DateTime? _earliestAddedAt;
  DateTime? _latestWatchedAt;

  void recordEarliestAdded(DateTime? date) {
    if (date == null) return;
    if (_earliestAddedAt == null || date.isBefore(_earliestAddedAt!)) {
      _earliestAddedAt = date;
    }
  }

  void markPlanned() {
    _hasPlanned = true;
  }

  void markWatched(DateTime? watchedDate) {
    _hasWatched = true;
    if (watchedDate != null) {
      if (_latestWatchedAt == null || watchedDate.isAfter(_latestWatchedAt!)) {
        _latestWatchedAt = watchedDate;
      }
    }
  }

  ImdbEntry build() {
    final status = _hasWatched || !_hasPlanned
        ? WatchStatus.watched
        : WatchStatus.planned;
    return ImdbEntry(
      imdbId: imdbId,
      title: title,
      year: year,
      preferredMediaType: preferredMediaType,
      status: status,
      userRating: rating,
      note: note,
      addedAt: _earliestAddedAt,
      watchedAt: status == WatchStatus.watched
          ? (_latestWatchedAt ?? _earliestAddedAt)
          : null,
    );
  }
}

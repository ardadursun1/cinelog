import 'dart:convert';

import '../../../core/database/tables.dart';
import '../../../core/l10n/app_language.dart';
import '../../../core/models/media_type.dart';
import '../../../core/models/title_summary.dart';
import '../../../core/network/tmdb_models.dart';
import '../../library/domain/watch_status.dart';

const String kBackupAppId = 'movie_tracker';
const String _kAltBackupAppId = 'cinelog';
const int kBackupSchemaVersion = 2;
const int kMaxBackupBytes = 20 * 1024 * 1024;
const int _maxItems = 100000;
const int _maxEpisodesPerItem = 100000;
const int _maxTagsPerItem = 100;
const int _maxWatchLogsPerItem = 1000;
const int _maxPeoplePerItem = 200;
const int _maxCustomLists = 500;
const int _maxItemsPerList = 50000;

class BackupEpisode {
  const BackupEpisode(this.season, this.episode, this.watchedAt);

  final int season;
  final int episode;
  final DateTime watchedAt;
}

class BackupWatchLog {
  const BackupWatchLog({
    required this.watchedAt,
    this.userRating,
    this.note,
    this.isRewatch = false,
  });

  final DateTime watchedAt;
  final int? userRating;
  final String? note;
  final bool isRewatch;
}

class BackupPerson {
  const BackupPerson({
    required this.personId,
    required this.name,
    required this.role,
    this.profilePath,
  });

  final int personId;
  final String name;
  final String role;
  final String? profilePath;
}

class BackupCustomListItem {
  const BackupCustomListItem({
    required this.tmdbId,
    required this.mediaType,
    required this.addedAt,
  });

  final int tmdbId;
  final MediaType mediaType;
  final DateTime addedAt;
}

class BackupCustomList {
  const BackupCustomList({
    required this.name,
    this.iconName = 'list',
    this.sortOrder = 0,
    required this.createdAt,
    this.items = const [],
  });

  final String name;
  final String iconName;
  final int sortOrder;
  final DateTime createdAt;
  final List<BackupCustomListItem> items;
}

class BackupItem {
  const BackupItem({
    required this.tmdbId,
    required this.mediaType,
    required this.title,
    this.originalTitle = '',
    this.posterPath,
    this.backdropPath,
    this.overview = '',
    this.releaseYear,
    this.runtimeMinutes,
    required this.status,
    this.userRating,
    this.note,
    this.isFavorite = false,
    this.rewatchCount = 0,
    required this.addedAt,
    required this.updatedAt,
    this.watchedAt,
    this.nextAirDate,
    this.seriesStatus,
    this.genres = const [],
    this.seasons = const [],
    this.episodes = const [],
    this.tags = const [],
    this.watchLogs = const [],
    this.people = const [],
  });

  final int tmdbId;
  final MediaType mediaType;
  final String title;
  final String originalTitle;
  final String? posterPath;
  final String? backdropPath;
  final String overview;
  final int? releaseYear;
  final int? runtimeMinutes;
  final WatchStatus status;
  final int? userRating;
  final String? note;
  final bool isFavorite;
  final int rewatchCount;
  final DateTime addedAt;
  final DateTime updatedAt;
  final DateTime? watchedAt;
  final DateTime? nextAirDate;
  final String? seriesStatus;
  final List<Genre> genres;
  final List<SeasonInfo> seasons;
  final List<BackupEpisode> episodes;
  final List<String> tags;
  final List<BackupWatchLog> watchLogs;
  final List<BackupPerson> people;
}

class BackupDecodeResult {
  const BackupDecodeResult(
    this.items,
    this.errors, {
    this.customLists = const [],
    this.schemaVersion = kBackupSchemaVersion,
  });

  final List<BackupItem> items;
  final List<String> errors;
  final List<BackupCustomList> customLists;
  final int schemaVersion;
}

class BackupFormatException implements Exception {
  const BackupFormatException(this.message, [this.messageEn]);

  final String message;
  final String? messageEn;

  String messageFor(AppLanguage lang) =>
      lang.isEn ? (messageEn ?? message) : message;

  @override
  String toString() => 'BackupFormatException: $message';
}

/// Pure JSON <-> model conversion with strict validation of untrusted input.
/// Writes `schemaVersion: 2` and remains backward-compatible with `v1` backups.
abstract final class BackupCodec {
  static String encode(
    List<BackupItem> items, {
    List<BackupCustomList> customLists = const [],
    DateTime? exportedAt,
  }) {
    final data = {
      'app': kBackupAppId,
      'schemaVersion': kBackupSchemaVersion,
      'exportedAt': (exportedAt ?? DateTime.now()).toUtc().toIso8601String(),
      'items': [for (final item in items) _encodeItem(item)],
      if (customLists.isNotEmpty)
        'customLists': [for (final list in customLists) _encodeList(list)],
    };
    return const JsonEncoder.withIndent('  ').convert(data);
  }

  static Map<String, Object?> _encodeList(BackupCustomList list) => {
        'name': list.name,
        'iconName': list.iconName,
        'sortOrder': list.sortOrder,
        'createdAt': list.createdAt.toUtc().toIso8601String(),
        'items': [
          for (final entry in list.items)
            {
              'tmdbId': entry.tmdbId,
              'mediaType': entry.mediaType.name,
              'addedAt': entry.addedAt.toUtc().toIso8601String(),
            },
        ],
      };

  static Map<String, Object?> _encodeItem(BackupItem i) => {
        'tmdbId': i.tmdbId,
        'mediaType': i.mediaType.name,
        'title': i.title,
        'originalTitle': i.originalTitle,
        'posterPath': i.posterPath,
        if (i.backdropPath != null) 'backdropPath': i.backdropPath,
        'overview': i.overview,
        'releaseYear': i.releaseYear,
        if (i.runtimeMinutes != null) 'runtimeMinutes': i.runtimeMinutes,
        'status': i.status.name,
        'userRating': i.userRating,
        'note': i.note,
        if (i.isFavorite) 'isFavorite': true,
        if (i.rewatchCount > 0) 'rewatchCount': i.rewatchCount,
        'addedAt': i.addedAt.toUtc().toIso8601String(),
        'updatedAt': i.updatedAt.toUtc().toIso8601String(),
        'watchedAt': i.watchedAt?.toUtc().toIso8601String(),
        if (i.nextAirDate != null)
          'nextAirDate': i.nextAirDate!.toUtc().toIso8601String(),
        if (i.seriesStatus != null && i.seriesStatus!.isNotEmpty)
          'seriesStatus': i.seriesStatus,
        'genres': [
          for (final g in i.genres) {'id': g.id, 'name': g.name},
        ],
        'seasons': [
          for (final s in i.seasons)
            {
              'number': s.number,
              'episodeCount': s.episodeCount,
              'name': s.name,
              if (s.airDate != null) 'airDate': s.airDate,
            },
        ],
        'watchedEpisodes': [
          for (final e in i.episodes)
            {
              'season': e.season,
              'episode': e.episode,
              'watchedAt': e.watchedAt.toUtc().toIso8601String(),
            },
        ],
        if (i.tags.isNotEmpty) 'tags': i.tags,
        if (i.watchLogs.isNotEmpty)
          'watchLogs': [
            for (final l in i.watchLogs)
              {
                'watchedAt': l.watchedAt.toUtc().toIso8601String(),
                'userRating': l.userRating,
                'note': l.note,
                if (l.isRewatch) 'isRewatch': true,
              },
          ],
        if (i.people.isNotEmpty)
          'people': [
            for (final p in i.people)
              {
                'personId': p.personId,
                'name': p.name,
                'role': p.role,
                if (p.profilePath != null) 'profilePath': p.profilePath,
              },
          ],
      };

  /// Throws [BackupFormatException] if the file itself is unusable.
  /// Invalid individual items/lists are skipped and reported in `errors`.
  static BackupDecodeResult decode(String source) {
    final Object? root;
    try {
      root = jsonDecode(source);
    } on FormatException {
      throw const BackupFormatException(
        'Dosya geçerli bir JSON değil.',
        'File is not valid JSON.',
      );
    }
    if (root is! Map<String, dynamic> ||
        (root['app'] != kBackupAppId && root['app'] != _kAltBackupAppId)) {
      throw const BackupFormatException(
        'Bu dosya bir CineLog JSON yedeği değil.',
        'This file is not a CineLog JSON backup.',
      );
    }
    final version = root['schemaVersion'];
    if (version is! int || version < 1) {
      throw const BackupFormatException(
        'Yedek sürümü okunamadı.',
        'Backup schema version could not be read.',
      );
    }
    if (version > kBackupSchemaVersion) {
      throw const BackupFormatException(
        'Yedek, uygulamanın daha yeni bir sürümüyle oluşturulmuş.',
        'Backup was created by a newer version of the app.',
      );
    }
    final rawItems = root['items'];
    if (rawItems is! List) {
      throw const BackupFormatException(
        'Yedekte "items" listesi yok.',
        'Backup is missing the "items" list.',
      );
    }
    if (rawItems.length > _maxItems) {
      throw const BackupFormatException(
        'Yedekte çok fazla kayıt var.',
        'Backup contains too many entries.',
      );
    }

    final items = <BackupItem>[];
    final errors = <String>[];
    final seen = <TitleKey>{};
    for (var i = 0; i < rawItems.length; i++) {
      try {
        final item = _decodeItem(rawItems[i]);
        if (!seen.add((tmdbId: item.tmdbId, mediaType: item.mediaType))) {
          throw const FormatException('aynı başlık birden fazla kez var');
        }
        items.add(item);
      } on FormatException catch (e) {
        errors.add('Kayıt #${i + 1}: ${e.message}');
      }
    }

    final customLists = <BackupCustomList>[];
    final rawLists = root['customLists'];
    if (rawLists != null) {
      if (rawLists is! List) {
        errors.add('customLists liste değil');
      } else if (rawLists.length > _maxCustomLists) {
        errors.add('customLists çok uzun');
      } else {
        for (var i = 0; i < rawLists.length; i++) {
          try {
            customLists.add(_decodeCustomList(rawLists[i]));
          } on FormatException catch (e) {
            errors.add('Liste #${i + 1}: ${e.message}');
          }
        }
      }
    }

    return BackupDecodeResult(
      items,
      errors,
      customLists: customLists,
      schemaVersion: version,
    );
  }

  static BackupCustomList _decodeCustomList(Object? raw) {
    final map = _asMap(raw);
    final name = _requireString(map, 'name', max: kCustomListNameMaxLength).trim();
    if (name.isEmpty) throw const FormatException('liste adı boş');
    final iconName =
        _optionalString(map, 'iconName', max: 40)?.trim().isNotEmpty == true
            ? (_optionalString(map, 'iconName', max: 40)!.trim())
            : 'list';
    final sortOrder = _optionalInt(map, 'sortOrder') ?? 0;
    final now = DateTime.now();
    final items = _list(map, 'items', _maxItemsPerList, (entry) {
      final entryMap = _asMap(entry);
      final tmdbId = _requireInt(entryMap, 'tmdbId', min: 1);
      final mediaType = MediaType.tryParse(entryMap['mediaType']) ??
          (throw const FormatException('geçersiz mediaType'));
      return BackupCustomListItem(
        tmdbId: tmdbId,
        mediaType: mediaType,
        addedAt: _optionalDate(entryMap, 'addedAt') ?? now,
      );
    });
    return BackupCustomList(
      name: name,
      iconName: iconName,
      sortOrder: sortOrder,
      createdAt: _optionalDate(map, 'createdAt') ?? now,
      items: items,
    );
  }

  static BackupItem _decodeItem(Object? raw) {
    if (raw is! Map<String, dynamic>) throw const FormatException('nesne değil');

    final tmdbId = _requireInt(raw, 'tmdbId', min: 1);
    final mediaType = MediaType.tryParse(raw['mediaType']) ??
        (throw const FormatException('geçersiz mediaType'));
    final status = WatchStatus.tryParse(raw['status']) ??
        (throw const FormatException('geçersiz status'));
    final title = _requireString(raw, 'title', max: 500);
    if (title.trim().isEmpty) throw const FormatException('başlık boş');

    final rawPoster = raw['posterPath'];
    final posterPath = sanitizePosterPath(rawPoster);
    if (rawPoster != null && posterPath == null) {
      throw const FormatException('geçersiz posterPath');
    }
    final rawBackdrop = raw['backdropPath'];
    final backdropPath = sanitizePosterPath(rawBackdrop);
    if (rawBackdrop != null && backdropPath == null) {
      throw const FormatException('geçersiz backdropPath');
    }

    final releaseYear = _optionalInt(raw, 'releaseYear');
    if (releaseYear != null && !isValidYear(releaseYear)) {
      throw const FormatException('geçersiz releaseYear');
    }
    final rawRuntime = _optionalInt(raw, 'runtimeMinutes');
    final runtimeMinutes =
        (rawRuntime != null && rawRuntime > 0 && rawRuntime <= 1500)
            ? rawRuntime
            : null;
    final rating = _optionalInt(raw, 'userRating');
    if (rating != null && (rating < 1 || rating > 10)) {
      throw const FormatException('userRating 1-10 arasında olmalı');
    }
    final rawRewatch = _optionalInt(raw, 'rewatchCount') ?? 0;
    if (rawRewatch < 0 || rawRewatch > 10000) {
      throw const FormatException('geçersiz rewatchCount');
    }
    final note = _optionalString(raw, 'note', max: kNoteMaxLength);
    final rawFav = raw['isFavorite'];
    final isFavorite = rawFav is bool && rawFav;
    final rawSeriesStatus = _optionalString(raw, 'seriesStatus', max: 60);
    final now = DateTime.now();

    final seenTags = <String>{};
    final tags = <String>[];
    for (final rawTag in _list(raw, 'tags', _maxTagsPerItem, (t) {
      if (t is! String || t.length > kTagMaxLength) {
        throw const FormatException('geçersiz tag');
      }
      return t.trim();
    })) {
      if (rawTag.isNotEmpty && seenTags.add(rawTag)) {
        tags.add(rawTag);
      }
    }

    return BackupItem(
      tmdbId: tmdbId,
      mediaType: mediaType,
      title: title.trim(),
      originalTitle: _optionalString(raw, 'originalTitle', max: 500) ?? '',
      posterPath: posterPath,
      backdropPath: backdropPath,
      overview: _optionalString(raw, 'overview', max: 10000) ?? '',
      releaseYear: releaseYear,
      runtimeMinutes: runtimeMinutes,
      status: status,
      userRating: rating,
      note: (note == null || note.trim().isEmpty) ? null : note.trim(),
      isFavorite: isFavorite,
      rewatchCount: rawRewatch,
      addedAt: _optionalDate(raw, 'addedAt') ?? now,
      updatedAt: _optionalDate(raw, 'updatedAt') ?? now,
      watchedAt: _optionalDate(raw, 'watchedAt'),
      nextAirDate: _optionalDate(raw, 'nextAirDate'),
      seriesStatus:
          (rawSeriesStatus == null || rawSeriesStatus.trim().isEmpty)
              ? null
              : rawSeriesStatus.trim(),
      genres: _list(raw, 'genres', 200, (g) {
        final map = _asMap(g);
        return Genre(
          _requireInt(map, 'id', min: 1),
          _requireString(map, 'name', max: 100),
        );
      }),
      seasons: _list(raw, 'seasons', SeasonInfo.maxSeasonNumber, (s) {
        final map = _asMap(s);
        final airDate = _optionalString(map, 'airDate', max: 32);
        return SeasonInfo(
          number: _requireInt(map, 'number',
              min: 1, max: SeasonInfo.maxSeasonNumber),
          episodeCount: _requireInt(map, 'episodeCount',
              min: 0, max: SeasonInfo.maxEpisodeCount),
          name: _optionalString(map, 'name', max: 200) ?? '',
          airDate: (airDate == null || airDate.trim().isEmpty)
              ? null
              : airDate.trim(),
        );
      }),
      episodes: _list(raw, 'watchedEpisodes', _maxEpisodesPerItem, (e) {
        final map = _asMap(e);
        return BackupEpisode(
          _requireInt(map, 'season', min: 1, max: SeasonInfo.maxSeasonNumber),
          _requireInt(map, 'episode', min: 1, max: SeasonInfo.maxEpisodeCount),
          _optionalDate(map, 'watchedAt') ?? now,
        );
      }),
      tags: tags,
      watchLogs: _list(raw, 'watchLogs', _maxWatchLogsPerItem, (l) {
        final map = _asMap(l);
        final logRating = _optionalInt(map, 'userRating');
        if (logRating != null && (logRating < 1 || logRating > 10)) {
          throw const FormatException('watchLog userRating 1-10 arasında olmalı');
        }
        final logNote = _optionalString(map, 'note', max: kNoteMaxLength);
        final rawRewatchFlag = map['isRewatch'];
        return BackupWatchLog(
          watchedAt: _optionalDate(map, 'watchedAt') ?? now,
          userRating: logRating,
          note: (logNote == null || logNote.trim().isEmpty)
              ? null
              : logNote.trim(),
          isRewatch: rawRewatchFlag is bool && rawRewatchFlag,
        );
      }),
      people: _list(raw, 'people', _maxPeoplePerItem, (p) {
        final map = _asMap(p);
        final name = _requireString(map, 'name', max: 160).trim();
        final role = _requireString(map, 'role', max: 80).trim();
        if (name.isEmpty || role.isEmpty) {
          throw const FormatException('geçersiz kişi bilgisi');
        }
        final rawProfile = map['profilePath'];
        final profilePath = sanitizePosterPath(rawProfile);
        if (rawProfile != null && profilePath == null) {
          throw const FormatException('geçersiz profilePath');
        }
        return BackupPerson(
          personId: _requireInt(map, 'personId', min: 1),
          name: name,
          role: role,
          profilePath: profilePath,
        );
      }),
    );
  }

  static Map<String, dynamic> _asMap(Object? v) => v is Map<String, dynamic>
      ? v
      : throw const FormatException('liste elemanı nesne değil');

  static List<T> _list<T>(
    Map<String, dynamic> m,
    String key,
    int maxLength,
    T Function(Object?) parse,
  ) {
    final v = m[key];
    if (v == null) return const [];
    if (v is! List) throw FormatException('$key liste değil');
    if (v.length > maxLength) throw FormatException('$key çok uzun');
    return v.map(parse).toList();
  }

  static int _requireInt(Map<String, dynamic> m, String key,
      {int? min, int? max}) {
    final v = m[key];
    if (v is! int || (min != null && v < min) || (max != null && v > max)) {
      throw FormatException('geçersiz $key');
    }
    return v;
  }

  static int? _optionalInt(Map<String, dynamic> m, String key) {
    final v = m[key];
    if (v == null) return null;
    if (v is! int) throw FormatException('geçersiz $key');
    return v;
  }

  static String _requireString(Map<String, dynamic> m, String key,
      {required int max}) {
    final v = m[key];
    if (v is! String || v.length > max) throw FormatException('geçersiz $key');
    return v;
  }

  static String? _optionalString(Map<String, dynamic> m, String key,
      {required int max}) {
    final v = m[key];
    if (v == null) return null;
    if (v is! String || v.length > max) throw FormatException('geçersiz $key');
    return v;
  }

  static DateTime? _optionalDate(Map<String, dynamic> m, String key) {
    final v = m[key];
    if (v == null) return null;
    final parsed = v is String ? DateTime.tryParse(v) : null;
    if (parsed == null) throw FormatException('geçersiz $key');
    return parsed.toLocal();
  }
}

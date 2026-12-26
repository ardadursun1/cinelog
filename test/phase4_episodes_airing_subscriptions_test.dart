import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_tracker/core/database/app_database.dart';
import 'package:movie_tracker/core/l10n/app_language.dart';
import 'package:movie_tracker/core/models/media_type.dart';
import 'package:movie_tracker/core/models/title_summary.dart';
import 'package:movie_tracker/core/network/tmdb_client.dart';
import 'package:movie_tracker/core/network/tmdb_models.dart';
import 'package:movie_tracker/core/settings/app_settings_providers.dart';
import 'package:movie_tracker/features/episodes/data/airing_tracker_service.dart';
import 'package:movie_tracker/features/episodes/data/episode_dao.dart';
import 'package:movie_tracker/features/library/data/library_dao.dart';
import 'package:movie_tracker/features/library/domain/library_entry.dart';
import 'package:movie_tracker/features/library/domain/watch_status.dart';

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this._handler);

  final ResponseBody Function(RequestOptions options) _handler;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      _handler(options);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Phase 4 — Episode details, Airing Tracker & Subscriptions', () {
    test('SeasonDetails.fromJson parses metadata and EpisodeDetail.isAired', () {
      final parsed = SeasonDetails.fromJson(
        {
          'season_number': 2,
          'name': 'Season 2',
          'air_date': '2025-01-17',
          'episodes': [
            {
              'season_number': 2,
              'episode_number': 2,
              'name': 'Future Episode',
              'overview': 'Coming soon.',
              'air_date': '2099-05-01',
              'runtime': 50,
              'still_path': '/abc123.jpg',
            },
            {
              'season_number': 2,
              'episode_number': 1,
              'name': 'Hello, Ms. Cobel',
              'overview': 'They return.',
              'air_date': '2025-01-17',
              'runtime': 48,
              'still_path': 'https://evil.example/x.jpg',
            },
          ],
        },
        fallbackSeason: 2,
      );

      expect(parsed.episodes, hasLength(2));
      expect(parsed.episodes.first.episodeNumber, 1);
      expect(parsed.episodes.first.name, 'Hello, Ms. Cobel');
      expect(parsed.episodes.first.runtimeMinutes, 48);
      expect(parsed.episodes.first.stillPath, isNull); // sanitized
      expect(parsed.episodes.first.isAired(DateTime(2025, 2, 1)), isTrue);

      expect(parsed.episodes.last.episodeNumber, 2);
      expect(parsed.episodes.last.stillPath, '/abc123.jpg');
      expect(parsed.episodes.last.isAired(DateTime(2025, 2, 1)), isFalse);
    });

    test('AiringTrackerService updates seriesStatus, nextAirDate, and seasons '
        'while skipping future seasons in nextEpisode', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final libraryDao = LibraryDao(db);
      final episodeDao = EpisodeDao(db, libraryDao);

      final tvId = await libraryDao.add(
        const TitleSummary(
          tmdbId: 95396,
          mediaType: MediaType.tv,
          title: 'Severance',
          originalTitle: 'Severance',
          overview: '',
        ),
        WatchStatus.watching,
      );
      await episodeDao.replaceSeasons(tvId, const [
        SeasonInfo(number: 1, episodeCount: 2, name: 'Season 1', airDate: '2022-02-18'),
      ]);
      await episodeDao.setEpisode(tvId, (1, 1), watched: true);
      await episodeDao.setEpisode(tvId, (1, 2), watched: true);

      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) {
          return ResponseBody.fromString(
            jsonEncode({
              'status': 'Returning Series',
              'next_episode_to_air': {'air_date': '2099-03-15'},
              'last_episode_to_air': {'season_number': 1, 'episode_number': 2},
              'seasons': [
                {
                  'season_number': 1,
                  'episode_count': 2,
                  'name': 'Season 1',
                  'air_date': '2022-02-18',
                },
                {
                  'season_number': 2,
                  'episode_count': 4,
                  'name': 'Season 2',
                  'air_date': '2099-03-15',
                },
              ],
            }),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        });
      final client = TmdbClient('dummy-key', dio: dio);
      addTearDown(client.close);

      final tracker = AiringTrackerService(db, () => client);
      final res = await tracker.checkLibraryShows();
      expect(res.checked, 1);
      expect(res.updated, 1);
      expect(res.newEpisodesFound, 0);

      final entries = await libraryDao.watchEntries().first;
      final entry = entries.single;
      expect(entry.item.seriesStatus, 'Returning Series');
      expect(entry.item.nextAirDate, DateTime(2099, 3, 15));
      expect(entry.airingBadgeFor(AppLanguage.tr, now: DateTime(2025, 1, 1)),
          'Yeni Bölüm: 15.03');
      expect(entry.airingBadgeFor(AppLanguage.en, now: DateTime(2025, 1, 1)),
          'Next Ep: 15.03');
      // Season 2 is in the future, so it must NOT be queued as next unwatched ep.
      expect(entry.nextEpisode, isNull);

      // Verify past nextAirDate with unwatched episode shows 'Yeni Bölüm'.
      final fakeNow = DateTime(2099, 4, 1);
      final entryWithPastSeason = LibraryEntry(
        item: entry.item.copyWith(status: WatchStatus.watching),
        genres: entry.genres,
        watchedEpisodeCount: 2,
        totalEpisodeCount: 6,
        seasonCounts: const [(1, 2), (2, 4)],
        seasonAirDates: {1: DateTime(2022, 2, 18), 2: DateTime(2025, 1, 1)},
        watchedEpisodes: const {(1, 1), (1, 2)},
      );
      expect(entryWithPastSeason.nextEpisode, (2, 1));
      expect(
        entryWithPastSeason.airingBadgeFor(AppLanguage.tr, now: fakeNow),
        'Yeni Bölüm',
      );
    });

    test('TmdbClient.discover sends watch provider filters and region', () async {
      RequestOptions? captured;
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) {
          captured = options;
          return ResponseBody.fromString(
            jsonEncode({'page': 1, 'total_pages': 1, 'results': <Object>[]}),
            200,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        });
      final client = TmdbClient('dummy-key', dio: dio);
      addTearDown(client.close);

      await client.discover(
        MediaType.movie,
        sortByRating: true,
        watchProviderIds: const {119, 8},
        watchRegion: 'tr',
      );

      expect(captured, isNotNull);
      expect(captured!.queryParameters['with_watch_providers'], '8|119');
      expect(captured!.queryParameters['watch_region'], 'TR');
      expect(
        captured!.queryParameters['with_watch_monetization_types'],
        'flatrate|free|ads',
      );
      expect(captured!.queryParameters['vote_count.gte'], 300);
    });

    test('subscribed provider IDs serialize and parse round-trip', () {
      expect(parseSubscribedProviderIds(null), isEmpty);
      expect(parseSubscribedProviderIds(''), isEmpty);
      expect(parseSubscribedProviderIds('119, 8, bad, -5, 337'), {8, 119, 337});
      expect(serializeSubscribedProviderIds({337, 8, 119}), '8,119,337');
      expect(serializeSubscribedProviderIds({}), isNull);
    });
  });
}

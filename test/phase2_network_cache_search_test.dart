import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_tracker/core/database/app_database.dart';
import 'package:movie_tracker/core/models/media_type.dart';
import 'package:movie_tracker/core/models/title_summary.dart';
import 'package:movie_tracker/core/network/tmdb_client.dart';
import 'package:movie_tracker/core/network/tmdb_models.dart';
import 'package:movie_tracker/core/utils/tr_normalize.dart';
import 'package:movie_tracker/core/widgets/cached_tmdb_image.dart';
import 'package:movie_tracker/features/library/data/library_dao.dart';
import 'package:movie_tracker/features/library/data/metadata_refresh_service.dart';
import 'package:movie_tracker/features/library/domain/library_filter.dart';
import 'package:movie_tracker/features/library/domain/watch_status.dart';
import 'package:path/path.dart' as p;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Phase 2 — Retry/Backoff, LRU Cache, TR Search & Metadata Refresh', () {
    test('TmdbClient retries 429 with Retry-After and clamps excessive header',
        () async {
      final recordedDelays = <Duration>[];
      var calls = 0;

      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls++;
            if (calls == 1) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response<Object?>(
                    requestOptions: options,
                    statusCode: 429,
                    headers: Headers.fromMap({
                      'retry-after': ['1'],
                    }),
                  ),
                ),
              );
              return;
            }
            if (calls == 2) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response<Object?>(
                    requestOptions: options,
                    statusCode: 429,
                    headers: Headers.fromMap({
                      'retry-after': ['999'],
                    }),
                  ),
                ),
              );
              return;
            }
            handler.resolve(
              Response<Object?>(
                requestOptions: options,
                statusCode: 200,
                data: {'ok': true},
              ),
            );
          },
        ),
      );

      final client = TmdbClient(
        'FAKE_KEY',
        dio: dio,
        maxRetries: 2,
        delay: (d) async => recordedDelays.add(d),
        random: math.Random(0),
      );
      addTearDown(client.close);

      await client.validateKey();
      expect(calls, 3);
      expect(recordedDelays, [
        const Duration(seconds: 1),
        const Duration(seconds: 10),
      ]);
    });

    test('TmdbClient retries 503 with jitter backoff and never retries 401',
        () async {
      final recordedDelays = <Duration>[];
      var calls = 0;

      final dio503 = Dio();
      dio503.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls++;
            if (calls == 1) {
              handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response<Object?>(
                    requestOptions: options,
                    statusCode: 503,
                  ),
                ),
              );
              return;
            }
            handler.resolve(
              Response<Object?>(
                requestOptions: options,
                statusCode: 200,
                data: {'ok': true},
              ),
            );
          },
        ),
      );

      final client503 = TmdbClient(
        'FAKE_KEY',
        dio: dio503,
        maxRetries: 2,
        delay: (d) async => recordedDelays.add(d),
        random: math.Random(42),
      );
      addTearDown(client503.close);

      await client503.validateKey();
      expect(calls, 2);
      expect(recordedDelays.single.inMilliseconds, inInclusiveRange(500, 750));

      var calls401 = 0;
      final dio401 = Dio();
      dio401.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls401++;
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.badResponse,
                response: Response<Object?>(
                  requestOptions: options,
                  statusCode: 401,
                ),
              ),
            );
          },
        ),
      );
      final client401 = TmdbClient(
        'BAD_KEY',
        dio: dio401,
        maxRetries: 2,
        delay: (_) async {},
      );
      addTearDown(client401.close);

      await expectLater(
        client401.validateKey(),
        throwsA(
          isA<TmdbException>().having(
            (e) => e.kind,
            'kind',
            TmdbErrorKind.unauthorized,
          ),
        ),
      );
      expect(calls401, 1);
    });

    test('Turkish & accent folding normalizes queries and LibraryFilter matches',
        () async {
      expect(normalizeSearchText('İSTANBUL'), 'istanbul');
      expect(normalizeSearchText('Işıklar Şehrinde'), 'isiklar sehrinde');
      expect(normalizeSearchText('Dövüş Kulübü'), 'dovus kulubu');
      expect(normalizeSearchText('Amélie'), 'amelie');
      expect(normalizeTitleKey('Se7en & Friends!'), 'se7en and friends');

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = LibraryDao(db);

      await dao.add(
        const TitleSummary(
          tmdbId: 550,
          mediaType: MediaType.movie,
          title: 'Dövüş Kulübü',
          originalTitle: 'Fight Club',
          genres: [Genre(18, 'Dram')],
        ),
        WatchStatus.watched,
      );
      await dao.add(
        const TitleSummary(
          tmdbId: 194,
          mediaType: MediaType.movie,
          title: 'Amélie',
          originalTitle: "Le Fabuleux Destin d'Amélie Poulain",
          genres: [Genre(35, 'Komedi')],
        ),
        WatchStatus.planned,
      );

      final entries = await dao.watchEntries().first;
      expect(
        const LibraryFilter(searchQuery: 'dovus kulubu').apply(entries),
        hasLength(1),
      );
      expect(
        const LibraryFilter(searchQuery: 'AMELİE').apply(entries),
        hasLength(1),
      );
      expect(
        const LibraryFilter(searchQuery: 'amelie').apply(entries),
        hasLength(1),
      );
      expect(
        const LibraryFilter(searchQuery: 'comedy').apply(entries),
        hasLength(1),
      );
    });

    test('TmdbImageCache allows backdrop sizes, reports stats, and clears',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('cinelog_cache_');
      addTearDown(() async {
        TmdbImageCache.cacheDirResolverOverride = null;
        TmdbImageCache.resetForTesting();
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });

      TmdbImageCache.resetForTesting();
      TmdbImageCache.cacheDirResolverOverride = () async => tempDir;

      expect(TmdbImageCache.isAllowedSize('w780'), isTrue);
      expect(TmdbImageCache.isAllowedSize('w1280'), isTrue);
      expect(TmdbImageCache.isAllowedSize('original'), isFalse);
      expect(await TmdbImageCache.resolve('/../evil.jpg'), isNull);

      final f1 = File(p.join(tempDir.path, 'w342_abc.jpg'));
      final f2 = File(p.join(tempDir.path, 'w780_def.jpg'));
      await f1.writeAsBytes([1, 2, 3, 4]);
      await f2.writeAsBytes([5, 6, 7, 8, 9, 10]);

      final stats = await TmdbImageCache.getCacheStats();
      expect(stats.fileCount, 2);
      expect(stats.totalBytes, 10);

      final deleted = await TmdbImageCache.clearCache();
      expect(deleted, 2);
      final after = await TmdbImageCache.getCacheStats();
      expect(after.fileCount, 0);
      expect(after.totalBytes, 0);
    });

    test('WatchProvidersInfo honors custom preferred watch region', () {
      final info = WatchProvidersInfo.fromJson(
        {
          'results': {
            'TR': {
              'flatrate': [
                {'provider_id': 8, 'provider_name': 'Netflix TR'},
              ],
            },
            'DE': {
              'flatrate': [
                {'provider_id': 9, 'provider_name': 'Prime Video DE'},
              ],
            },
          },
        },
        preferredRegions: const ['DE', 'TR', 'US'],
      );
      expect(info.region, 'DE');
      expect(info.flatrate.single.name, 'Prime Video DE');
    });

    test(
        'MetadataRefreshService updates metadata/people/seasons while '
        'preserving user status, rating, note, and favorite', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = LibraryDao(db);

      final id = await dao.add(
        const TitleSummary(
          tmdbId: 1396,
          mediaType: MediaType.tv,
          title: 'Old Title',
          genres: [Genre(18, 'Drama')],
        ),
        WatchStatus.watching,
        isFavorite: true,
      );
      await dao.setRating(id, 10);
      await dao.setNote(id, 'Kişisel notum');

      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.resolve(
              Response<Object?>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'id': 1396,
                  'name': 'Breaking Bad',
                  'original_name': 'Breaking Bad',
                  'poster_path': '/bb.jpg',
                  'backdrop_path': '/bb_bg.jpg',
                  'overview': 'Kimya öğretmeni',
                  'first_air_date': '2008-01-20',
                  'episode_run_time': [47],
                  'status': 'Ended',
                  'genres': [
                    {'id': 18, 'name': 'Dram'},
                    {'id': 80, 'name': 'Suç'},
                  ],
                  'seasons': [
                    {
                      'season_number': 1,
                      'episode_count': 7,
                      'name': 'Sezon 1',
                      'air_date': '2008-01-20',
                    },
                  ],
                  'created_by': [
                    {
                      'id': 66633,
                      'name': 'Vince Gilligan',
                      'profile_path': '/vg.jpg',
                    },
                  ],
                  'credits': {
                    'cast': [
                      {
                        'id': 17419,
                        'name': 'Bryan Cranston',
                        'profile_path': '/bc.jpg',
                      },
                    ],
                  },
                },
              ),
            );
          },
        ),
      );
      final client = TmdbClient('FAKE_KEY', dio: dio);
      addTearDown(client.close);

      final service = MetadataRefreshService(db, () => client);
      final res = await service.refreshAll();
      expect(res.total, 1);
      expect(res.updated, 1);
      expect(res.failed, 0);

      final updated = (await dao.findById(id))!;
      expect(updated.title, 'Breaking Bad');
      expect(updated.backdropPath, '/bb_bg.jpg');
      expect(updated.runtimeMinutes, 47);
      expect(updated.seriesStatus, 'Ended');
      // User-owned fields must remain untouched.
      expect(updated.status, WatchStatus.watching);
      expect(updated.userRating, 10);
      expect(updated.note, 'Kişisel notum');
      expect(updated.isFavorite, isTrue);

      final seasons = await db.select(db.tvSeasons).get();
      expect(seasons.single.airDate, '2008-01-20');
      final people = await db.select(db.itemPeople).get();
      expect(people.map((p) => p.name), containsAll(['Vince Gilligan', 'Bryan Cranston']));
    });
  });
}

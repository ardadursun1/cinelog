import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:movie_tracker/core/database/app_database.dart';
import 'package:movie_tracker/core/models/media_type.dart';
import 'package:movie_tracker/core/network/tmdb_client.dart';
import 'package:movie_tracker/core/network/tmdb_models.dart';
import 'package:movie_tracker/features/backup/data/imdb_codec.dart';
import 'package:movie_tracker/features/backup/data/imdb_import_service.dart';
import 'package:movie_tracker/features/backup/domain/unmatched_import_entry.dart';
import 'package:movie_tracker/features/library/data/library_dao.dart';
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

ResponseBody _jsonResponse(Object payload, [int statusCode = 200]) =>
    ResponseBody.fromString(
      jsonEncode(payload),
      statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('Phase 5 — IMDb CSV import & Manual Match', () {
    test('ImdbCodec merges watchlist, list, and ratings CSVs accurately', () {
      const watchlistCsv = '''
Const,Created,Modified,Description,Title,Title Type,Year
tt0137523,2024-01-01,2024-01-01,,Fight Club,movie,1999
tt0903747,2024-01-02,2024-01-02,Must watch soon,Breaking Bad,tvSeries,2008
''';
      const ratingsCsv = '''
Const,Your Rating,Date Rated,Title,Title Type,Year
tt0137523,9,2024-05-10,Fight Club,movie,1999
tt9999999,8,2024-06-15,Obscure Short,short,2021
''';

      final parsed = ImdbCodec.decodeCsvFiles([
        (fileName: 'watchlist.csv', content: watchlistCsv),
        (fileName: 'ratings.csv', content: ratingsCsv),
      ]);

      expect(parsed.entries, hasLength(3));
      final fc = parsed.entries.firstWhere((e) => e.imdbId == 'tt0137523');
      expect(fc.status, WatchStatus.watched);
      expect(fc.userRating, 9);
      expect(fc.preferredMediaType, MediaType.movie);
      expect(fc.watchedAt, DateTime(2024, 5, 10));

      final bb = parsed.entries.firstWhere((e) => e.imdbId == 'tt0903747');
      expect(bb.status, WatchStatus.planned);
      expect(bb.preferredMediaType, MediaType.tv);
      expect(bb.note, 'Must watch soon');
    });

    test('TmdbClient.findByImdbId validates ID and parses movie/tv results',
        () async {
      final calls = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) {
          calls.add(options.path);
          if (options.path == 'find/tt0137523') {
            return _jsonResponse({
              'movie_results': [
                {'id': 550, 'title': 'Fight Club', 'release_date': '1999-10-15'},
              ],
              'tv_results': <Object>[],
            });
          }
          if (options.path == 'find/tt0903747') {
            return _jsonResponse({
              'movie_results': <Object>[],
              'tv_results': [
                {'id': 1396, 'name': 'Breaking Bad', 'first_air_date': '2008-01-20'},
              ],
            });
          }
          return _jsonResponse({'movie_results': <Object>[], 'tv_results': <Object>[]});
        });
      final client = TmdbClient('dummy-key', dio: dio);
      addTearDown(client.close);

      // Invalid/malicious IDs never hit the network.
      expect(await client.findByImdbId('../etc/passwd'), isNull);
      expect(await client.findByImdbId('12345'), isNull);
      expect(calls, isEmpty);

      final movie = await client.findByImdbId('tt0137523');
      expect(movie?.id, 550);
      expect(movie?.mediaType, MediaType.movie);

      final tv = await client.findByImdbId('tt0903747');
      expect(tv?.id, 1396);
      expect(tv?.mediaType, MediaType.tv);
    });

    test('ImdbImportService resolves via /find, collects unmatched, skips '
        'duplicates, and saves manual match', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final libraryDao = LibraryDao(db);

      final dio = Dio()
        ..httpClientAdapter = _StubAdapter((options) {
          if (options.path.startsWith('genre/')) {
            return _jsonResponse({'genres': <Object>[]});
          }
          if (options.path == 'find/tt0903747') {
            return _jsonResponse({
              'movie_results': <Object>[],
              'tv_results': [
                {'id': 1396, 'name': 'Breaking Bad', 'first_air_date': '2008-01-20'},
              ],
            });
          }
          if (options.path == 'tv/1396') {
            return _jsonResponse({
              'seasons': [
                {'season_number': 1, 'episode_count': 7, 'name': 'Season 1'},
              ],
            });
          }
          if (options.path == 'find/tt8888888') {
            return _jsonResponse({'movie_results': <Object>[], 'tv_results': <Object>[]});
          }
          return _jsonResponse({'page': 1, 'total_pages': 1, 'results': <Object>[]});
        });
      final client = TmdbClient('dummy-key', dio: dio);
      addTearDown(client.close);

      final service = ImdbImportService(db, () => client);
      const csv = '''
Const,Your Rating,Date Rated,Title,Title Type,Year,Description
tt0903747,10,2024-03-01,Breaking Bad,tvSeries,2008,Masterpiece
tt8888888,7,2024-04-02,Missing Indie Film,movie,2022,Hidden gem
''';

      final first = await service.importCsvFiles([
        (fileName: 'ratings.csv', content: csv),
      ]);
      expect(first.inserted, 1);
      expect(first.unmatchedEntries, hasLength(1));
      expect(first.unmatchedEntries.single.title, 'Missing Indie Film');

      // Re-importing the exact same CSV leaves the existing item unchanged.
      final second = await service.importCsvFiles([
        (fileName: 'ratings.csv', content: csv),
      ]);
      expect(second.inserted, 0);
      expect(second.updated, 0);
      expect(second.unchanged, 1);

      // Manually match the missing entry and confirm rating + note persist.
      final unmatched = first.unmatchedEntries.single;
      await service.saveManualMatch(
        unmatched,
        const TmdbSearchItem(
          id: 77777,
          mediaType: MediaType.movie,
          title: 'Missing Indie Film (Official)',
          originalTitle: 'Missing Indie Film',
          posterPath: null,
          overview: 'Found manually.',
          year: 2022,
          voteAverage: 7.4,
          genreIds: [],
        ),
      );

      final saved = await libraryDao.findByKey(
        (tmdbId: 77777, mediaType: MediaType.movie),
      );
      expect(saved, isNotNull);
      expect(saved!.status, WatchStatus.watched);
      expect(saved.userRating, 7);
      expect(saved.note, 'Hidden gem');
      expect(saved.watchedAt, DateTime(2024, 4, 2));

      // Sanity check UnmatchedImportEntry displayLabel.
      const sample = UnmatchedImportEntry(
        title: 'Test',
        year: 2020,
        status: WatchStatus.planned,
      );
      expect(sample.displayLabel, 'Test (2020)');
    });
  });
}

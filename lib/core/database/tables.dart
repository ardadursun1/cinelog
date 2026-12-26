// ignore_for_file: recursive_getters

import 'package:drift/drift.dart';

import '../../features/library/domain/watch_status.dart';
import '../models/media_type.dart';

const int kNoteMaxLength = 500;
const int kCustomListNameMaxLength = 100;
const int kTagMaxLength = 60;

@DataClassName('LibraryItem')
class LibraryItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get tmdbId => integer()();
  TextColumn get mediaType => textEnum<MediaType>()();
  TextColumn get title => text()();
  TextColumn get originalTitle => text().withDefault(const Constant(''))();
  TextColumn get posterPath => text().nullable()();
  TextColumn get backdropPath => text().nullable()();
  TextColumn get overview => text().withDefault(const Constant(''))();
  IntColumn get releaseYear => integer().nullable()();
  IntColumn get runtimeMinutes => integer().nullable()();
  TextColumn get status => textEnum<WatchStatus>()();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  IntColumn get rewatchCount => integer().withDefault(const Constant(0))();
  IntColumn get userRating =>
      integer().nullable().check(userRating.isBetweenValues(1, 10))();
  TextColumn get note =>
      text().withLength(max: kNoteMaxLength).nullable()();
  DateTimeColumn get addedAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get watchedAt => dateTime().nullable()();
  DateTimeColumn get nextAirDate => dateTime().nullable()();
  TextColumn get seriesStatus => text().nullable()();

  @override
  List<Set<Column>> get uniqueKeys => [
        {tmdbId, mediaType},
      ];
}

@DataClassName('ItemGenre')
class ItemGenres extends Table {
  IntColumn get itemId =>
      integer().references(LibraryItems, #id, onDelete: KeyAction.cascade)();
  IntColumn get genreId => integer()();
  TextColumn get genreName => text()();

  @override
  Set<Column> get primaryKey => {itemId, genreId};
}

@DataClassName('TvSeason')
class TvSeasons extends Table {
  IntColumn get itemId =>
      integer().references(LibraryItems, #id, onDelete: KeyAction.cascade)();
  IntColumn get seasonNumber => integer()();
  IntColumn get episodeCount => integer()();
  TextColumn get name => text().withDefault(const Constant(''))();
  TextColumn get airDate => text().nullable()();

  @override
  Set<Column> get primaryKey => {itemId, seasonNumber};
}

@DataClassName('WatchedEpisode')
class WatchedEpisodes extends Table {
  IntColumn get itemId =>
      integer().references(LibraryItems, #id, onDelete: KeyAction.cascade)();
  IntColumn get seasonNumber => integer()();
  IntColumn get episodeNumber => integer()();
  DateTimeColumn get watchedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {itemId, seasonNumber, episodeNumber};
}

@DataClassName('ItemPerson')
class ItemPeople extends Table {
  IntColumn get itemId =>
      integer().references(LibraryItems, #id, onDelete: KeyAction.cascade)();
  IntColumn get personId => integer()();
  TextColumn get name => text()();
  TextColumn get role => text()();
  TextColumn get profilePath => text().nullable()();

  @override
  Set<Column> get primaryKey => {itemId, personId, role};
}

@DataClassName('WatchLog')
class WatchLogs extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get itemId =>
      integer().references(LibraryItems, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get watchedAt => dateTime()();
  IntColumn get userRating =>
      integer().nullable().check(userRating.isBetweenValues(1, 10))();
  TextColumn get note =>
      text().withLength(max: kNoteMaxLength).nullable()();
  BoolColumn get isRewatch => boolean().withDefault(const Constant(false))();
}

@DataClassName('CustomList')
class CustomLists extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name =>
      text().withLength(min: 1, max: kCustomListNameMaxLength)();
  TextColumn get iconName => text().withDefault(const Constant('list'))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
}

@DataClassName('CustomListItem')
class CustomListItems extends Table {
  IntColumn get listId =>
      integer().references(CustomLists, #id, onDelete: KeyAction.cascade)();
  IntColumn get itemId =>
      integer().references(LibraryItems, #id, onDelete: KeyAction.cascade)();
  DateTimeColumn get addedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {listId, itemId};
}

@DataClassName('ItemTag')
class ItemTags extends Table {
  IntColumn get itemId =>
      integer().references(LibraryItems, #id, onDelete: KeyAction.cascade)();
  TextColumn get tag => text().withLength(min: 1, max: kTagMaxLength)();

  @override
  Set<Column> get primaryKey => {itemId, tag};
}

@DataClassName('AppSetting')
class AppSettings extends Table {
  TextColumn get name => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {name};
}

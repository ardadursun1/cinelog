import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/tables.dart';

class CustomListSummary {
  const CustomListSummary({
    required this.list,
    required this.itemIds,
  });

  final CustomList list;
  final Set<int> itemIds;

  int get itemCount => itemIds.length;
}

class CustomListDao {
  CustomListDao(this._db);

  final AppDatabase _db;

  Stream<List<CustomListSummary>> watchLists() async* {
    yield await _loadLists();
    final updates = _db.tableUpdates(
      TableUpdateQuery.onAllTables([
        _db.customLists,
        _db.customListItems,
      ]),
    );
    await for (final _ in updates) {
      yield await _loadLists();
    }
  }

  Future<List<CustomListSummary>> _loadLists() async {
    final results = await Future.wait([
      (_db.select(_db.customLists)
            ..orderBy([
              (t) => OrderingTerm.asc(t.sortOrder),
              (t) => OrderingTerm.asc(t.createdAt),
            ]))
          .get(),
      _db.select(_db.customListItems).get(),
    ]);

    final lists = results[0] as List<CustomList>;
    final memberships = results[1] as List<CustomListItem>;

    final itemsByList = <int, Set<int>>{};
    for (final m in memberships) {
      (itemsByList[m.listId] ??= <int>{}).add(m.itemId);
    }

    return [
      for (final list in lists)
        CustomListSummary(
          list: list,
          itemIds: itemsByList[list.id] ?? const <int>{},
        ),
    ];
  }

  Future<int> createList(String name, {String iconName = 'list'}) async {
    final normalized = _validateName(name);
    return _db.transaction(() async {
      final existing = await (_db.select(_db.customLists)
            ..orderBy([(t) => OrderingTerm.desc(t.sortOrder)])
            ..limit(1))
          .getSingleOrNull();
      final nextOrder = existing == null ? 0 : existing.sortOrder + 1;
      return _db.into(_db.customLists).insert(
            CustomListsCompanion.insert(
              name: normalized,
              iconName: Value(iconName),
              sortOrder: Value(nextOrder),
              createdAt: DateTime.now(),
            ),
          );
    });
  }

  Future<void> renameList(
    int listId,
    String name, {
    String? iconName,
  }) {
    final normalized = _validateName(name);
    return (_db.update(_db.customLists)..where((t) => t.id.equals(listId)))
        .write(
      CustomListsCompanion(
        name: Value(normalized),
        iconName: iconName != null ? Value(iconName) : const Value.absent(),
      ),
    );
  }

  Future<void> deleteList(int listId) =>
      (_db.delete(_db.customLists)..where((t) => t.id.equals(listId))).go();

  Future<void> setMembership({
    required int listId,
    required int itemId,
    required bool member,
  }) {
    if (member) {
      return _db.into(_db.customListItems).insert(
            CustomListItemsCompanion.insert(
              listId: listId,
              itemId: itemId,
              addedAt: DateTime.now(),
            ),
            mode: InsertMode.insertOrIgnore,
          );
    }
    return (_db.delete(_db.customListItems)
          ..where(
            (t) => t.listId.equals(listId) & t.itemId.equals(itemId),
          ))
        .go();
  }

  Future<void> addItemsToListBatch(int listId, List<int> itemIds) {
    if (itemIds.isEmpty) return Future.value();
    final now = DateTime.now();
    return _db.transaction(
      () => _db.batch(
        (b) => b.insertAll(
          _db.customListItems,
          [
            for (final itemId in itemIds)
              CustomListItemsCompanion.insert(
                listId: listId,
                itemId: itemId,
                addedAt: now,
              ),
          ],
          mode: InsertMode.insertOrIgnore,
        ),
      ),
    );
  }

  Stream<Set<int>> watchListIdsForItem(int itemId) =>
      (_db.select(_db.customListItems)
            ..where((t) => t.itemId.equals(itemId)))
          .watch()
          .map((rows) => {for (final r in rows) r.listId});

  static String _validateName(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(raw, 'name', 'must not be empty');
    }
    if (trimmed.length > kCustomListNameMaxLength) {
      throw ArgumentError.value(
        raw,
        'name',
        'must be at most $kCustomListNameMaxLength characters',
      );
    }
    return trimmed;
  }
}

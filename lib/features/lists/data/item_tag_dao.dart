import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/tables.dart';

class ItemTagDao {
  ItemTagDao(this._db);

  final AppDatabase _db;

  /// Strips leading `#` characters, collapses internal whitespace, and enforces
  /// [kTagMaxLength]. Returns `null` when nothing valid remains.
  static String? sanitizeTag(String raw) {
    var cleaned = raw.trim();
    while (cleaned.startsWith('#')) {
      cleaned = cleaned.substring(1).trimLeft();
    }
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty) return null;
    if (cleaned.length > kTagMaxLength) {
      cleaned = cleaned.substring(0, kTagMaxLength).trimRight();
    }
    return cleaned.isEmpty ? null : cleaned;
  }

  Stream<List<String>> watchTagsForItem(int itemId) =>
      (_db.select(_db.itemTags)
            ..where((t) => t.itemId.equals(itemId))
            ..orderBy([(t) => OrderingTerm.asc(t.tag)]))
          .watch()
          .map((rows) => [for (final r in rows) r.tag]);

  Stream<List<String>> watchAllTags() => _db
      .select(_db.itemTags)
      .watch()
      .map((rows) {
        final unique = {for (final r in rows) r.tag}.toList()
          ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        return unique;
      });

  Future<void> addTag(int itemId, String rawTag) async {
    final tag = sanitizeTag(rawTag);
    if (tag == null) return;
    await _db.into(_db.itemTags).insert(
          ItemTagsCompanion.insert(itemId: itemId, tag: tag),
          mode: InsertMode.insertOrIgnore,
        );
  }

  Future<void> removeTag(int itemId, String tag) =>
      (_db.delete(_db.itemTags)
            ..where((t) => t.itemId.equals(itemId) & t.tag.equals(tag)))
          .go();
}

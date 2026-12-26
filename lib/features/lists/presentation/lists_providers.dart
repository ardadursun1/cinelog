import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../data/custom_list_dao.dart';
import '../data/item_tag_dao.dart';

final customListDaoProvider = Provider<CustomListDao>(
  (ref) => CustomListDao(ref.watch(appDatabaseProvider)),
);

final customListsProvider = StreamProvider<List<CustomListSummary>>(
  (ref) => ref.watch(customListDaoProvider).watchLists(),
);

final itemListIdsProvider =
    StreamProvider.autoDispose.family<Set<int>, int>(
  (ref, itemId) =>
      ref.watch(customListDaoProvider).watchListIdsForItem(itemId),
);

final itemTagDaoProvider = Provider<ItemTagDao>(
  (ref) => ItemTagDao(ref.watch(appDatabaseProvider)),
);

final itemTagsProvider =
    StreamProvider.autoDispose.family<List<String>, int>(
  (ref, itemId) => ref.watch(itemTagDaoProvider).watchTagsForItem(itemId),
);

final allLibraryTagsProvider = StreamProvider<List<String>>(
  (ref) => ref.watch(itemTagDaoProvider).watchAllTags(),
);

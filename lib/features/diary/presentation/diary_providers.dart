import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../data/watch_log_dao.dart';

final watchLogDaoProvider = Provider<WatchLogDao>(
  (ref) => WatchLogDao(ref.watch(appDatabaseProvider)),
);

final itemWatchLogsProvider =
    StreamProvider.autoDispose.family<List<WatchLog>, int>(
  (ref, itemId) => ref.watch(watchLogDaoProvider).watchLogsForItem(itemId),
);

final diaryEntriesProvider = StreamProvider<List<DiaryEntry>>(
  (ref) => ref.watch(watchLogDaoProvider).watchDiaryEntries(),
);

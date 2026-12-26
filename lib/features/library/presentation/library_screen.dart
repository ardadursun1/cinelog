import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/tables.dart';
import '../../../core/l10n/app_language.dart';
import '../../../core/models/media_type.dart';
import '../../../core/models/title_summary.dart';
import '../../../core/settings/app_settings_providers.dart';
import '../../../core/widgets/poster_card.dart';
import '../../../core/widgets/responsive_poster_grid.dart';
import '../../diary/presentation/diary_view.dart';
import '../../episodes/data/airing_tracker_service.dart';
import '../../lists/data/custom_list_dao.dart';
import '../../lists/presentation/lists_providers.dart';
import '../../title_detail/presentation/random_pick_dialog.dart';
import '../../title_detail/presentation/title_detail_dialog.dart';
import '../domain/library_entry.dart';
import '../domain/library_filter.dart';
import '../domain/watch_status.dart';
import 'library_providers.dart';

enum _LibraryViewMode { grid, diary }

class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key});

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final TextEditingController _searchController = TextEditingController();
  _LibraryViewMode _viewMode = _LibraryViewMode.grid;
  bool _checkingAiring = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(airingSessionGuardProvider.notifier).claim()) {
        _checkAiringShows(silent: true);
      }
    });
  }

  Future<void> _checkAiringShows({bool silent = false}) async {
    if (_checkingAiring) return;
    if (!silent) setState(() => _checkingAiring = true);
    try {
      final result =
          await ref.read(airingTrackerServiceProvider).checkLibraryShows();
      if (!mounted || silent) return;
      final lang = ref.read(currentLanguageProvider);
      final msg = result.checked == 0
          ? lang.pick(
              'Kontrol edilecek takip edilen dizi bulunamadı.',
              'No tracked TV shows found to check.',
            )
          : result.newEpisodesFound > 0
              ? lang.pick(
                  '${result.checked} dizi kontrol edildi · ${result.newEpisodesFound} dizide yeni bölüm var!',
                  'Checked ${result.checked} shows · ${result.newEpisodesFound} have new episodes!',
                )
              : lang.pick(
                  '${result.checked} dizi kontrol edildi · Tüm bölümler güncel.',
                  'Checked ${result.checked} shows · All episodes are up to date.',
                );
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(msg)));
    } finally {
      if (mounted && !silent) setState(() => _checkingAiring = false);
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _showCreateListDialog(AppLanguage lang) async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(lang.pick('Yeni Liste Oluştur', 'Create New List')),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: kCustomListNameMaxLength,
          decoration: InputDecoration(
            hintText: lang.pick('Örn. Hafta Sonu İzlenecekler', 'e.g. Weekend Watchlist'),
          ),
          onSubmitted: (value) => Navigator.of(ctx).pop(value.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(lang.pick('Vazgeç', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: Text(lang.pick('Oluştur', 'Create')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    final id = await ref.read(customListDaoProvider).createList(name);
    ref.read(libraryFilterProvider.notifier).setCustomListId(id);
  }

  Future<void> _showManageListDialog(
    CustomList list,
    AppLanguage lang,
  ) async {
    final controller = TextEditingController(text: list.name);
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(lang.pick('Listeyi Yönet', 'Manage List')),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: kCustomListNameMaxLength,
          decoration: InputDecoration(
            labelText: lang.pick('Liste adı', 'List name'),
          ),
          onSubmitted: (_) => Navigator.of(ctx).pop('rename'),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => Navigator.of(ctx).pop('delete'),
            icon: Icon(
              Icons.delete_outline,
              color: Theme.of(ctx).colorScheme.error,
              size: 18,
            ),
            label: Text(
              lang.pick('Sil', 'Delete'),
              style: TextStyle(color: Theme.of(ctx).colorScheme.error),
            ),
          ),
          const Spacer(),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(lang.pick('Vazgeç', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop('rename'),
            child: Text(lang.pick('Kaydet', 'Save')),
          ),
        ],
      ),
    );
    final updatedName = controller.text.trim();
    controller.dispose();
    if (!mounted || action == null) return;
    final dao = ref.read(customListDaoProvider);
    if (action == 'rename' && updatedName.isNotEmpty) {
      await dao.renameList(list.id, updatedName);
    } else if (action == 'delete') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(lang.pick('Listeyi Sil', 'Delete List')),
          content: Text(
            lang.pick(
              '"${list.name}" listesi silinsin mi? (Filmler kütüphaneden silinmez.)',
              'Delete "${list.name}"? (Titles will remain in your library.)',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(lang.pick('Vazgeç', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(lang.pick('Sil', 'Delete')),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await dao.deleteList(list.id);
        if (ref.read(libraryFilterProvider).customListId == list.id) {
          ref.read(libraryFilterProvider.notifier).setCustomListId(null);
        }
      }
    }
  }

  Future<void> _markNextEpisode(
    LibraryEntry entry,
    (int season, int episode) nextEp,
  ) async {
    final lang = ref.read(currentLanguageProvider);
    final episodeDao = ref.read(episodeDaoProvider);
    if (entry.totalEpisodeCount == 0) {
      await ref
          .read(libraryServiceProvider)
          .refreshSeasons(entry.item.id, entry.item.tmdbId);
    }
    await episodeDao.setEpisode(entry.item.id, nextEp, watched: true);
    if (!mounted) return;
    final code = formatEpisodeCode(nextEp.$1, nextEp.$2);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 3),
          content: Text(
            lang.pick(
              '"${entry.item.title}" · $code izlendi olarak işaretlendi.',
              '"${entry.item.title}" · $code marked as watched.',
            ),
          ),
          action: SnackBarAction(
            label: lang.pick('Geri Al', 'Undo'),
            onPressed: () {
              episodeDao.setEpisode(entry.item.id, nextEp, watched: false);
            },
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(currentLanguageProvider);
    final filter = ref.watch(libraryFilterProvider);
    final filterNotifier = ref.read(libraryFilterProvider.notifier);
    final entriesAsync = ref.watch(filteredLibraryProvider);
    final allEntries = ref.watch(libraryEntriesProvider).value ?? const [];
    final customLists =
        ref.watch(customListsProvider).value ?? const <CustomListSummary>[];
    final allTags = ref.watch(allLibraryTagsProvider).value ?? const <String>[];
    final scheme = Theme.of(context).colorScheme;

    if (_searchController.text != filter.searchQuery) {
      _searchController.value = TextEditingValue(
        text: filter.searchQuery,
        selection: TextSelection.collapsed(offset: filter.searchQuery.length),
      );
    }

    // Collect distinct genres across the user's library for quick filtering.
    final genreMap = <int, String>{};
    for (final entry in allEntries) {
      for (final g in entry.genres) {
        genreMap.putIfAbsent(g.id, () => g.name);
      }
    }
    final availableGenres = [
      for (final e in genreMap.entries) Genre(e.key, e.value),
    ]..sort((a, b) => a.labelFor(lang).compareTo(b.labelFor(lang)));
    final activeGenreId =
        genreMap.containsKey(filter.genreId) ? filter.genreId : null;
    final activeListId =
        customLists.any((s) => s.list.id == filter.customListId)
            ? filter.customListId
            : null;
    final activeTag = allTags.contains(filter.tag) ? filter.tag : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 40,
                      child: TextField(
                        controller: _searchController,
                        onChanged: (value) {
                          if (_viewMode != _LibraryViewMode.grid) {
                            setState(() => _viewMode = _LibraryViewMode.grid);
                          }
                          filterNotifier.setSearchQuery(value);
                        },
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          prefixIcon: const Icon(Icons.search, size: 20),
                          hintText: lang.pick(
                            'Kütüphanede ara (başlık, not, tür veya #etiket)...',
                            'Search library (title, note, genre, or #tag)...',
                          ),
                          suffixIcon: filter.searchQuery.isNotEmpty
                              ? IconButton(
                                  tooltip: lang.pick('Temizle', 'Clear'),
                                  onPressed: () {
                                    _searchController.clear();
                                    filterNotifier.setSearchQuery('');
                                  },
                                  icon: const Icon(Icons.clear, size: 18),
                                )
                              : null,
                        ),
                      ),
                    ),
                  ),
                  if (allEntries.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    ActionChip(
                      avatar: Icon(
                        Icons.casino_outlined,
                        size: 18,
                        color: scheme.primary,
                      ),
                      label: Text(lang.pick('Ne İzlesem?', 'Surprise Me')),
                      onPressed: () {
                        final planned = [
                          for (final e in allEntries)
                            if (e.item.status == WatchStatus.planned ||
                                e.item.status == WatchStatus.watching)
                              e.toSummary(),
                        ];
                        final pool = planned.isNotEmpty
                            ? planned
                            : [for (final e in allEntries) e.toSummary()];
                        showRandomPickDialog(
                          context,
                          candidates: pool,
                          sourceLabel: planned.isNotEmpty
                              ? lang.pick(
                                  'İzlenecek / İzleniyor Listemden',
                                  'From My Watchlist',
                                )
                              : lang.pick('Kütüphanemden', 'From My Library'),
                          lang: lang,
                        );
                      },
                    ),
                  ],
                  if (allEntries.any((e) => e.isTv)) ...[
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: lang.pick(
                        'Yeni bölümleri kontrol et',
                        'Check for new episodes',
                      ),
                      onPressed:
                          _checkingAiring ? null : () => _checkAiringShows(),
                      icon: _checkingAiring
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.update_rounded, size: 20),
                    ),
                  ],
                  const SizedBox(width: 10),
                  SegmentedButton<_LibraryViewMode>(
                    showSelectedIcon: false,
                    style: SegmentedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    segments: [
                      ButtonSegment(
                        value: _LibraryViewMode.grid,
                        icon: const Icon(Icons.grid_view_rounded, size: 18),
                        label: Text(lang.pick('Kütüphane', 'Grid')),
                      ),
                      ButtonSegment(
                        value: _LibraryViewMode.diary,
                        icon: const Icon(Icons.calendar_month_outlined, size: 18),
                        label: Text(lang.pick('Günlük', 'Diary')),
                      ),
                    ],
                    selected: {_viewMode},
                    onSelectionChanged: (selection) {
                      setState(() => _viewMode = selection.first);
                    },
                  ),
                ],
              ),
              if (_viewMode == _LibraryViewMode.grid) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilterChip(
                      label: Text(lang.pick('Tümü', 'All')),
                      selected: filter.status == null &&
                          !filter.favoritesOnly &&
                          activeListId == null,
                      onSelected: (_) {
                        filterNotifier.setStatus(null);
                        filterNotifier.setFavoritesOnly(false);
                        filterNotifier.setCustomListId(null);
                      },
                    ),
                    FilterChip(
                      avatar: Icon(
                        filter.favoritesOnly
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        size: 16,
                        color: Colors.pinkAccent.shade400,
                      ),
                      label: Text(lang.pick('Favoriler', 'Favorites')),
                      selected: filter.favoritesOnly,
                      onSelected: filterNotifier.setFavoritesOnly,
                    ),
                    for (final status in WatchStatus.values)
                      FilterChip(
                        label: Text(status.labelFor(lang)),
                        selected: filter.status == status,
                        onSelected: (selected) =>
                            filterNotifier.setStatus(selected ? status : null),
                      ),
                    const SizedBox(width: 6),
                    for (final type in MediaType.values)
                      FilterChip(
                        label: Text(type.labelFor(lang)),
                        selected: filter.mediaType == type,
                        onSelected: (selected) =>
                            filterNotifier.setMediaType(selected ? type : null),
                      ),
                    if (availableGenres.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      DropdownButton<int?>(
                        value: activeGenreId,
                        underline: const SizedBox.shrink(),
                        borderRadius: BorderRadius.circular(12),
                        hint: Text(lang.pick('Tüm Türler', 'All Genres')),
                        onChanged: filterNotifier.setGenreId,
                        items: [
                          DropdownMenuItem<int?>(
                            value: null,
                            child: Text(lang.pick('Tüm Türler', 'All Genres')),
                          ),
                          for (final g in availableGenres)
                            DropdownMenuItem<int?>(
                              value: g.id,
                              child: Text(g.labelFor(lang)),
                            ),
                        ],
                      ),
                    ],
                    if (allTags.isNotEmpty) ...[
                      const SizedBox(width: 8),
                      DropdownButton<String?>(
                        value: activeTag,
                        underline: const SizedBox.shrink(),
                        borderRadius: BorderRadius.circular(12),
                        hint: Text(lang.pick('Tüm Etiketler', 'All Tags')),
                        onChanged: filterNotifier.setTag,
                        items: [
                          DropdownMenuItem<String?>(
                            value: null,
                            child: Text(lang.pick('Tüm Etiketler', 'All Tags')),
                          ),
                          for (final tag in allTags)
                            DropdownMenuItem<String?>(
                              value: tag,
                              child: Text('#$tag'),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(width: 8),
                    DropdownButton<LibrarySort>(
                      value: filter.sort,
                      underline: const SizedBox.shrink(),
                      borderRadius: BorderRadius.circular(12),
                      onChanged: (sort) {
                        if (sort != null) filterNotifier.setSort(sort);
                      },
                      items: [
                        for (final sort in LibrarySort.values)
                          DropdownMenuItem(
                            value: sort,
                            child: Text(sort.labelFor(lang)),
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final summary in customLists)
                      GestureDetector(
                        onSecondaryTap: () =>
                            _showManageListDialog(summary.list, lang),
                        onLongPress: () =>
                            _showManageListDialog(summary.list, lang),
                        child: FilterChip(
                          avatar: const Icon(Icons.playlist_play_rounded, size: 17),
                          label: Text(
                            '${summary.list.name} (${summary.itemCount})',
                          ),
                          selected: activeListId == summary.list.id,
                          onSelected: (selected) => filterNotifier
                              .setCustomListId(selected ? summary.list.id : null),
                        ),
                      ),
                    ActionChip(
                      avatar: Icon(
                        Icons.add,
                        size: 16,
                        color: scheme.primary,
                      ),
                      label: Text(lang.pick('Yeni Liste', 'New List')),
                      onPressed: () => _showCreateListDialog(lang),
                    ),
                    if (activeListId != null)
                      IconButton(
                        tooltip: lang.pick('Listeyi düzenle / sil', 'Edit / delete list'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () {
                          final current = customLists
                              .firstWhere((s) => s.list.id == activeListId)
                              .list;
                          _showManageListDialog(current, lang);
                        },
                        icon: const Icon(Icons.edit_outlined, size: 18),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _viewMode == _LibraryViewMode.diary
              ? const DiaryView()
              : entriesAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(
              child: Text(
                lang.pick(
                  'Kütüphane yüklenemedi: $e',
                  'Could not load library: $e',
                ),
              ),
            ),
            data: (entries) {
              if (entries.isEmpty) {
                return Center(
                  child: Text(
                    lang.pick(
                      'Bu filtreye uygun kayıt yok. "Ara" sekmesinden film veya dizi ekleyebilirsin.',
                      'No entries match this filter. You can add movies or TV shows from the "Search" tab.',
                    ),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                );
              }
              return ResponsivePosterGrid(
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final summary = entry.toSummary();
                  final nextEp = entry.nextEpisode;
                  return PosterCard(
                    summary: summary,
                    status: entry.item.status,
                    userRating: entry.item.userRating,
                    progressLabel: entry.progressLabel,
                    nextEpisodeLabel: entry.nextEpisodeLabel,
                    airingBadgeLabel: entry.airingBadgeFor(lang),
                    onMarkNextEpisode: nextEp == null
                        ? null
                        : () => _markNextEpisode(entry, nextEp),
                    onQuickStatus: (targetStatus) {
                      toggleQuickStatusWithFeedback(
                        context,
                        ref,
                        summary,
                        targetStatus,
                      );
                    },
                    onTap: () => showTitleDetailDialog(context, summary),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}



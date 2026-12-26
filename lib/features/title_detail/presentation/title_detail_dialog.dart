import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/tables.dart';
import '../../../core/l10n/app_language.dart';
import '../../../core/models/media_type.dart';
import '../../../core/models/title_summary.dart';
import '../../../core/network/tmdb_models.dart';
import '../../../core/network/tmdb_providers.dart';
import '../../../core/settings/app_settings_providers.dart';
import '../../../core/widgets/cached_tmdb_image.dart';
import '../../diary/presentation/diary_providers.dart';
import '../../episodes/presentation/season_episode_panel.dart';
import '../../library/domain/watch_status.dart';
import '../../library/presentation/library_providers.dart';
import '../../library/presentation/watch_status_style.dart';
import '../../lists/data/custom_list_dao.dart';
import '../../lists/presentation/lists_providers.dart';
import 'person_credits_dialog.dart';

Future<void> showTitleDetailDialog(
  BuildContext context,
  TitleSummary summary,
) {
  return showDialog<void>(
    context: context,
    builder: (_) => TitleDetailDialog(summary: summary),
  );
}

class TitleDetailDialog extends ConsumerStatefulWidget {
  const TitleDetailDialog({super.key, required this.summary});

  final TitleSummary summary;

  @override
  ConsumerState<TitleDetailDialog> createState() => _TitleDetailDialogState();
}

class _TitleDetailDialogState extends ConsumerState<TitleDetailDialog> {
  final TextEditingController _noteController = TextEditingController();
  final TextEditingController _tagController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final List<TitleSummary> _history = [];

  late TitleSummary _currentSummary = widget.summary;
  int? _boundItemId;
  int? _syncedRuntimeItemId;
  int? _syncedBackdropItemId;
  int? _syncedPeopleItemId;
  bool _savingNote = false;
  bool _autoAddedByFavorite = false;
  bool _showWatchHistory = false;

  @override
  void dispose() {
    _noteController.dispose();
    _tagController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _syncNoteField(LibraryItem? item) {
    if (item == null) {
      _boundItemId = null;
      return;
    }
    if (_boundItemId != item.id) {
      _boundItemId = item.id;
      _noteController.text = item.note ?? '';
    }
  }

  void _syncRuntimeIfNeeded(LibraryItem? item, int? fetchedRuntime) {
    if (item == null ||
        fetchedRuntime == null ||
        fetchedRuntime <= 0 ||
        item.runtimeMinutes == fetchedRuntime ||
        _syncedRuntimeItemId == item.id) {
      return;
    }
    _syncedRuntimeItemId = item.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(libraryDaoProvider).setRuntimeMinutes(item.id, fetchedRuntime);
    });
  }

  void _syncBackdropIfNeeded(LibraryItem? item, String? fetchedBackdrop) {
    if (item == null ||
        fetchedBackdrop == null ||
        item.backdropPath == fetchedBackdrop ||
        _syncedBackdropItemId == item.id) {
      return;
    }
    _syncedBackdropItemId = item.id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(libraryDaoProvider).setBackdropPath(item.id, fetchedBackdrop);
    });
  }

  void _syncPeopleIfNeeded(LibraryItem? item, RichTitleDetails? rich) {
    if (item == null ||
        rich == null ||
        _syncedPeopleItemId == item.id ||
        (rich.creators.isEmpty && rich.cast.isEmpty)) {
      return;
    }
    _syncedPeopleItemId = item.id;
    final people = <ItemPeopleCompanion>[];
    final seen = <(int, String)>{};
    for (final c in rich.creators) {
      final id = c.id;
      if (id == null) continue;
      final role =
          item.mediaType == MediaType.movie ? 'Director' : 'Creator';
      if (seen.add((id, role))) {
        people.add(
          ItemPeopleCompanion.insert(
            itemId: item.id,
            personId: id,
            name: c.name,
            role: role,
            profilePath: c.profilePath != null
                ? Value(c.profilePath)
                : const Value.absent(),
          ),
        );
      }
    }
    for (final member in rich.cast) {
      final id = member.id;
      if (id == null) continue;
      if (seen.add((id, 'Cast'))) {
        people.add(
          ItemPeopleCompanion.insert(
            itemId: item.id,
            personId: id,
            name: member.name,
            role: 'Cast',
            profilePath: member.profilePath != null
                ? Value(member.profilePath)
                : const Value.absent(),
          ),
        );
      }
    }
    if (people.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(libraryDaoProvider).replacePeople(item.id, people);
    });
  }

  Future<void> _flushUnsavedNoteIfNeeded(LibraryItem? item) async {
    if (item == null || _boundItemId != item.id) return;
    final trimmed = _noteController.text.trim();
    final normalizedNew = trimmed.isEmpty ? null : trimmed;
    final normalizedOld =
        (item.note == null || item.note!.trim().isEmpty) ? null : item.note!.trim();
    if (normalizedNew == normalizedOld) return;
    if (normalizedNew != null && normalizedNew.length > kNoteMaxLength) return;
    await ref.read(libraryDaoProvider).setNote(item.id, normalizedNew);
  }

  Future<void> _closeDialog(LibraryItem? item) async {
    await _flushUnsavedNoteIfNeeded(item);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _navigateToSummary(
    TitleSummary nextSummary,
    LibraryItem? currentItem,
  ) async {
    await _flushUnsavedNoteIfNeeded(currentItem);
    if (!mounted) return;
    setState(() {
      _history.add(_currentSummary);
      _currentSummary = nextSummary;
      _boundItemId = null;
      _syncedRuntimeItemId = null;
      _syncedBackdropItemId = null;
      _syncedPeopleItemId = null;
      _autoAddedByFavorite = false;
      _showWatchHistory = false;
      _noteController.clear();
      _tagController.clear();
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  Future<void> _navigateBack(LibraryItem? currentItem) async {
    if (_history.isEmpty) return;
    await _flushUnsavedNoteIfNeeded(currentItem);
    if (!mounted) return;
    setState(() {
      _currentSummary = _history.removeLast();
      _boundItemId = null;
      _syncedRuntimeItemId = null;
      _syncedBackdropItemId = null;
      _syncedPeopleItemId = null;
      _autoAddedByFavorite = false;
      _showWatchHistory = false;
      _noteController.clear();
      _tagController.clear();
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  Future<void> _saveNote(int itemId, AppLanguage lang) async {
    setState(() => _savingNote = true);
    try {
      await ref
          .read(libraryDaoProvider)
          .setNote(itemId, _noteController.text);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(lang.pick('Not kaydedildi.', 'Note saved.')),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _savingNote = false);
    }
  }

  Future<void> _openExternalUrl(
    String url,
    AppLanguage lang, {
    Set<String> allowedHosts = const {'www.youtube.com', 'www.themoviedb.org'},
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        !allowedHosts.contains(uri.host)) {
      return;
    }
    try {
      if (Platform.isWindows) {
        await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
      } else if (Platform.isMacOS) {
        await Process.run('open', [url]);
      } else if (Platform.isLinux) {
        await Process.run('xdg-open', [url]);
      }
    } catch (_) {
      await Clipboard.setData(ClipboardData(text: url));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                'Bağlantı panoya kopyalandı.',
                'Link copied to clipboard.',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _confirmRemove(LibraryItem item, AppLanguage lang) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(lang.pick('Kütüphaneden kaldır', 'Remove from Library')),
        content: Text(
          lang.pick(
            '"${item.title}" kütüphaneden ve varsa bölüm kayıtlarından kaldırılsın mı?',
            'Remove "${item.title}" and its episode records from your library?',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(lang.pick('Vazgeç', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(lang.pick('Kaldır', 'Remove')),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await ref.read(libraryServiceProvider).removeWithSnapshot(item.id);
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(currentLanguageProvider);
    final favorites =
        ref.watch(favoriteTitlesProvider).value ?? const <TitleKey>{};
    final summary = _currentSummary;
    final itemAsync = ref.watch(libraryItemProvider(summary.key));
    final richAsync = ref.watch(richTitleDetailsProvider(summary.key));
    final rich = richAsync.value;
    final item = itemAsync.value;
    final isFavorite = favorites.contains(summary.key);
    _syncNoteField(item);
    _syncRuntimeIfNeeded(item, rich?.runtimeMinutes);
    _syncBackdropIfNeeded(item, rich?.backdropPath);
    _syncPeopleIfNeeded(item, rich);
    final effectiveBackdrop = rich?.backdropPath ?? item?.backdropPath;

    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final effectiveRuntime = rich?.runtimeMinutes ?? item?.runtimeMinutes;
    final runtimeText = switch (effectiveRuntime) {
      final m? when summary.mediaType == MediaType.movie =>
        lang.pick('$m dk', '$m min'),
      final m? => lang.pick('~$m dk / bölüm', '~$m min / ep'),
      null => null,
    };
    final metaParts = [
      summary.metaLabelFor(lang),
      ?runtimeText,
      if (summary.voteAverage != null)
        '★ ${summary.voteAverage!.toStringAsFixed(1)}',
    ];

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _flushUnsavedNoteIfNeeded(item);
        }
      },
      child: Dialog(
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860, maxHeight: 760),
          child: Column(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (effectiveBackdrop != null) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(14),
                          child: SizedBox(
                            height: 175,
                            width: double.infinity,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                CachedTmdbImage(
                                  imagePath: effectiveBackdrop,
                                  size: 'w780',
                                  cacheWidth: 960,
                                  placeholderIcon: Icons.movie,
                                  placeholderIconSize: 40,
                                ),
                                DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Colors.transparent,
                                        scheme.surface.withValues(alpha: 0.72),
                                        scheme.surface,
                                      ],
                                      stops: const [0.35, 0.82, 1.0],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: SizedBox(
                              width: 160,
                              height: 240,
                              child: CachedTmdbImage(
                                imagePath: summary.posterPath,
                                size: 'w342',
                                cacheWidth: 320,
                                placeholderIcon: Icons.movie,
                                placeholderIconSize: 48,
                              ),
                            ),
                          ),
                          const SizedBox(width: 20),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    if (_history.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(right: 4),
                                        child: IconButton(
                                          tooltip: lang.pick(
                                            'Önceki yapıma dön',
                                            'Back to previous title',
                                          ),
                                          onPressed: () => _navigateBack(item),
                                          icon: const Icon(Icons.arrow_back),
                                        ),
                                      ),
                                    Expanded(
                                      child: Text(
                                        summary.title,
                                        style: textTheme.headlineSmall?.copyWith(
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: lang.pick('Kapat', 'Close'),
                                      onPressed: () => _closeDialog(item),
                                      icon: const Icon(Icons.close),
                                    ),
                                  ],
                                ),
                              if (summary.originalTitle.isNotEmpty &&
                                  summary.originalTitle != summary.title)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Text(
                                    summary.originalTitle,
                                    style: textTheme.bodyMedium?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontStyle: FontStyle.italic,
                                    ),
                                  ),
                                ),
                              Text(
                                metaParts.join(' · '),
                                style: textTheme.bodyMedium?.copyWith(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              if (rich != null && rich.creators.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      '${summary.mediaType == MediaType.movie ? lang.pick("Yönetmen", "Director") : lang.pick("Yaratıcı / Yapımcı", "Creator / Producer")}:',
                                      style: textTheme.bodySmall?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    for (final c in rich.creators)
                                      c.id != null
                                          ? ActionChip(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              avatar: const Icon(
                                                Icons.person_search_outlined,
                                                size: 15,
                                              ),
                                              label: Text(
                                                c.name,
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                ),
                                              ),
                                              onPressed: () =>
                                                  showPersonCreditsDialog(
                                                context,
                                                personId: c.id!,
                                                fallbackName: c.name,
                                                fallbackProfilePath:
                                                    c.profilePath,
                                              ),
                                            )
                                          : Text(
                                              c.name,
                                              style: textTheme.bodySmall
                                                  ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                  ],
                                ),
                              ],
                              if (rich != null && rich.tagline.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(
                                  '"${rich.tagline}"',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: scheme.secondary,
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 10),
                              if (summary.overview.isNotEmpty)
                                Text(
                                  summary.overview,
                                  style: textTheme.bodyMedium?.copyWith(
                                    height: 1.45,
                                  ),
                                )
                              else
                                Text(
                                  lang.pick(
                                    'Özet bulunmuyor.',
                                    'No overview available.',
                                  ),
                                  style: textTheme.bodyMedium?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              const SizedBox(height: 16),
                              Wrap(
                                spacing: 10,
                                runSpacing: 10,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  _buildStatusSection(summary, item, lang),
                                  FilterChip(
                                    avatar: Icon(
                                      isFavorite
                                          ? Icons.favorite_rounded
                                          : Icons.favorite_border_rounded,
                                      size: 18,
                                      color: Colors.pinkAccent.shade400,
                                    ),
                                    label: Text(
                                      lang.pick('Favori', 'Favorite'),
                                    ),
                                    selected: isFavorite,
                                    onSelected: (_) async {
                                      if (item == null) {
                                        _autoAddedByFavorite = true;
                                        await ref
                                            .read(libraryServiceProvider)
                                            .add(
                                              summary,
                                              WatchStatus.planned,
                                              isFavorite: true,
                                            );
                                        return;
                                      }
                                      final shouldUndoAutoAdd =
                                          _autoAddedByFavorite &&
                                              item.status ==
                                                  WatchStatus.planned &&
                                              item.userRating == null;
                                      final nextFav = !item.isFavorite;
                                      await ref
                                          .read(libraryDaoProvider)
                                          .setFavorite(
                                            summary.key,
                                            isFavorite: nextFav,
                                          );
                                      if (!nextFav && shouldUndoAutoAdd) {
                                        _autoAddedByFavorite = false;
                                        await ref
                                            .read(libraryServiceProvider)
                                            .removeIfUnmodifiedPlanned(
                                              summary.key,
                                            );
                                      }
                                    },
                                  ),
                                  if (rich?.youtubeTrailerUrl case final url?)
                                    OutlinedButton.icon(
                                      onPressed: () =>
                                          _openExternalUrl(url, lang),
                                      icon: const Icon(
                                        Icons.play_circle_fill,
                                        color: Colors.redAccent,
                                      ),
                                      label: Text(
                                        lang.pick(
                                          'Fragmanı İzle',
                                          'Watch Trailer',
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (rich != null && rich.watchProviders.isNotEmpty) ...[
                      const Divider(height: 32),
                      _buildWatchProvidersSection(rich.watchProviders, lang),
                    ],
                    if (item != null) ...[
                      const Divider(height: 32),
                      _buildRatingAndNote(item, lang),
                      const SizedBox(height: 16),
                      _buildWatchHistorySection(item, lang),
                      const Divider(height: 28),
                      _buildListsAndTagsSection(item, lang),
                      if (summary.mediaType == MediaType.tv) ...[
                        const Divider(height: 32),
                        SeasonEpisodePanel(
                          itemId: item.id,
                          summary: summary,
                          currentStatus: item.status,
                        ),
                      ],
                    ],
                    if (rich != null && rich.cast.isNotEmpty) ...[
                      const Divider(height: 32),
                      _buildCastSection(rich.cast, lang),
                    ],
                    if (rich != null && rich.recommendations.isNotEmpty) ...[
                      const Divider(height: 32),
                      _buildRecommendationsSection(
                        rich.recommendations,
                        item,
                        lang,
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (item != null)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: scheme.outlineVariant),
                  ),
                ),
                child: Row(
                  children: [
                    TextButton.icon(
                      onPressed: () => _confirmRemove(item, lang),
                      icon: Icon(Icons.delete_outline, color: scheme.error),
                      label: Text(
                        lang.pick(
                          'Kütüphaneden kaldır',
                          'Remove from Library',
                        ),
                        style: TextStyle(color: scheme.error),
                      ),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () => _closeDialog(item),
                      child: Text(lang.pick('Tamam', 'Done')),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    ),
    );
  }

  Widget _buildStatusSection(
    TitleSummary summary,
    LibraryItem? item,
    AppLanguage lang,
  ) {
    final service = ref.read(libraryServiceProvider);
    final dao = ref.read(libraryDaoProvider);

    if (item == null) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final status in WatchStatus.values)
            FilledButton.tonalIcon(
              onPressed: () async {
                _autoAddedByFavorite = false;
                final res = await service.add(summary, status);
                if (res.seasonError != null && mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        lang.pick(
                          'Kütüphaneye eklendi ancak sezonlar alınamadı: '
                              '${res.seasonError!.userMessageForLang(lang)}',
                          'Added to library, but seasons could not be fetched: '
                              '${res.seasonError!.userMessageForLang(lang)}',
                        ),
                      ),
                    ),
                  );
                }
              },
              icon: Icon(status.icon, size: 18),
              label: Text(
                lang.pick(
                  'Kütüphaneye ekle: ${status.labelFor(lang)}',
                  'Add to Library: ${status.labelFor(lang)}',
                ),
              ),
            ),
        ],
      );
    }

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final status in WatchStatus.values)
          ChoiceChip(
            avatar: Icon(status.icon, size: 18),
            label: Text(status.labelFor(lang)),
            selected: item.status == status,
            onSelected: (selected) {
              if (!selected || item.status == status) return;
              _autoAddedByFavorite = false;
              dao.setStatus(item.id, status);
            },
          ),
      ],
    );
  }

  Widget _buildRatingAndNote(LibraryItem item, AppLanguage lang) {
    final dao = ref.read(libraryDaoProvider);
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              lang.pick('Puanım:', 'My Rating:'),
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 12),
            Wrap(
              spacing: 4,
              children: [
                for (var r = 1; r <= 10; r++)
                  ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text('$r'),
                    selected: item.userRating == r,
                    onSelected: (selected) =>
                        dao.setRating(item.id, selected ? r : null),
                  ),
              ],
            ),
            if (item.userRating != null) ...[
              const SizedBox(width: 8),
              IconButton(
                tooltip: lang.pick('Puanı temizle', 'Clear rating'),
                onPressed: () => dao.setRating(item.id, null),
                icon: const Icon(Icons.clear, size: 18),
              ),
            ],
          ],
        ),
        const SizedBox(height: 16),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _noteController,
                maxLength: kNoteMaxLength,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: lang.pick('Kısa not', 'Short note'),
                  hintText: lang.pick(
                    'Bu film/dizi hakkında notun...',
                    'Your note about this movie/show...',
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.tonalIcon(
              onPressed: _savingNote ? null : () => _saveNote(item.id, lang),
              icon: const Icon(Icons.save_outlined, size: 18),
              label: Text(lang.pick('Notu kaydet', 'Save note')),
            ),
          ],
        ),
      ],
    );
  }

  static String _formatDate(DateTime date) {
    final d = date.day.toString().padLeft(2, '0');
    final m = date.month.toString().padLeft(2, '0');
    return '$d.$m.${date.year}';
  }

  Future<void> _pickWatchedDate(LibraryItem item) async {
    final initial = item.watchedAt ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1900),
      lastDate: DateTime.now().add(const Duration(days: 365)),
    );
    if (picked == null || !mounted) return;
    await ref.read(watchLogDaoProvider).updateWatchedAt(item.id, picked);
  }

  Future<void> _showRewatchDialog(LibraryItem item, AppLanguage lang) async {
    DateTime selectedDate = DateTime.now();
    int? selectedRating = item.userRating;
    final noteController = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text(lang.pick('Tekrar İzleme Kaydet', 'Log Rewatch')),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(lang.pick('Tarih:', 'Date:')),
                    const SizedBox(width: 8),
                    ActionChip(
                      avatar: const Icon(Icons.calendar_today, size: 16),
                      label: Text(_formatDate(selectedDate)),
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: ctx,
                          initialDate: selectedDate,
                          firstDate: DateTime(1900),
                          lastDate: DateTime.now().add(const Duration(days: 365)),
                        );
                        if (picked != null) {
                          setDialogState(() => selectedDate = picked);
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  lang.pick('Puan (opsiyonel):', 'Rating (optional):'),
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (var r = 1; r <= 10; r++)
                      ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        label: Text('$r'),
                        selected: selectedRating == r,
                        onSelected: (sel) => setDialogState(
                          () => selectedRating = sel ? r : null,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: noteController,
                  maxLength: kNoteMaxLength,
                  maxLines: 2,
                  decoration: InputDecoration(
                    labelText: lang.pick('Not (opsiyonel)', 'Note (optional)'),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(lang.pick('Vazgeç', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(lang.pick('Kaydet', 'Save')),
            ),
          ],
        ),
      ),
    );
    final note = noteController.text;
    noteController.dispose();
    if (confirmed != true || !mounted) return;
    await ref.read(watchLogDaoProvider).logWatch(
          item.id,
          watchedAt: selectedDate,
          userRating: selectedRating,
          note: note,
          isRewatch: true,
        );
    setState(() => _showWatchHistory = true);
  }

  Future<void> _showQuickCreateListDialog(
    LibraryItem item,
    AppLanguage lang,
  ) async {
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
            hintText: lang.pick('Liste adı...', 'List name...'),
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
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
    final dao = ref.read(customListDaoProvider);
    final newListId = await dao.createList(name);
    await dao.setMembership(listId: newListId, itemId: item.id, member: true);
  }

  Future<void> _addTag(int itemId) async {
    final raw = _tagController.text;
    if (raw.trim().isEmpty) return;
    _tagController.clear();
    await ref.read(itemTagDaoProvider).addTag(itemId, raw);
  }

  Widget _buildWatchHistorySection(LibraryItem item, AppLanguage lang) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final logs = ref.watch(itemWatchLogsProvider(item.id)).value ?? const [];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ActionChip(
              avatar: const Icon(Icons.event_outlined, size: 17),
              label: Text(
                item.watchedAt != null
                    ? lang.pick(
                        'İzlendi: ${_formatDate(item.watchedAt!)}',
                        'Watched: ${_formatDate(item.watchedAt!)}',
                      )
                    : lang.pick('İzleme tarihi seç', 'Set watch date'),
              ),
              onPressed: () => _pickWatchedDate(item),
            ),
            FilledButton.tonalIcon(
              onPressed: () => _showRewatchDialog(item, lang),
              icon: const Icon(Icons.replay, size: 18),
              label: Text(
                item.rewatchCount > 0
                    ? lang.pick(
                        'Tekrar İzledim (+1) · ×${item.rewatchCount}',
                        'Rewatched (+1) · ×${item.rewatchCount}',
                      )
                    : lang.pick('Tekrar İzledim (+1)', 'Rewatched (+1)'),
              ),
            ),
            if (logs.isNotEmpty)
              TextButton.icon(
                onPressed: () =>
                    setState(() => _showWatchHistory = !_showWatchHistory),
                icon: Icon(
                  _showWatchHistory
                      ? Icons.expand_less
                      : Icons.expand_more,
                  size: 18,
                ),
                label: Text(
                  lang.pick(
                    'İzleme Geçmişi (${logs.length})',
                    'Watch History (${logs.length})',
                  ),
                ),
              ),
          ],
        ),
        if (_showWatchHistory && logs.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Column(
              children: [
                for (final log in logs)
                  ListTile(
                    dense: true,
                    leading: Icon(
                      log.isRewatch ? Icons.replay : Icons.check_circle_outline,
                      size: 18,
                      color: log.isRewatch
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    title: Row(
                      children: [
                        Text(
                          _formatDate(log.watchedAt),
                          style: textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (log.isRewatch) ...[
                          const SizedBox(width: 8),
                          Text(
                            lang.pick('Tekrar', 'Rewatch'),
                            style: textTheme.labelSmall?.copyWith(
                              color: scheme.primary,
                            ),
                          ),
                        ],
                        if (log.userRating != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            '★ ${log.userRating}/10',
                            style: textTheme.labelSmall?.copyWith(
                              color: Colors.amber.shade700,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ],
                    ),
                    subtitle: (log.note != null && log.note!.isNotEmpty)
                        ? Text(
                            log.note!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          )
                        : null,
                    trailing: IconButton(
                      tooltip: lang.pick('Kaydı sil', 'Delete log'),
                      icon: Icon(
                        Icons.delete_outline,
                        size: 18,
                        color: scheme.error,
                      ),
                      onPressed: () =>
                          ref.read(watchLogDaoProvider).deleteLog(log.id),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildListsAndTagsSection(LibraryItem item, AppLanguage lang) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final lists =
        ref.watch(customListsProvider).value ?? const <CustomListSummary>[];
    final memberListIds =
        ref.watch(itemListIdsProvider(item.id)).value ?? const <int>{};
    final tags = ref.watch(itemTagsProvider(item.id)).value ?? const <String>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          lang.pick('Listeler', 'Lists'),
          style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final summary in lists)
              FilterChip(
                visualDensity: VisualDensity.compact,
                label: Text(summary.list.name),
                selected: memberListIds.contains(summary.list.id),
                onSelected: (selected) => ref
                    .read(customListDaoProvider)
                    .setMembership(
                      listId: summary.list.id,
                      itemId: item.id,
                      member: selected,
                    ),
              ),
            ActionChip(
              visualDensity: VisualDensity.compact,
              avatar: Icon(Icons.add, size: 16, color: scheme.primary),
              label: Text(lang.pick('Yeni Liste', 'New List')),
              onPressed: () => _showQuickCreateListDialog(item, lang),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          lang.pick('Etiketler', 'Tags'),
          style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final tag in tags)
              InputChip(
                visualDensity: VisualDensity.compact,
                label: Text('#$tag'),
                onDeleted: () =>
                    ref.read(itemTagDaoProvider).removeTag(item.id, tag),
              ),
            SizedBox(
              width: 180,
              height: 36,
              child: TextField(
                controller: _tagController,
                onSubmitted: (_) => _addTag(item.id),
                decoration: InputDecoration(
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  hintText: lang.pick('Etiket ekle...', 'Add tag...'),
                  suffixIcon: IconButton(
                    padding: EdgeInsets.zero,
                    tooltip: lang.pick('Ekle', 'Add'),
                    onPressed: () => _addTag(item.id),
                    icon: const Icon(Icons.add, size: 18),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildWatchProvidersSection(
    WatchProvidersInfo providers,
    AppLanguage lang,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    Widget buildGroup(String label, List<WatchProvider> list) {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 110,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  label,
                  style: textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            Expanded(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in list)
                    Container(
                      padding: const EdgeInsets.fromLTRB(6, 4, 10, 4),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (p.logoPath != null) ...[
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: SizedBox(
                                width: 24,
                                height: 24,
                                child: CachedTmdbImage(
                                  imagePath: p.logoPath,
                                  size: 'w92',
                                  cacheWidth: 64,
                                  placeholderIcon: Icons.tv,
                                  placeholderIconSize: 18,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Text(
                            p.name,
                            style: textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              lang.pick('Hangi Platformda?', 'Where to Watch'),
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            if (providers.region.isNotEmpty) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  providers.region,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: scheme.onPrimaryContainer,
                  ),
                ),
              ),
            ],
            const Spacer(),
            if (providers.link != null)
              TextButton.icon(
                onPressed: () => _openExternalUrl(providers.link!, lang),
                icon: const Icon(Icons.open_in_new, size: 15),
                label: const Text(
                  'JustWatch / TMDB',
                  style: TextStyle(fontSize: 12),
                ),
              ),
          ],
        ),
        if (providers.flatrate.isNotEmpty)
          buildGroup(
            lang.pick('Abonelik / Yayın', 'Stream'),
            providers.flatrate,
          ),
        if (providers.rent.isNotEmpty)
          buildGroup(lang.pick('Kiralama', 'Rent'), providers.rent),
        if (providers.buy.isNotEmpty)
          buildGroup(lang.pick('Satın Alma', 'Buy'), providers.buy),
      ],
    );
  }

  Widget _buildCastSection(List<CastMember> cast, AppLanguage lang) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              lang.pick('Oyuncu Kadrosu', 'Cast'),
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              lang.pick(
                '(Diğer yapımlarını görmek için oyuncuya tıkla)',
                '(Click an actor to view their filmography)',
              ),
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 154,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: cast.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final member = cast[index];
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: member.id == null
                    ? null
                    : () => showPersonCreditsDialog(
                          context,
                          personId: member.id!,
                          fallbackName: member.name,
                          fallbackProfilePath: member.profilePath,
                        ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: SizedBox(
                    width: 96,
                    child: Column(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: SizedBox(
                            width: 80,
                            height: 96,
                            child: CachedTmdbImage(
                              imagePath: member.profilePath,
                              size: 'w185',
                              cacheWidth: 160,
                              placeholderIcon: Icons.person_outline,
                              placeholderIconSize: 28,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          member.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (member.character.isNotEmpty)
                          Text(
                            member.character,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontSize: 11,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildRecommendationsSection(
    List<TmdbSearchItem> recommendations,
    LibraryItem? currentItem,
    AppLanguage lang,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final genreMap = ref.watch(genreNamesProvider).value ??
        const <MediaType, Map<int, String>>{};

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          lang.pick('Benzer Yapımlar', 'Similar Titles'),
          style: textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 195,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: recommendations.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final rec = recommendations[index];
              final recSummary =
                  rec.toSummary(genreMap[rec.mediaType] ?? const {});
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => _navigateToSummary(recSummary, currentItem),
                child: SizedBox(
                  width: 112,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox(
                          width: 112,
                          height: 152,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              CachedTmdbImage(
                                imagePath: rec.posterPath,
                                size: 'w185',
                                cacheWidth: 224,
                                placeholderIcon: Icons.movie_outlined,
                                placeholderIconSize: 32,
                              ),
                              if (rec.voteAverage != null)
                                Positioned(
                                  top: 6,
                                  left: 6,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withValues(
                                        alpha: 0.78,
                                      ),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      '★ ${rec.voteAverage!.toStringAsFixed(1)}',
                                      style: const TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFFFFC107),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        rec.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}


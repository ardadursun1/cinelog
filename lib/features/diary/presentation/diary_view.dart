import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/app_language.dart';
import '../../../core/settings/app_settings_providers.dart';
import '../../../core/widgets/cached_tmdb_image.dart';
import '../../title_detail/presentation/title_detail_dialog.dart';
import '../data/watch_log_dao.dart';
import 'diary_providers.dart';

enum _DiaryFilterMode { all, titles, episodes, rewatches }

class DiaryView extends ConsumerStatefulWidget {
  const DiaryView({super.key});

  @override
  ConsumerState<DiaryView> createState() => _DiaryViewState();
}

class _DiaryViewState extends ConsumerState<DiaryView> {
  _DiaryFilterMode _mode = _DiaryFilterMode.all;

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(currentLanguageProvider);
    final diaryAsync = ref.watch(diaryEntriesProvider);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilterChip(
                label: Text(lang.pick('Tümü', 'All')),
                selected: _mode == _DiaryFilterMode.all,
                onSelected: (_) => setState(() => _mode = _DiaryFilterMode.all),
              ),
              FilterChip(
                label: Text(lang.pick('Filmler & Diziler', 'Titles')),
                selected: _mode == _DiaryFilterMode.titles,
                onSelected: (_) =>
                    setState(() => _mode = _DiaryFilterMode.titles),
              ),
              FilterChip(
                label: Text(lang.pick('Bölümler', 'Episodes')),
                selected: _mode == _DiaryFilterMode.episodes,
                onSelected: (_) =>
                    setState(() => _mode = _DiaryFilterMode.episodes),
              ),
              FilterChip(
                avatar: const Icon(Icons.replay, size: 16),
                label: Text(lang.pick('Tekrar İzlemeler', 'Rewatches')),
                selected: _mode == _DiaryFilterMode.rewatches,
                onSelected: (_) =>
                    setState(() => _mode = _DiaryFilterMode.rewatches),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: diaryAsync.when(
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(
              child: Text(
                lang.pick(
                  'İzleme günlüğü yüklenemedi: $e',
                  'Could not load watch diary: $e',
                ),
              ),
            ),
            data: (allEntries) {
              final entries = switch (_mode) {
                _DiaryFilterMode.all => allEntries,
                _DiaryFilterMode.titles =>
                  [for (final e in allEntries) if (!e.isEpisode) e],
                _DiaryFilterMode.episodes =>
                  [for (final e in allEntries) if (e.isEpisode) e],
                _DiaryFilterMode.rewatches =>
                  [for (final e in allEntries) if (e.isRewatch) e],
              };

              if (entries.isEmpty) {
                return Center(
                  child: Text(
                    lang.pick(
                      'Henüz izleme günlüğü kaydı yok.',
                      'No watch diary entries yet.',
                    ),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                );
              }

              final groups = _groupByMonth(entries);

              return ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                itemCount: groups.length,
                itemBuilder: (context, groupIndex) {
                  final group = groups[groupIndex];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: EdgeInsets.only(
                          top: groupIndex == 0 ? 4 : 18,
                          bottom: 8,
                        ),
                        child: Text(
                          _formatMonthYear(group.year, group.month, lang),
                          style: textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                      for (final entry in group.entries)
                        _DiaryRow(entry: entry, lang: lang),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  static List<({int year, int month, List<DiaryEntry> entries})> _groupByMonth(
    List<DiaryEntry> entries,
  ) {
    final result = <({int year, int month, List<DiaryEntry> entries})>[];
    for (final entry in entries) {
      if (result.isEmpty ||
          result.last.year != entry.date.year ||
          result.last.month != entry.date.month) {
        result.add((
          year: entry.date.year,
          month: entry.date.month,
          entries: [entry],
        ));
      } else {
        result.last.entries.add(entry);
      }
    }
    return result;
  }

  static String _formatMonthYear(int year, int month, AppLanguage lang) {
    const trMonths = [
      'Ocak',
      'Şubat',
      'Mart',
      'Nisan',
      'Mayıs',
      'Haziran',
      'Temmuz',
      'Ağustos',
      'Eylül',
      'Ekim',
      'Kasım',
      'Aralık',
    ];
    const enMonths = [
      'January',
      'February',
      'March',
      'April',
      'May',
      'June',
      'July',
      'August',
      'September',
      'October',
      'November',
      'December',
    ];
    final list = lang.isEn ? enMonths : trMonths;
    final name = (month >= 1 && month <= 12) ? list[month - 1] : '$month';
    return '$name $year';
  }
}

class _DiaryRow extends StatelessWidget {
  const _DiaryRow({required this.entry, required this.lang});

  final DiaryEntry entry;
  final AppLanguage lang;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final day = entry.date.day.toString().padLeft(2, '0');
    final note = entry.note?.trim();

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showTitleDetailDialog(context, entry.summary),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              SizedBox(
                width: 40,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      day,
                      style: textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                        height: 1.0,
                      ),
                    ),
                    Text(
                      entry.date.month.toString().padLeft(2, '0'),
                      style: textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: SizedBox(
                  width: 38,
                  height: 57,
                  child: CachedTmdbImage(
                    imagePath: entry.summary.posterPath,
                    size: 'w92',
                    cacheWidth: 96,
                    placeholderIcon: Icons.movie,
                    placeholderIconSize: 20,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          entry.summary.title,
                          style: textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (entry.summary.releaseYear != null)
                          Text(
                            '${entry.summary.releaseYear}',
                            style: textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        if (entry.episodeCode != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              entry.episodeCode!,
                              style: textTheme.labelSmall?.copyWith(
                                color: scheme.onSecondaryContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        if (entry.isRewatch)
                          Tooltip(
                            message: lang.pick('Tekrar İzleme', 'Rewatch'),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: scheme.primaryContainer,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.replay,
                                    size: 13,
                                    color: scheme.onPrimaryContainer,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    lang.pick('Tekrar', 'Rewatch'),
                                    style: textTheme.labelSmall?.copyWith(
                                      color: scheme.onPrimaryContainer,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (note != null && note.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (entry.userRating != null) ...[
                const SizedBox(width: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '★ ${entry.userRating}/10',
                    style: textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                      color: Colors.amber.shade700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

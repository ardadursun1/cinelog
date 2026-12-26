import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/app_language.dart';
import '../../../core/models/media_type.dart';
import '../../../core/settings/app_settings_providers.dart';
import '../../../core/widgets/cached_tmdb_image.dart';
import '../../library/domain/watch_status.dart';
import '../../title_detail/presentation/person_credits_dialog.dart';
import '../data/stats_dao.dart';

class StatsScreen extends ConsumerStatefulWidget {
  const StatsScreen({super.key});

  @override
  ConsumerState<StatsScreen> createState() => _StatsScreenState();
}

class _StatsScreenState extends ConsumerState<StatsScreen> {
  StatsPeriod _period = StatsPeriod.allTime;

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(currentLanguageProvider);
    final statsAsync = ref.watch(statsByPeriodProvider(_period));

    return statsAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(
        child: Text(
          lang.pick(
            'İstatistikler yüklenemedi: $e',
            'Could not load statistics: $e',
          ),
        ),
      ),
      data: (stats) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<StatsPeriod>(
                showSelectedIcon: false,
                segments: [
                  for (final p in StatsPeriod.values)
                    ButtonSegment(
                      value: p,
                      label: Text(p.labelFor(lang)),
                    ),
                ],
                selected: {_period},
                onSelectionChanged: (sel) =>
                    setState(() => _period = sel.first),
              ),
            ),
            const SizedBox(height: 20),
            Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                _SummaryCard(
                  icon: Icons.check_circle_outline,
                  title: lang.pick('Toplam İzlenen', 'Total Watched'),
                  value: '${stats.count(WatchStatus.watched)}',
                  subtitle: lang.pick(
                    '${stats.count(WatchStatus.watched, MediaType.movie)} film · '
                        '${stats.count(WatchStatus.watched, MediaType.tv)} dizi',
                    '${stats.count(WatchStatus.watched, MediaType.movie)} movies · '
                        '${stats.count(WatchStatus.watched, MediaType.tv)} TV shows',
                  ),
                ),
                _SummaryCard(
                  icon: Icons.play_circle_outline,
                  title: lang.pick('İzleniyor', 'Watching'),
                  value: '${stats.count(WatchStatus.watching)}',
                  subtitle: lang.pick(
                    '${stats.count(WatchStatus.watching, MediaType.movie)} film · '
                        '${stats.count(WatchStatus.watching, MediaType.tv)} dizi',
                    '${stats.count(WatchStatus.watching, MediaType.movie)} movies · '
                        '${stats.count(WatchStatus.watching, MediaType.tv)} TV shows',
                  ),
                ),
                _SummaryCard(
                  icon: Icons.bookmark_outline,
                  title: lang.pick('İzlenecek', 'Plan to Watch'),
                  value: '${stats.count(WatchStatus.planned)}',
                  subtitle: lang.pick(
                    '${stats.count(WatchStatus.planned, MediaType.movie)} film · '
                        '${stats.count(WatchStatus.planned, MediaType.tv)} dizi',
                    '${stats.count(WatchStatus.planned, MediaType.movie)} movies · '
                        '${stats.count(WatchStatus.planned, MediaType.tv)} TV shows',
                  ),
                ),
                if (stats.count(WatchStatus.onHold) > 0)
                  _SummaryCard(
                    icon: Icons.pause_circle_outline,
                    title: lang.pick('Beklemede', 'On Hold'),
                    value: '${stats.count(WatchStatus.onHold)}',
                    subtitle: lang.pick(
                      '${stats.count(WatchStatus.onHold, MediaType.movie)} film · '
                          '${stats.count(WatchStatus.onHold, MediaType.tv)} dizi',
                      '${stats.count(WatchStatus.onHold, MediaType.movie)} movies · '
                          '${stats.count(WatchStatus.onHold, MediaType.tv)} TV shows',
                    ),
                  ),
                if (stats.count(WatchStatus.dropped) > 0)
                  _SummaryCard(
                    icon: Icons.cancel_outlined,
                    title: lang.pick('Bıraktım', 'Dropped'),
                    value: '${stats.count(WatchStatus.dropped)}',
                    subtitle: lang.pick(
                      '${stats.count(WatchStatus.dropped, MediaType.movie)} film · '
                          '${stats.count(WatchStatus.dropped, MediaType.tv)} dizi',
                      '${stats.count(WatchStatus.dropped, MediaType.movie)} movies · '
                          '${stats.count(WatchStatus.dropped, MediaType.tv)} TV shows',
                    ),
                  ),
                _SummaryCard(
                  icon: Icons.tv_outlined,
                  title: lang.pick('İzlenen Bölüm', 'Watched Episodes'),
                  value: '${stats.watchedEpisodes}',
                  subtitle: lang.pick(
                    'Toplam tamamlanan dizi bölümü',
                    'Total completed TV episodes',
                  ),
                ),
                _SummaryCard(
                  icon: Icons.schedule_outlined,
                  title: lang.pick(
                    'Tahmini İzleme Süresi',
                    'Est. Watch Time',
                  ),
                  value: stats.watchTimePrimaryLabelFor(lang),
                  subtitle: stats.watchTimeSubtitleFor(lang),
                ),
                if (stats.averageRating != null)
                  _SummaryCard(
                    icon: Icons.star_rounded,
                    title: lang.pick('Ortalama Puan', 'Average Rating'),
                    value: stats.averageRating!.toStringAsFixed(1),
                    subtitle: lang.pick(
                      '10 üzerinden kişisel ortalama',
                      'Personal mean out of 10',
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 24),
            _ActivityHeatmapCard(
              dailyActivity: stats.dailyActivity,
              lang: lang,
            ),
            const SizedBox(height: 24),
            _RatingHistogramCard(
              distribution: stats.ratingDistribution,
              lang: lang,
            ),
            if (stats.topDirectors.isNotEmpty || stats.topActors.isNotEmpty) ...[
              const SizedBox(height: 24),
              Wrap(
                spacing: 16,
                runSpacing: 16,
                children: [
                  if (stats.topDirectors.isNotEmpty)
                    SizedBox(
                      width: 380,
                      child: _TopPeopleCard(
                        title: lang.pick(
                          'En Çok İzlenen Yönetmenler / Yaratıcılar',
                          'Most Watched Directors / Creators',
                        ),
                        people: stats.topDirectors,
                        lang: lang,
                      ),
                    ),
                  if (stats.topActors.isNotEmpty)
                    SizedBox(
                      width: 380,
                      child: _TopPeopleCard(
                        title: lang.pick(
                          'En Çok İzlenen Oyuncular',
                          'Most Watched Actors',
                        ),
                        people: stats.topActors,
                        lang: lang,
                      ),
                    ),
                ],
              ),
            ] else ...[
              const SizedBox(height: 16),
              Text(
                lang.pick(
                  'İpucu: Yönetmen ve oyuncu istatistiklerini görmek için Ayarlar\'dan "Kütüphane Meta Verilerini Yenile" aracını çalıştırabilirsin.',
                  'Tip: Run "Refresh Library Metadata" in Settings to populate director and actor rankings.',
                ),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ],
            const SizedBox(height: 24),
            _BarSection(
              title: lang.pick(
                'Tür Dağılımı (İzlenenler)',
                'Genre Breakdown (Watched)',
              ),
              emptyText: lang.pick(
                'Henüz "İzledim" olarak işaretlenmiş kayıt yok.',
                'No titles marked as "Watched" yet.',
              ),
              rows: [
                for (final g in stats.genresFor(lang)) (g.label, g.count),
              ],
            ),
            const SizedBox(height: 24),
            _BarSection(
              title: lang.pick(
                'Yapım Yılına Göre İzlenenler',
                'Watched by Release Year',
              ),
              emptyText: lang.pick(
                'Henüz "İzledim" olarak işaretlenmiş kayıt yok.',
                'No titles marked as "Watched" yet.',
              ),
              rows: [
                for (final y in stats.releaseYears) ('${y.label}', y.count),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ActivityHeatmapCard extends StatelessWidget {
  const _ActivityHeatmapCard({
    required this.dailyActivity,
    required this.lang,
  });

  final Map<DateTime, int> dailyActivity;
  final AppLanguage lang;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = today.subtract(const Duration(days: 364));
    final alignedStart = start.subtract(Duration(days: start.weekday - 1));
    final totalDays = today.difference(alignedStart).inDays + 1;
    final weekCount = (totalDays / 7).ceil();
    final maxCount = dailyActivity.values.fold<int>(0, math.max);

    Color cellColor(int count) {
      if (count <= 0) return scheme.surfaceContainerHighest;
      final ratio = maxCount > 0 ? count / maxCount : 1.0;
      if (ratio <= 0.25) return scheme.primary.withValues(alpha: 0.30);
      if (ratio <= 0.50) return scheme.primary.withValues(alpha: 0.52);
      if (ratio <= 0.75) return scheme.primary.withValues(alpha: 0.76);
      return scheme.primary;
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              lang.pick(
                'İzleme Aktivitesi (Son 52 Hafta)',
                'Watch Activity (Last 52 Weeks)',
              ),
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 14),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var w = 0; w < weekCount; w++)
                    Padding(
                      padding: const EdgeInsets.only(right: 3),
                      child: Column(
                        children: [
                          for (var d = 0; d < 7; d++)
                            Builder(
                              builder: (context) {
                                final date =
                                    alignedStart.add(Duration(days: w * 7 + d));
                                final inRange = !date.isBefore(start) &&
                                    !date.isAfter(today);
                                final count =
                                    inRange ? (dailyActivity[date] ?? 0) : 0;
                                final dateLabel =
                                    '${date.day.toString().padLeft(2, '0')}.'
                                    '${date.month.toString().padLeft(2, '0')}.${date.year}';
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 3),
                                  child: inRange
                                      ? Tooltip(
                                          message: lang.pick(
                                            '$dateLabel · $count kayıt',
                                            '$dateLabel · $count entries',
                                          ),
                                          child: Container(
                                            width: 12,
                                            height: 12,
                                            decoration: BoxDecoration(
                                              color: cellColor(count),
                                              borderRadius:
                                                  BorderRadius.circular(2.5),
                                            ),
                                          ),
                                        )
                                      : const SizedBox(width: 12, height: 12),
                                );
                              },
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RatingHistogramCard extends StatelessWidget {
  const _RatingHistogramCard({
    required this.distribution,
    required this.lang,
  });

  final Map<int, int> distribution;
  final AppLanguage lang;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final maxCount = distribution.values.fold<int>(0, math.max);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              lang.pick(
                'Kişisel Puan Dağılımı (1–10)',
                'Personal Rating Distribution (1–10)',
              ),
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 16),
            if (maxCount == 0)
              Text(
                lang.pick(
                  'Henüz puanlanmış yapım yok.',
                  'No rated titles yet.',
                ),
                style: TextStyle(color: scheme.onSurfaceVariant),
              )
            else
              SizedBox(
                height: 150,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var r = 1; r <= 10; r++)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Text(
                                '${distribution[r] ?? 0}',
                                style: textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Flexible(
                                child: FractionallySizedBox(
                                  heightFactor: maxCount > 0
                                      ? ((distribution[r] ?? 0) / maxCount)
                                          .clamp(0.03, 1.0)
                                      : 0.03,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: (distribution[r] ?? 0) > 0
                                          ? Colors.amber.shade600
                                          : scheme.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '$r',
                                style: textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TopPeopleCard extends StatelessWidget {
  const _TopPeopleCard({
    required this.title,
    required this.people,
    required this.lang,
  });

  final String title;
  final List<PersonStatRow> people;
  final AppLanguage lang;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 10),
            for (final person in people)
              ListTile(
                dense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                onTap: () => showPersonCreditsDialog(
                  context,
                  personId: person.personId,
                  fallbackName: person.name,
                  fallbackProfilePath: person.profilePath,
                ),
                leading: ClipOval(
                  child: SizedBox(
                    width: 34,
                    height: 34,
                    child: CachedTmdbImage(
                      imagePath: person.profilePath,
                      size: 'w92',
                      cacheWidth: 80,
                      placeholderIcon: Icons.person_outline,
                      placeholderIconSize: 18,
                    ),
                  ),
                ),
                title: Text(
                  person.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${person.count}',
                    style: textTheme.labelSmall?.copyWith(
                      color: scheme.onPrimaryContainer,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    required this.icon,
    required this.title,
    required this.value,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String value;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return SizedBox(
      width: 220,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.labelLarge?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                value,
                style: textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BarSection extends StatelessWidget {
  const _BarSection({
    required this.title,
    required this.emptyText,
    required this.rows,
  });

  final String title;
  final String emptyText;
  final List<(String label, int count)> rows;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final maxCount = rows.fold<int>(0, (m, r) => math.max(m, r.$2));

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 16),
            if (rows.isEmpty)
              Text(
                emptyText,
                style: TextStyle(color: scheme.onSurfaceVariant),
              )
            else
              for (final (label, count) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 140,
                        child: Text(
                          label,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodyMedium,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            minHeight: 12,
                            value: maxCount > 0 ? count / maxCount : 0,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 40,
                        child: Text(
                          '$count',
                          textAlign: TextAlign.right,
                          style: textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }
}

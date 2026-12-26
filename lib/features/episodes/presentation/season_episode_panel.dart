import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/app_database.dart';
import '../../../core/l10n/app_language.dart';
import '../../../core/models/title_summary.dart';
import '../../../core/network/tmdb_client.dart';
import '../../../core/network/tmdb_models.dart';
import '../../../core/network/tmdb_providers.dart';
import '../../../core/settings/app_settings_providers.dart';
import '../../library/domain/library_entry.dart';
import '../../library/domain/watch_status.dart';
import '../../library/presentation/library_providers.dart';

enum _EpisodeViewMode { chips, list }

class SeasonEpisodePanel extends ConsumerStatefulWidget {
  const SeasonEpisodePanel({
    super.key,
    required this.itemId,
    required this.summary,
    required this.currentStatus,
  });

  final int itemId;
  final TitleSummary summary;
  final WatchStatus currentStatus;

  @override
  ConsumerState<SeasonEpisodePanel> createState() => _SeasonEpisodePanelState();
}

class _SeasonEpisodePanelState extends ConsumerState<SeasonEpisodePanel> {
  bool _syncing = false;
  String? _error;
  _EpisodeViewMode _viewMode = _EpisodeViewMode.chips;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensureSeasonsLoaded());
  }

  Future<void> _ensureSeasonsLoaded() async {
    final seasons = await ref
        .read(episodeDaoProvider)
        .watchSeasons(widget.itemId)
        .first;
    if (seasons.isEmpty && mounted) {
      await _refreshSeasons();
    }
  }

  Future<void> _refreshSeasons() async {
    setState(() {
      _syncing = true;
      _error = null;
    });
    try {
      await ref
          .read(libraryServiceProvider)
          .refreshSeasons(widget.itemId, widget.summary.tmdbId);
    } catch (e) {
      if (mounted) {
        final lang = ref.read(currentLanguageProvider);
        setState(() => _error = userMessageFor(e, lang));
      }
    } finally {
      if (mounted) {
        setState(() => _syncing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = ref.watch(currentLanguageProvider);
    final dao = ref.watch(episodeDaoProvider);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return StreamBuilder<List<TvSeason>>(
      stream: dao.watchSeasons(widget.itemId),
      builder: (context, seasonSnap) {
        final seasons = seasonSnap.data ?? const [];
        return StreamBuilder<Set<(int, int)>>(
          stream: dao.watchWatched(widget.itemId),
          builder: (context, watchedSnap) {
            final watched = watchedSnap.data ?? const {};
            final totalEpisodes =
                seasons.fold<int>(0, (sum, s) => sum + s.episodeCount);
            (int, int)? lastWatched;
            for (final ep in watched) {
              if (lastWatched == null ||
                  ep.$1 > lastWatched.$1 ||
                  (ep.$1 == lastWatched.$1 && ep.$2 > lastWatched.$2)) {
                lastWatched = ep;
              }
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      lang.pick(
                        'Sezon ve Bölüm Takibi',
                        'Season & Episode Tracker',
                      ),
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (lastWatched != null)
                      Chip(
                        visualDensity: VisualDensity.compact,
                        avatar: const Icon(Icons.bookmark_added, size: 16),
                        label: Text(
                          lang.pick(
                            'Kaldığın yer: S${lastWatched.$1} B${lastWatched.$2}'
                                '${totalEpisodes > 0 ? ' (${watched.length}/$totalEpisodes)' : ''}',
                            'Progress: S${lastWatched.$1} E${lastWatched.$2}'
                                '${totalEpisodes > 0 ? ' (${watched.length}/$totalEpisodes)' : ''}',
                          ),
                        ),
                      ),
                    if (seasons.isNotEmpty)
                      SegmentedButton<_EpisodeViewMode>(
                        showSelectedIcon: false,
                        style: SegmentedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        segments: [
                          ButtonSegment(
                            value: _EpisodeViewMode.chips,
                            icon: const Icon(Icons.grid_view, size: 15),
                            label: Text(lang.pick('Çip', 'Chips')),
                          ),
                          ButtonSegment(
                            value: _EpisodeViewMode.list,
                            icon: const Icon(Icons.view_list, size: 15),
                            label: Text(lang.pick('Liste', 'List')),
                          ),
                        ],
                        selected: {_viewMode},
                        onSelectionChanged: (sel) =>
                            setState(() => _viewMode = sel.first),
                      ),
                    if (seasons.isNotEmpty)
                      TextButton.icon(
                        onPressed: () => dao.markAll(widget.itemId),
                        icon: const Icon(Icons.done_all, size: 18),
                        label: Text(
                          lang.pick('Tümünü izledim', 'Mark all watched'),
                        ),
                      ),
                    IconButton(
                      tooltip: lang.pick(
                        'TMDB\'den sezonları yenile',
                        'Refresh seasons from TMDB',
                      ),
                      onPressed: _syncing ? null : _refreshSeasons,
                      icon: _syncing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh),
                    ),
                  ],
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      _error!,
                      style: TextStyle(color: scheme.error),
                    ),
                  ),
                if (seasons.isEmpty && !_syncing)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      lang.pick(
                        'Sezon bilgisi henüz yüklenmedi. Yenile butonuna basarak TMDB\'den çekebilirsin.',
                        'Season info not loaded yet. Click Refresh to fetch from TMDB.',
                      ),
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  for (final season in seasons)
                    _SeasonTile(
                      tvId: widget.summary.tmdbId,
                      season: season,
                      watched: watched,
                      viewMode: _viewMode,
                      lang: lang,
                      onToggleEpisode: (ep, isWatched) => dao.setEpisode(
                        widget.itemId,
                        (season.seasonNumber, ep),
                        watched: isWatched,
                      ),
                      onMarkUpTo: (ep) => dao.markUpTo(
                        widget.itemId,
                        (season.seasonNumber, ep),
                      ),
                      onToggleSeason: (allWatched) => dao.setSeason(
                        widget.itemId,
                        season.seasonNumber,
                        watched: !allWatched,
                      ),
                    ),
              ],
            );
          },
        );
      },
    );
  }
}

class _SeasonTile extends ConsumerStatefulWidget {
  const _SeasonTile({
    required this.tvId,
    required this.season,
    required this.watched,
    required this.viewMode,
    required this.lang,
    required this.onToggleEpisode,
    required this.onMarkUpTo,
    required this.onToggleSeason,
  });

  final int tvId;
  final TvSeason season;
  final Set<(int, int)> watched;
  final _EpisodeViewMode viewMode;
  final AppLanguage lang;
  final void Function(int episode, bool watched) onToggleEpisode;
  final void Function(int episode) onMarkUpTo;
  final void Function(bool allWatched) onToggleSeason;

  @override
  ConsumerState<_SeasonTile> createState() => _SeasonTileState();
}

class _SeasonTileState extends ConsumerState<_SeasonTile> {
  late bool _expanded = widget.season.seasonNumber == 1;

  static String _formatDate(DateTime d) {
    final day = d.day.toString().padLeft(2, '0');
    final mon = d.month.toString().padLeft(2, '0');
    return '$day.$mon.${d.year}';
  }

  static String _episodeTooltip(
    EpisodeDetail? detail,
    int seasonNumber,
    int episodeNumber,
    AppLanguage lang,
  ) {
    final code = formatEpisodeCode(seasonNumber, episodeNumber);
    if (detail == null) return code;
    final parts = <String>[
      if (detail.name.isNotEmpty) '$code · ${detail.name}' else code,
      if (detail.airDate != null)
        '${_formatDate(detail.airDate!)}${detail.isAired() ? '' : ' (${lang.pick('Yakında', 'Upcoming')})'}',
      if (detail.runtimeMinutes != null)
        lang.pick('${detail.runtimeMinutes} dk', '${detail.runtimeMinutes} min'),
      if (detail.overview.isNotEmpty) '',
      if (detail.overview.isNotEmpty)
        detail.overview.length > 220
            ? '${detail.overview.substring(0, 219)}…'
            : detail.overview,
    ];
    return parts.join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final season = widget.season;
    final sNum = season.seasonNumber;
    final lang = widget.lang;
    var watchedInSeason = 0;
    for (var e = 1; e <= season.episodeCount; e++) {
      if (widget.watched.contains((sNum, e))) watchedInSeason++;
    }
    final allWatched =
        season.episodeCount > 0 && watchedInSeason == season.episodeCount;

    final detailsAsync = _expanded
        ? ref.watch(
            seasonDetailsProvider((tvId: widget.tvId, seasonNumber: sNum)),
          )
        : null;
    final detailsByEp = <int, EpisodeDetail>{
      if (detailsAsync?.value != null)
        for (final ep in detailsAsync!.value!.episodes) ep.episodeNumber: ep,
    };

    return ExpansionTile(
      initiallyExpanded: _expanded,
      onExpansionChanged: (expanded) {
        if (_expanded != expanded) {
          setState(() => _expanded = expanded);
        }
      },
      title: Text(
        season.name.isNotEmpty
            ? season.name
            : lang.pick('Sezon $sNum', 'Season $sNum'),
      ),
      subtitle: Text(
        lang.pick(
          '$watchedInSeason / ${season.episodeCount} bölüm izlendi',
          '$watchedInSeason / ${season.episodeCount} episodes watched',
        ),
      ),
      trailing: TextButton(
        onPressed: () => widget.onToggleSeason(allWatched),
        child: Text(
          allWatched
              ? lang.pick('Sezonu sıfırla', 'Reset season')
              : lang.pick('Sezonu tamamla', 'Complete season'),
        ),
      ),
      childrenPadding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      children: [
        if (widget.viewMode == _EpisodeViewMode.chips) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var ep = 1; ep <= season.episodeCount; ep++)
                  _EpisodeChip(
                    episodeNumber: ep,
                    lang: lang,
                    isWatched: widget.watched.contains((sNum, ep)),
                    isAired: detailsByEp[ep]?.isAired() ?? true,
                    tooltip: _episodeTooltip(detailsByEp[ep], sNum, ep, lang),
                    onTap: () => widget.onToggleEpisode(
                      ep,
                      !widget.watched.contains((sNum, ep)),
                    ),
                    onLongPress: () => widget.onMarkUpTo(ep),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              lang.pick(
                'İpucu: Bölüm adı/özeti için üzerine gel; basılı tutarak (veya sağ tık) o bölüme kadar tümünü izlendi işaretle.',
                'Tip: Hover for episode title/overview; long-press (or right-click) to mark all episodes up to that point as watched.',
              ),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ),
        ] else ...[
          if (detailsAsync != null && detailsAsync.isLoading)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          for (var ep = 1; ep <= season.episodeCount; ep++)
            _EpisodeListRow(
              seasonNumber: sNum,
              episodeNumber: ep,
              detail: detailsByEp[ep],
              isWatched: widget.watched.contains((sNum, ep)),
              lang: lang,
              onToggle: (val) => widget.onToggleEpisode(ep, val),
              onMarkUpTo: () => widget.onMarkUpTo(ep),
            ),
        ],
      ],
    );
  }
}

class _EpisodeChip extends StatelessWidget {
  const _EpisodeChip({
    required this.episodeNumber,
    required this.lang,
    required this.isWatched,
    required this.isAired,
    required this.tooltip,
    required this.onTap,
    required this.onLongPress,
  });

  final int episodeNumber;
  final AppLanguage lang;
  final bool isWatched;
  final bool isAired;
  final String tooltip;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final prefix = lang.pick('B', 'E');
    final chip = GestureDetector(
      onSecondaryTap: onLongPress,
      child: Opacity(
        opacity: isAired || isWatched ? 1.0 : 0.62,
        child: FilterChip(
          visualDensity: VisualDensity.compact,
          avatar: !isAired && !isWatched
              ? const Icon(Icons.schedule, size: 14)
              : null,
          label: Text('$prefix$episodeNumber'),
          selected: isWatched,
          onSelected: (_) => onTap(),
        ),
      ),
    );
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 250),
      child: chip,
    );
  }
}

class _EpisodeListRow extends StatelessWidget {
  const _EpisodeListRow({
    required this.seasonNumber,
    required this.episodeNumber,
    required this.detail,
    required this.isWatched,
    required this.lang,
    required this.onToggle,
    required this.onMarkUpTo,
  });

  final int seasonNumber;
  final int episodeNumber;
  final EpisodeDetail? detail;
  final bool isWatched;
  final AppLanguage lang;
  final ValueChanged<bool> onToggle;
  final VoidCallback onMarkUpTo;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final code = formatEpisodeCode(seasonNumber, episodeNumber);
    final aired = detail?.isAired() ?? true;
    final airDate = detail?.airDate;
    final dateText = airDate != null
        ? '${airDate.day.toString().padLeft(2, '0')}.'
            '${airDate.month.toString().padLeft(2, '0')}.${airDate.year}'
        : null;
    final runtime = detail?.runtimeMinutes;
    final metaParts = <String>[
      ?dateText,
      if (runtime != null) lang.pick('$runtime dk', '$runtime min'),
    ];

    return GestureDetector(
      onSecondaryTap: onMarkUpTo,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: isWatched
              ? scheme.primaryContainer.withValues(alpha: 0.28)
              : scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: scheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Checkbox(
              value: isWatched,
              visualDensity: VisualDensity.compact,
              onChanged: (val) => onToggle(val ?? !isWatched),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          detail != null && detail!.name.isNotEmpty
                              ? '$code · ${detail!.name}'
                              : code,
                          style: textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (!aired)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.tertiaryContainer,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              lang.pick('Yakında', 'Upcoming'),
                              style: textTheme.labelSmall?.copyWith(
                                color: scheme.onTertiaryContainer,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (metaParts.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        metaParts.join(' · '),
                        style: textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (detail != null && detail!.overview.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        detail!.overview,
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
            ),
            IconButton(
              tooltip: lang.pick(
                'Buraya kadar izledim',
                'Mark up to here watched',
              ),
              visualDensity: VisualDensity.compact,
              onPressed: onMarkUpTo,
              icon: const Icon(Icons.playlist_add_check, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/app_language.dart';
import '../../../core/models/media_type.dart';
import '../../../core/network/tmdb_client.dart';
import '../../../core/network/tmdb_models.dart';
import '../../../core/network/tmdb_providers.dart';
import '../../../core/widgets/cached_tmdb_image.dart';
import '../data/imdb_import_service.dart';
import '../domain/unmatched_import_entry.dart';

Future<void> showImportResultWithManualMatchDialog(
  BuildContext context, {
  required AppLanguage lang,
  required String titleTr,
  required String titleEn,
  required String summary,
  required List<UnmatchedImportEntry> unmatchedEntries,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _ImportResultWithManualMatchDialog(
      lang: lang,
      titleTr: titleTr,
      titleEn: titleEn,
      summary: summary,
      unmatchedEntries: unmatchedEntries,
    ),
  );
}

class _ImportResultWithManualMatchDialog extends ConsumerStatefulWidget {
  const _ImportResultWithManualMatchDialog({
    required this.lang,
    required this.titleTr,
    required this.titleEn,
    required this.summary,
    required this.unmatchedEntries,
  });

  final AppLanguage lang;
  final String titleTr;
  final String titleEn;
  final String summary;
  final List<UnmatchedImportEntry> unmatchedEntries;

  @override
  ConsumerState<_ImportResultWithManualMatchDialog> createState() =>
      _ImportResultWithManualMatchDialogState();
}

class _ImportResultWithManualMatchDialogState
    extends ConsumerState<_ImportResultWithManualMatchDialog> {
  final Set<int> _resolvedIndexes = {};

  Future<void> _openManualSearch(
    int index,
    UnmatchedImportEntry entry,
  ) async {
    final matched = await showDialog<TmdbSearchItem>(
      context: context,
      builder: (_) => _ManualSearchDialog(
        entry: entry,
        lang: widget.lang,
      ),
    );
    if (matched == null || !mounted) return;

    final genreMap = ref.read(genreNamesProvider).value ??
        const <MediaType, Map<int, String>>{};
    await ref
        .read(imdbImportServiceProvider)
        .saveManualMatch(entry, matched, genreMap: genreMap);

    if (!mounted) return;
    setState(() => _resolvedIndexes.add(index));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 2),
          content: Text(
            widget.lang.pick(
              '"${matched.title}" eşleştirildi ve kaydedildi.',
              '"${matched.title}" matched and saved.',
            ),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final lang = widget.lang;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final remaining = widget.unmatchedEntries.length - _resolvedIndexes.length;

    return AlertDialog(
      title: Text(lang.pick(widget.titleTr, widget.titleEn)),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.summary),
            const SizedBox(height: 12),
            Text(
              lang.pick(
                'TMDB\'de eşleşmeyen başlıklar ($remaining kaldı):',
                'Unmatched titles on TMDB ($remaining remaining):',
              ),
              style: textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            Flexible(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: widget.unmatchedEntries.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final entry = widget.unmatchedEntries[index];
                    final resolved = _resolvedIndexes.contains(index);
                    final metaParts = <String>[
                      if (entry.userRating != null) '★ ${entry.userRating}/10',
                      if (entry.imdbId != null) entry.imdbId!,
                    ];
                    return ListTile(
                      dense: true,
                      title: Text(
                        entry.displayLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          decoration:
                              resolved ? TextDecoration.lineThrough : null,
                        ),
                      ),
                      subtitle: metaParts.isNotEmpty
                          ? Text(
                              metaParts.join(' · '),
                              style: textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            )
                          : null,
                      trailing: resolved
                          ? Icon(
                              Icons.check_circle,
                              color: Colors.green.shade600,
                              size: 20,
                            )
                          : TextButton.icon(
                              onPressed: () => _openManualSearch(index, entry),
                              icon: const Icon(Icons.search, size: 16),
                              label: Text(
                                lang.pick('Elle Eşleştir', 'Match Manually'),
                              ),
                            ),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(lang.pick('Tamam', 'OK')),
        ),
      ],
    );
  }
}

class _ManualSearchDialog extends ConsumerStatefulWidget {
  const _ManualSearchDialog({
    required this.entry,
    required this.lang,
  });

  final UnmatchedImportEntry entry;
  final AppLanguage lang;

  @override
  ConsumerState<_ManualSearchDialog> createState() =>
      _ManualSearchDialogState();
}

class _ManualSearchDialogState extends ConsumerState<_ManualSearchDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.entry.title);
  List<TmdbSearchItem> _results = const [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _search());
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final query = _controller.text.trim();
    if (query.isEmpty) return;
    final client = ref.read(tmdbClientProvider);
    if (client == null) return;

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await client.searchMulti(query);
      if (!mounted) return;
      setState(() {
        _results = page.results;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userMessageFor(e, widget.lang);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final lang = widget.lang;
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return AlertDialog(
      title: Text(
        lang.pick(
          'Elle Eşleştir: ${widget.entry.displayLabel}',
          'Match Manually: ${widget.entry.displayLabel}',
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    autofocus: true,
                    onSubmitted: (_) => _search(),
                    decoration: InputDecoration(
                      isDense: true,
                      prefixIcon: const Icon(Icons.search, size: 18),
                      hintText: lang.pick('TMDB\'de ara...', 'Search TMDB...'),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  onPressed: _loading ? null : _search,
                  child: Text(lang.pick('Ara', 'Search')),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (_loading) const LinearProgressIndicator(minHeight: 2),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!, style: TextStyle(color: scheme.error)),
              ),
            const SizedBox(height: 6),
            Expanded(
              child: !_loading && _results.isEmpty
                  ? Center(
                      child: Text(
                        lang.pick('Sonuç bulunamadı.', 'No results found.'),
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    )
                  : ListView.separated(
                      itemCount: _results.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = _results[index];
                        final meta = [
                          item.mediaType.labelFor(lang),
                          if (item.year != null) '${item.year}',
                          if (item.voteAverage != null)
                            '★ ${item.voteAverage!.toStringAsFixed(1)}',
                        ].join(' · ');
                        return ListTile(
                          leading: ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: SizedBox(
                              width: 34,
                              height: 50,
                              child: CachedTmdbImage(
                                imagePath: item.posterPath,
                                size: 'w92',
                                cacheWidth: 80,
                                placeholderIcon: Icons.movie,
                                placeholderIconSize: 18,
                              ),
                            ),
                          ),
                          title: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(meta),
                          trailing: FilledButton.tonal(
                            onPressed: () => Navigator.of(context).pop(item),
                            child: Text(lang.pick('Seç', 'Select')),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(lang.pick('Kapat', 'Close')),
        ),
      ],
    );
  }
}

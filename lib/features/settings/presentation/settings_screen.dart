import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/database/settings_dao.dart';
import '../../../core/l10n/app_language.dart';
import '../../../core/network/tmdb_client.dart';
import '../../../core/settings/app_settings_providers.dart';
import '../../../core/widgets/cached_tmdb_image.dart';
import '../../backup/data/backup_codec.dart';
import '../../backup/data/backup_service.dart';
import '../../backup/data/imdb_codec.dart';
import '../../backup/data/imdb_import_service.dart';
import '../../backup/data/letterboxd_codec.dart';
import '../../backup/data/letterboxd_import_service.dart';
import '../../backup/presentation/manual_match_dialog.dart';
import '../../backup/data/zip_archive_reader.dart';
import '../../library/data/metadata_refresh_service.dart';
import '../../library/presentation/library_providers.dart';

const String kTmdbAttributionText =
    'This product uses the TMDB API but is not endorsed or certified by TMDB.';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final TextEditingController _keyController = TextEditingController();
  bool _obscure = true;
  bool _testing = false;
  bool _importingLetterboxd = false;
  bool _importingImdb = false;
  bool _refreshingMetadata = false;
  bool _clearingCache = false;
  bool _initializedFromStore = false;
  String? _keyFeedback;
  bool _keyFeedbackIsError = false;
  ({int fileCount, int totalBytes})? _cacheStats;

  @override
  void initState() {
    super.initState();
    _loadCacheStats();
  }

  Future<void> _loadCacheStats() async {
    final stats = await TmdbImageCache.getCacheStats();
    if (mounted) {
      setState(() => _cacheStats = stats);
    }
  }

  Future<void> _clearImageCache(AppLanguage lang) async {
    if (_clearingCache) return;
    setState(() => _clearingCache = true);
    try {
      final deleted = await TmdbImageCache.clearCache();
      await _loadCacheStats();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                '$deleted önbellek görseli temizlendi.',
                '$deleted cached images cleared.',
              ),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _clearingCache = false);
    }
  }

  Future<void> _refreshLibraryMetadata(AppLanguage lang) async {
    if (_refreshingMetadata) return;
    if (!ref.read(apiKeyProvider).hasKey) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            lang.pick(
              'Kütüphane meta verilerini yenilemek için önce geçerli bir TMDB API anahtarı kaydedin.',
              'Please save a valid TMDB API key first to refresh library metadata.',
            ),
          ),
        ),
      );
      return;
    }

    setState(() => _refreshingMetadata = true);
    final cancelToken = CancelToken();
    final progressNotifier = ValueNotifier<_LetterboxdProgressState>(
      const _LetterboxdProgressState(processed: 0, total: 0, currentTitle: ''),
    );
    BuildContext? dialogContext;
    var dialogShown = false;

    try {
      dialogShown = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          dialogContext = ctx;
          return _LetterboxdProgressDialog(
            lang: lang,
            titleTr: 'Meta Veriler Yenileniyor',
            titleEn: 'Refreshing Metadata',
            subtitleTr: 'Kütüphane kayıtları TMDB\'den güncelleniyor...',
            subtitleEn: 'Updating library entries from TMDB...',
            progress: progressNotifier,
            onCancel: () {
              if (!cancelToken.isCancelled) cancelToken.cancel();
            },
          );
        },
      );

      final result =
          await ref.read(metadataRefreshServiceProvider).refreshAll(
                cancelToken: cancelToken,
                onProgress: (processed, total, title) {
                  progressNotifier.value = _LetterboxdProgressState(
                    processed: processed,
                    total: total,
                    currentTitle: title,
                  );
                },
              );

      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }

      if (mounted) {
        final failedSuffix = result.failed > 0
            ? lang.pick(
                ' (${result.failed} başarısız)',
                ' (${result.failed} failed)',
              )
            : '';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              result.total == 0
                  ? lang.pick(
                      'Yenilenecek kayıt bulunamadı.',
                      'No library entries to refresh.',
                    )
                  : lang.pick(
                      '${result.updated}/${result.total} kayıt güncellendi$failedSuffix.',
                      '${result.updated}/${result.total} entries updated$failedSuffix.',
                    ),
            ),
          ),
        );
      }
    } on TmdbException catch (e) {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.userMessageForLang(lang))),
        );
      }
    } finally {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
      }
      progressNotifier.dispose();
      if (mounted) setState(() => _refreshingMetadata = false);
    }
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  void dispose() {
    _keyController.dispose();
    super.dispose();
  }

  Future<void> _saveKey(AppLanguage lang) async {
    final trimmed = _keyController.text.trim();
    if (trimmed.isNotEmpty && !TmdbClient.isPlausibleKey(trimmed)) {
      setState(() {
        _keyFeedback = lang.pick(
          'Anahtar formatı geçersiz görünüyor.',
          'Key format looks invalid.',
        );
        _keyFeedbackIsError = true;
      });
      return;
    }
    await ref.read(storedApiKeyProvider.notifier).saveKey(
          trimmed.isEmpty ? null : trimmed,
        );
    if (!mounted) return;
    setState(() {
      _keyFeedback = trimmed.isEmpty
          ? lang.pick('Kayıtlı anahtar silindi.', 'Saved key deleted.')
          : lang.pick('Anahtar kaydedildi.', 'Key saved.');
      _keyFeedbackIsError = false;
    });
  }

  Future<void> _testAndSaveKey(AppLanguage lang) async {
    final trimmed = _keyController.text.trim();
    if (!TmdbClient.isPlausibleKey(trimmed)) {
      setState(() {
        _keyFeedback = lang.pick(
          'Lütfen geçerli bir TMDB API anahtarı girin.',
          'Please enter a valid TMDB API key.',
        );
        _keyFeedbackIsError = true;
      });
      return;
    }

    setState(() {
      _testing = true;
      _keyFeedback = null;
    });

    final client = TmdbClient(trimmed, language: lang.tmdbLocale);
    try {
      await client.validateKey();
      await ref.read(storedApiKeyProvider.notifier).saveKey(trimmed);
      if (mounted) {
        setState(() {
          _keyFeedback = lang.pick(
            'Anahtar doğrulandı ve kaydedildi.',
            'Key verified and saved.',
          );
          _keyFeedbackIsError = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _keyFeedback = userMessageFor(e, lang);
          _keyFeedbackIsError = true;
        });
      }
    } finally {
      client.close();
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _exportBackup(AppLanguage lang) async {
    final location = await getSaveLocation(
      suggestedName: 'cinelog_backup.json',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'JSON', extensions: ['json']),
      ],
    );
    if (location == null || !mounted) return;
    try {
      final count =
          await ref.read(backupServiceProvider).exportToFile(location.path);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                '$count kayıt dışa aktarıldı.',
                '$count entries exported.',
              ),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                'Dışa aktarma başarısız: $e',
                'Export failed: $e',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _importBackup(AppLanguage lang) async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'JSON', extensions: ['json']),
      ],
    );
    if (file == null || !mounted) return;

    final lowerSelectedName = file.name.toLowerCase();
    if (lowerSelectedName.endsWith('.zip') ||
        lowerSelectedName.endsWith('.csv')) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            lang.pick(
              'Letterboxd veya IMDb dosyaları için alt kısımdaki ilgili içe aktarma butonlarını kullanın.',
              'For Letterboxd or IMDb files, please use the dedicated import buttons below.',
            ),
          ),
        ),
      );
      return;
    }

    try {
      final length = await file.length();
      if (length > kMaxBackupBytes) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                lang.pick(
                  'Yedek dosyası çok büyük (>20 MB).',
                  'Backup file is too large (>20 MB).',
                ),
              ),
            ),
          );
        }
        return;
      }
      final bytes = await file.readAsBytes();
      final content = utf8.decode(bytes);

      var overwriteExisting = true;
      final currentEntries =
          ref.read(libraryEntriesProvider).value ?? const [];
      if (currentEntries.isNotEmpty && mounted) {
        final chosenMode = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(
              lang.pick('JSON İçe Aktarma Modu', 'JSON Import Mode'),
            ),
            content: Text(
              lang.pick(
                'Kütüphanende zaten kayıtlı olan yapımlar için nasıl devam edilsin?',
                'How should entries already present in your library be handled?',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(lang.pick('Vazgeç', 'Cancel')),
              ),
              OutlinedButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(
                  lang.pick(
                    'Üzerine Yaz',
                    'Overwrite Existing',
                  ),
                ),
              ),
              FilledButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(
                  lang.pick(
                    'Birleştir (Mevcutları Koru)',
                    'Merge (Keep Existing)',
                  ),
                ),
              ),
            ],
          ),
        );
        if (chosenMode == null || !mounted) return;
        overwriteExisting = chosenMode;
      }

      final result = await ref.read(backupServiceProvider).importJson(
            content,
            overwriteExisting: overwriteExisting,
          );
      if (mounted) {
        final skipped = result.errors.isEmpty
            ? ''
            : lang.pick(
                ' (${result.errors.length} hatalı kayıt atlandı)',
                ' (${result.errors.length} invalid entries skipped)',
              );
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                '${result.inserted} yeni eklendi, ${result.updated} güncellendi$skipped.',
                '${result.inserted} added, ${result.updated} updated$skipped.',
              ),
            ),
          ),
        );
      }
    } on BackupFormatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.messageFor(lang))),
        );
      }
    } on FormatException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                'Dosya UTF-8 metin olarak okunamadı.',
                'File could not be read as UTF-8 text.',
              ),
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                'İçe aktarma başarısız: $e',
                'Import failed: $e',
              ),
            ),
          ),
        );
      }
    }
  }

  Future<void> _importLetterboxd(AppLanguage lang) async {
    if (_importingLetterboxd) return;

    if (!ref.read(apiKeyProvider).hasKey) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            lang.pick(
              'Letterboxd verilerini afiş ve detaylarıyla eşleştirmek için önce yukarıdan geçerli bir TMDB API anahtarı kaydedin.',
              'Please save a valid TMDB API key above first to match Letterboxd entries with posters and details.',
            ),
          ),
        ),
      );
      return;
    }

    final selectedFiles = await openFiles(
      acceptedTypeGroups: [
        XTypeGroup(
          label: lang.pick(
            'Letterboxd Verisi (.zip, .csv)',
            'Letterboxd Data (.zip, .csv)',
          ),
          extensions: const ['zip', 'csv'],
        ),
      ],
    );
    if (selectedFiles.isEmpty || !mounted) return;

    final zipFiles = selectedFiles
        .where((f) => f.name.toLowerCase().endsWith('.zip'))
        .toList();
    if (zipFiles.isNotEmpty && selectedFiles.length > 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            lang.pick(
              'Lütfen tek bir Letterboxd .zip arşivi veya birden fazla .csv dosyası seçin.',
              'Please select either a single Letterboxd .zip archive or one or more .csv files.',
            ),
          ),
        ),
      );
      return;
    }

    setState(() => _importingLetterboxd = true);
    final cancelToken = CancelToken();
    final progressNotifier = ValueNotifier<_LetterboxdProgressState>(
      const _LetterboxdProgressState(processed: 0, total: 0, currentTitle: ''),
    );
    BuildContext? dialogContext;
    var dialogShown = false;

    try {
      // Pre-validate sizes before opening the progress dialog.
      if (zipFiles.length == 1) {
        final len = await zipFiles.single.length();
        if (len > kMaxZipArchiveBytes) {
          throw const LetterboxdFormatException(
            'ZIP arşivi çok büyük (en fazla 50 MB).',
            'ZIP archive is too large (max 50 MB).',
          );
        }
      } else {
        for (final f in selectedFiles) {
          final len = await f.length();
          if (len > kMaxLetterboxdCsvBytes) {
            throw const LetterboxdFormatException(
              'CSV dosyası çok büyük (en fazla 20 MB).',
              'CSV file is too large (max 20 MB).',
            );
          }
        }
      }

      if (!mounted) return;
      dialogShown = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          dialogContext = ctx;
          return _LetterboxdProgressDialog(
            lang: lang,
            progress: progressNotifier,
            onCancel: () {
              if (!cancelToken.isCancelled) {
                cancelToken.cancel();
              }
            },
          );
        },
      );

      final service = ref.read(letterboxdImportServiceProvider);
      void onProgress(int processed, int total, String title) {
        progressNotifier.value = _LetterboxdProgressState(
          processed: processed,
          total: total,
          currentTitle: title,
        );
      }

      final LetterboxdImportResult result;
      if (zipFiles.length == 1) {
        final bytes = await zipFiles.single.readAsBytes();
        result = await service.importZipBytes(
          bytes,
          cancelToken: cancelToken,
          onProgress: onProgress,
        );
      } else {
        final csvInputs = <({String fileName, String content})>[];
        for (final f in selectedFiles) {
          final bytes = await f.readAsBytes();
          csvInputs.add((fileName: f.name, content: utf8.decode(bytes)));
        }
        result = await service.importCsvFiles(
          csvInputs,
          cancelToken: cancelToken,
          onProgress: onProgress,
        );
      }

      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }

      if (!mounted) return;
      await _presentLetterboxdResult(lang, result);
    } on LetterboxdFormatException catch (e) {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.messageFor(lang))),
        );
      }
    } on TmdbException catch (e) {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.userMessageForLang(lang))),
        );
      }
    } on FormatException {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                'CSV dosyası UTF-8 metin olarak okunamadı.',
                'CSV file could not be read as UTF-8 text.',
              ),
            ),
          ),
        );
      }
    } catch (e) {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                'Letterboxd içe aktarma başarısız: $e',
                'Letterboxd import failed: $e',
              ),
            ),
          ),
        );
      }
    } finally {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
      }
      progressNotifier.dispose();
      if (mounted) {
        setState(() => _importingLetterboxd = false);
      }
    }
  }

  Future<void> _presentLetterboxdResult(
    AppLanguage lang,
    LetterboxdImportResult result,
  ) async {
    final unchangedSuffix = result.unchanged > 0
        ? lang.pick(
            ', ${result.unchanged} kayıt zaten güncel',
            ', ${result.unchanged} already up to date',
          )
        : '';
    final summary = lang.pick(
      '${result.inserted} yeni eklendi, ${result.updated} güncellendi$unchangedSuffix.',
      '${result.inserted} added, ${result.updated} updated$unchangedSuffix.',
    );

    if (result.unmatchedEntries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(summary)),
      );
      return;
    }

    await showImportResultWithManualMatchDialog(
      context,
      lang: lang,
      titleTr: 'Letterboxd İçe Aktarma Tamamlandı',
      titleEn: 'Letterboxd Import Completed',
      summary: summary,
      unmatchedEntries: result.unmatchedEntries,
    );
  }

  Future<void> _importImdb(AppLanguage lang) async {
    if (_importingImdb) return;

    if (!ref.read(apiKeyProvider).hasKey) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            lang.pick(
              'IMDb verilerini eşleştirmek için önce yukarıdan geçerli bir TMDB API anahtarı kaydedin.',
              'Please save a valid TMDB API key above first to match IMDb entries.',
            ),
          ),
        ),
      );
      return;
    }

    final selectedFiles = await openFiles(
      acceptedTypeGroups: [
        XTypeGroup(
          label: lang.pick('IMDb Verisi (.csv)', 'IMDb Data (.csv)'),
          extensions: const ['csv'],
        ),
      ],
    );
    if (selectedFiles.isEmpty || !mounted) return;

    setState(() => _importingImdb = true);
    final cancelToken = CancelToken();
    final progressNotifier = ValueNotifier<_LetterboxdProgressState>(
      const _LetterboxdProgressState(processed: 0, total: 0, currentTitle: ''),
    );
    BuildContext? dialogContext;
    var dialogShown = false;

    try {
      for (final f in selectedFiles) {
        final len = await f.length();
        if (len > kMaxLetterboxdCsvBytes) {
          throw const ImdbFormatException(
            'CSV dosyası çok büyük (en fazla 20 MB).',
            'CSV file is too large (max 20 MB).',
          );
        }
      }

      if (!mounted) return;
      dialogShown = true;
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) {
          dialogContext = ctx;
          return _LetterboxdProgressDialog(
            lang: lang,
            progress: progressNotifier,
            titleTr: 'IMDb İçe Aktarılıyor',
            titleEn: 'Importing from IMDb',
            onCancel: () {
              if (!cancelToken.isCancelled) {
                cancelToken.cancel();
              }
            },
          );
        },
      );

      final csvInputs = <({String fileName, String content})>[];
      for (final f in selectedFiles) {
        final bytes = await f.readAsBytes();
        csvInputs.add((fileName: f.name, content: utf8.decode(bytes)));
      }

      final result = await ref.read(imdbImportServiceProvider).importCsvFiles(
            csvInputs,
            cancelToken: cancelToken,
            onProgress: (processed, total, title) {
              progressNotifier.value = _LetterboxdProgressState(
                processed: processed,
                total: total,
                currentTitle: title,
              );
            },
          );

      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }

      if (!mounted) return;
      final unchangedSuffix = result.unchanged > 0
          ? lang.pick(
              ', ${result.unchanged} kayıt zaten güncel',
              ', ${result.unchanged} already up to date',
            )
          : '';
      final summary = lang.pick(
        '${result.inserted} yeni eklendi, ${result.updated} güncellendi$unchangedSuffix.',
        '${result.inserted} added, ${result.updated} updated$unchangedSuffix.',
      );

      if (result.unmatchedEntries.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(summary)),
        );
      } else {
        await showImportResultWithManualMatchDialog(
          context,
          lang: lang,
          titleTr: 'IMDb İçe Aktarma Tamamlandı',
          titleEn: 'IMDb Import Completed',
          summary: summary,
          unmatchedEntries: result.unmatchedEntries,
        );
      }
    } on ImdbFormatException catch (e) {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.messageFor(lang))),
        );
      }
    } on TmdbException catch (e) {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.userMessageForLang(lang))),
        );
      }
    } on FormatException {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                'CSV dosyası UTF-8 metin olarak okunamadı.',
                'CSV file could not be read as UTF-8 text.',
              ),
            ),
          ),
        );
      }
    } catch (e) {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
        dialogShown = false;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              lang.pick(
                'IMDb içe aktarma başarısız: $e',
                'IMDb import failed: $e',
              ),
            ),
          ),
        );
      }
    } finally {
      if (dialogShown && dialogContext != null && dialogContext!.mounted) {
        Navigator.of(dialogContext!).pop();
      }
      progressNotifier.dispose();
      if (mounted) {
        setState(() => _importingImdb = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final storedKeyAsync = ref.watch(storedApiKeyProvider);
    final apiKeyState = ref.watch(apiKeyProvider);
    final themeMode = ref.watch(themeModeProvider).value ?? ThemeMode.system;
    final watchRegion = ref.watch(currentWatchRegionProvider);
    final subscribedProviders =
        ref.watch(subscribedProvidersProvider).value ?? const <int>{};
    final lang = ref.watch(currentLanguageProvider);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    if (!_initializedFromStore && storedKeyAsync.hasValue) {
      _initializedFromStore = true;
      _keyController.text = storedKeyAsync.value ?? '';
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lang.pick('TMDB API Anahtarı', 'TMDB API Key'),
                        style: textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        lang.pick(
                          'Anahtar yalnızca işletim sisteminin güvenli anahtar kasasında (DPAPI/Keychain) saklanır; SQLite, JSON yedekleri ve loglara dahil edilmez.',
                          'Your key is stored only in the OS secure key store (DPAPI/Keychain); it is never included in SQLite, JSON backups, or logs.',
                        ),
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (apiKeyState.source == ApiKeySource.environment) ...[
                        const SizedBox(height: 8),
                        Text(
                          lang.pick(
                            'Şu anda --dart-define ile verilen geliştirici anahtarı kullanılıyor.',
                            'Currently using the developer key provided via --dart-define.',
                          ),
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.primary,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      TextField(
                        controller: _keyController,
                        obscureText: _obscure,
                        decoration: InputDecoration(
                          labelText: lang.pick(
                            'TMDB API Anahtarı (v3 veya v4 Okuma Jetonu)',
                            'TMDB API Key (v3 or v4 Read Access Token)',
                          ),
                          suffixIcon: IconButton(
                            tooltip: _obscure
                                ? lang.pick('Göster', 'Show')
                                : lang.pick('Gizle', 'Hide'),
                            onPressed: () =>
                                setState(() => _obscure = !_obscure),
                            icon: Icon(
                              _obscure
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                      ),
                      if (_keyFeedback != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          _keyFeedback!,
                          style: TextStyle(
                            color: _keyFeedbackIsError
                                ? scheme.error
                                : scheme.primary,
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          FilledButton.icon(
                            onPressed:
                                _testing ? null : () => _testAndSaveKey(lang),
                            icon: _testing
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(Icons.verified_outlined),
                            label: Text(
                              lang.pick(
                                'Doğrula ve Kaydet',
                                'Verify & Save',
                              ),
                            ),
                          ),
                          OutlinedButton(
                            onPressed: _testing ? null : () => _saveKey(lang),
                            child: Text(
                              lang.pick(
                                'Doğrulamadan Kaydet',
                                'Save Without Verifying',
                              ),
                            ),
                          ),
                          if ((storedKeyAsync.value ?? '').isNotEmpty)
                            TextButton(
                              onPressed: _testing
                                  ? null
                                  : () {
                                      _keyController.clear();
                                      _saveKey(lang);
                                    },
                              child: Text(
                                lang.pick('Anahtarı Sil', 'Delete Key'),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lang.pick('Dil ve Görünüm', 'Language & Appearance'),
                        style: textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        lang.pick('Uygulama Dili', 'App Language'),
                        style: textTheme.labelLarge?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<AppLanguage>(
                        segments: [
                          for (final item in AppLanguage.values)
                            ButtonSegment<AppLanguage>(
                              value: item,
                              icon: const Icon(Icons.language_outlined),
                              label: Text(item.displayName),
                            ),
                        ],
                        selected: {lang},
                        onSelectionChanged: (selection) {
                          ref.read(settingsDaoProvider).write(
                                SettingKeys.language,
                                selection.first.name,
                              );
                        },
                      ),
                      const SizedBox(height: 18),
                      Text(
                        lang.pick('Tema', 'Theme'),
                        style: textTheme.labelLarge?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      SegmentedButton<ThemeMode>(
                        segments: [
                          ButtonSegment(
                            value: ThemeMode.system,
                            icon: const Icon(Icons.brightness_auto_outlined),
                            label: Text(lang.pick('Sistem', 'System')),
                          ),
                          ButtonSegment(
                            value: ThemeMode.light,
                            icon: const Icon(Icons.light_mode_outlined),
                            label: Text(lang.pick('Açık', 'Light')),
                          ),
                          ButtonSegment(
                            value: ThemeMode.dark,
                            icon: const Icon(Icons.dark_mode_outlined),
                            label: Text(lang.pick('Koyu', 'Dark')),
                          ),
                        ],
                        selected: {themeMode},
                        onSelectionChanged: (selection) {
                          ref.read(settingsDaoProvider).write(
                                SettingKeys.themeMode,
                                selection.first.name,
                              );
                        },
                      ),
                      const SizedBox(height: 18),
                      Text(
                        lang.pick(
                          'İzleme Bölgesi (Platformlar)',
                          'Watch Region (Providers)',
                        ),
                        style: textTheme.labelLarge?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        initialValue: watchRegion,
                        decoration: const InputDecoration(
                          isDense: true,
                          prefixIcon: Icon(Icons.public_outlined),
                        ),
                        items: [
                          for (final region in kWatchRegions)
                            DropdownMenuItem<String>(
                              value: region.code,
                              child: Text(
                                lang.pick(region.labelTr, region.labelEn),
                              ),
                            ),
                        ],
                        onChanged: (value) {
                          if (value == null) return;
                          ref.read(settingsDaoProvider).write(
                                SettingKeys.watchRegion,
                                value,
                              );
                        },
                      ),
                      const SizedBox(height: 18),
                      Text(
                        lang.pick(
                          'Aboneliklerim (Keşfet Filtresi)',
                          'My Subscriptions (Discover Filter)',
                        ),
                        style: textTheme.labelLarge?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final provider in kStreamingProviders)
                            FilterChip(
                              label: Text(provider.name),
                              selected: subscribedProviders.contains(provider.id),
                              onSelected: (selected) {
                                final next = Set<int>.from(subscribedProviders);
                                if (selected) {
                                  next.add(provider.id);
                                } else {
                                  next.remove(provider.id);
                                }
                                ref.read(settingsDaoProvider).write(
                                      SettingKeys.subscribedProviders,
                                      serializeSubscribedProviderIds(next),
                                    );
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lang.pick(
                          'Önbellek ve Meta Veriler',
                          'Cache & Metadata',
                        ),
                        style: textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _cacheStats == null
                            ? lang.pick(
                                'Afiş önbelleği hesaplanıyor...',
                                'Calculating image cache size...',
                              )
                            : lang.pick(
                                'Yerel görsel önbelleği: ${_cacheStats!.fileCount} dosya · ${_formatBytes(_cacheStats!.totalBytes)}',
                                'Local image cache: ${_cacheStats!.fileCount} files · ${_formatBytes(_cacheStats!.totalBytes)}',
                              ),
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: _clearingCache
                                ? null
                                : () => _clearImageCache(lang),
                            icon: const Icon(Icons.cleaning_services_outlined),
                            label: Text(
                              lang.pick(
                                'Görsel Önbelleğini Temizle',
                                'Clear Image Cache',
                              ),
                            ),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: _refreshingMetadata
                                ? null
                                : () => _refreshLibraryMetadata(lang),
                            icon: const Icon(Icons.sync_outlined),
                            label: Text(
                              lang.pick(
                                'Kütüphane Meta Verilerini Yenile',
                                'Refresh Library Metadata',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lang.pick(
                          'Yedekleme ve Veri Aktarımı',
                          'Backup & Data Transfer',
                        ),
                        style: textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        lang.pick(
                          'Kütüphaneni, puanlarını, notlarını ve bölüm ilerlemeni JSON dosyası olarak dışa veya içe aktarabilirsin.',
                          'Export or import your library, ratings, notes, and episode progress as a JSON file.',
                        ),
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () => _exportBackup(lang),
                            icon: const Icon(Icons.upload_file_outlined),
                            label: Text(
                              lang.pick('JSON Dışa Aktar', 'Export JSON'),
                            ),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: () => _importBackup(lang),
                            icon: const Icon(Icons.download_outlined),
                            label: Text(
                              lang.pick('JSON İçe Aktar', 'Import JSON'),
                            ),
                          ),
                        ],
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Divider(height: 1),
                      ),
                      Text(
                        lang.pick(
                          'Letterboxd & IMDb\'den İçe Aktar',
                          'Import from Letterboxd & IMDb',
                        ),
                        style: textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        lang.pick(
                          'Letterboxd "Export Your Data" ile indirdiğin .zip arşivini veya çıkardığın CSV dosyalarını (watched, watchlist, ratings, diary, reviews) seçerek filmlerini, puanlarını, yorumlarını ve favorilerini aktarabilirsin.',
                          'Select the .zip archive downloaded from Letterboxd "Export Your Data" or extracted CSV files (watched, watchlist, ratings, diary, reviews) to import your films, ratings, reviews, and favorites.',
                        ),
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: _importingLetterboxd || _importingImdb
                                ? null
                                : () => _importLetterboxd(lang),
                            icon: const Icon(Icons.movie_filter_outlined),
                            label: Text(
                              lang.pick(
                                'Letterboxd (.zip / .csv) İçe Aktar',
                                'Import Letterboxd (.zip / .csv)',
                              ),
                            ),
                          ),
                          FilledButton.tonalIcon(
                            onPressed: _importingLetterboxd || _importingImdb
                                ? null
                                : () => _importImdb(lang),
                            icon: const Icon(Icons.local_movies_outlined),
                            label: Text(
                              lang.pick(
                                'IMDb (.csv) İçe Aktar',
                                'Import IMDb (.csv)',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Row(
                    children: [
                      Image.asset(
                        'assets/images/app_icon.png',
                        width: 40,
                        height: 40,
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (_, _, _) =>
                            Icon(Icons.info_outline, color: scheme.primary),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'CineLog',
                              style: textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 2),
                            SelectableText(
                              kTmdbAttributionText,
                              style: textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LetterboxdProgressState {
  const _LetterboxdProgressState({
    required this.processed,
    required this.total,
    required this.currentTitle,
  });

  final int processed;
  final int total;
  final String currentTitle;
}

class _LetterboxdProgressDialog extends StatefulWidget {
  const _LetterboxdProgressDialog({
    required this.lang,
    required this.progress,
    required this.onCancel,
    this.titleTr = 'Letterboxd İçe Aktarılıyor',
    this.titleEn = 'Importing from Letterboxd',
    this.subtitleTr = 'Filmler TMDB üzerinden eşleştiriliyor...',
    this.subtitleEn = 'Matching films on TMDB...',
  });

  final AppLanguage lang;
  final ValueNotifier<_LetterboxdProgressState> progress;
  final VoidCallback onCancel;
  final String titleTr;
  final String titleEn;
  final String subtitleTr;
  final String subtitleEn;

  @override
  State<_LetterboxdProgressDialog> createState() =>
      _LetterboxdProgressDialogState();
}

class _LetterboxdProgressDialogState extends State<_LetterboxdProgressDialog> {
  bool _cancelling = false;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(
          widget.lang.pick(widget.titleTr, widget.titleEn),
        ),
        content: SizedBox(
          width: 380,
          child: ValueListenableBuilder<_LetterboxdProgressState>(
            valueListenable: widget.progress,
            builder: (context, state, _) {
              final hasTotal = state.total > 0;
              final ratio = hasTotal ? state.processed / state.total : null;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.lang.pick(widget.subtitleTr, widget.subtitleEn),
                    style: textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 14),
                  LinearProgressIndicator(value: ratio),
                  const SizedBox(height: 10),
                  if (hasTotal)
                    Text(
                      '${state.processed} / ${state.total}'
                      '${state.currentTitle.isNotEmpty ? ' — ${state.currentTitle}' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: _cancelling
                ? null
                : () {
                    setState(() => _cancelling = true);
                    widget.onCancel();
                  },
            child: Text(
              _cancelling
                  ? widget.lang.pick('İptal ediliyor...', 'Cancelling...')
                  : widget.lang.pick('İptal', 'Cancel'),
            ),
          ),
        ],
      ),
    );
  }
}


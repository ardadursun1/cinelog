import 'package:drift/drift.dart' show BooleanExpressionOperators, Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config/env.dart';
import '../database/app_database.dart';
import '../database/settings_dao.dart';
import '../l10n/app_language.dart';
import '../models/content_category.dart';
import '../models/media_type.dart';
import '../models/title_summary.dart';
import '../security/secure_key_store.dart';

final settingsDaoProvider =
    Provider<SettingsDao>((ref) => SettingsDao(ref.watch(appDatabaseProvider)));

final secureKeyStoreProvider = Provider<SecureKeyStore>(
  (ref) => SecureKeyStore.platform(),
);

class StoredApiKeyNotifier extends AsyncNotifier<String?> {
  @override
  Future<String?> build() async {
    final store = ref.watch(secureKeyStoreProvider);
    final settingsDao = ref.watch(settingsDaoProvider);

    final storedSecure = await store.readApiKey();
    final legacyPlain = await settingsDao.watch(SettingKeys.tmdbApiKey).first;

    if (legacyPlain != null && legacyPlain.trim().isNotEmpty) {
      final trimmed = legacyPlain.trim();
      final effective = (storedSecure != null && storedSecure.isNotEmpty)
          ? storedSecure
          : trimmed;
      if (storedSecure == null || storedSecure.isEmpty) {
        await store.writeApiKey(trimmed);
      }
      // Remove plaintext key from SQLite once safely migrated.
      await settingsDao.write(SettingKeys.tmdbApiKey, null);
      return effective;
    }

    return storedSecure;
  }

  Future<void> saveKey(String? value) async {
    final trimmed = value?.trim();
    final normalized = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    final store = ref.read(secureKeyStoreProvider);
    final settingsDao = ref.read(settingsDaoProvider);

    await store.writeApiKey(normalized);
    await settingsDao.write(SettingKeys.tmdbApiKey, null);
    state = AsyncData(normalized);
  }
}

final storedApiKeyProvider =
    AsyncNotifierProvider<StoredApiKeyNotifier, String?>(
  StoredApiKeyNotifier.new,
);

enum ApiKeySource { loading, settings, environment, none }

class ApiKeyState {
  const ApiKeyState(this.source, [this.key]);

  final ApiKeySource source;
  final String? key;

  bool get hasKey => key != null;
}

/// Priority: key saved in Settings (OS key store) > dev key from env.json > none.
final apiKeyProvider = Provider<ApiKeyState>((ref) {
  final stored = ref.watch(storedApiKeyProvider);
  if (!stored.hasValue && stored.isLoading) {
    return const ApiKeyState(ApiKeySource.loading);
  }
  final value = stored.value;
  if (value != null && value.isNotEmpty) {
    return ApiKeyState(ApiKeySource.settings, value);
  }
  if (kTmdbApiKeyFromEnv.isNotEmpty) {
    return const ApiKeyState(ApiKeySource.environment, kTmdbApiKeyFromEnv);
  }
  return const ApiKeyState(ApiKeySource.none);
});

final themeModeProvider = StreamProvider<ThemeMode>((ref) => ref
    .watch(settingsDaoProvider)
    .watch(SettingKeys.themeMode)
    .map((value) => ThemeMode.values.asNameMap()[value] ?? ThemeMode.system));

final appLanguageProvider = StreamProvider<AppLanguage>((ref) => ref
    .watch(settingsDaoProvider)
    .watch(SettingKeys.language)
    .map(AppLanguage.fromCode));

final currentLanguageProvider = Provider<AppLanguage>(
  (ref) => ref.watch(appLanguageProvider).value ?? AppLanguage.tr,
);

const List<({String code, String labelTr, String labelEn})> kWatchRegions = [
  (code: 'TR', labelTr: 'Türkiye (TR)', labelEn: 'Turkey (TR)'),
  (code: 'US', labelTr: 'ABD (US)', labelEn: 'United States (US)'),
  (code: 'GB', labelTr: 'Birleşik Krallık (GB)', labelEn: 'United Kingdom (GB)'),
  (code: 'DE', labelTr: 'Almanya (DE)', labelEn: 'Germany (DE)'),
  (code: 'FR', labelTr: 'Fransa (FR)', labelEn: 'France (FR)'),
  (code: 'JP', labelTr: 'Japonya (JP)', labelEn: 'Japan (JP)'),
  (code: 'KR', labelTr: 'Güney Kore (KR)', labelEn: 'South Korea (KR)'),
  (code: 'CA', labelTr: 'Kanada (CA)', labelEn: 'Canada (CA)'),
  (code: 'NL', labelTr: 'Hollanda (NL)', labelEn: 'Netherlands (NL)'),
];

final Set<String> _kValidWatchRegionCodes = {
  for (final r in kWatchRegions) r.code,
};

final watchRegionProvider = StreamProvider<String>((ref) => ref
    .watch(settingsDaoProvider)
    .watch(SettingKeys.watchRegion)
    .map((raw) =>
        (raw != null && _kValidWatchRegionCodes.contains(raw)) ? raw : 'TR'));

final currentWatchRegionProvider = Provider<String>(
  (ref) => ref.watch(watchRegionProvider).value ?? 'TR',
);

const List<({int id, String name})> kStreamingProviders = [
  (id: 8, name: 'Netflix'),
  (id: 119, name: 'Prime Video'),
  (id: 337, name: 'Disney+'),
  (id: 1899, name: 'Max'),
  (id: 350, name: 'Apple TV+'),
  (id: 11, name: 'MUBI'),
  (id: 1904, name: 'TV+'),
  (id: 1750, name: 'Exxen'),
];

Set<int> parseSubscribedProviderIds(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const <int>{};
  final result = <int>{};
  for (final part in raw.split(',')) {
    final id = int.tryParse(part.trim());
    if (id != null && id > 0) result.add(id);
  }
  return result;
}

String? serializeSubscribedProviderIds(Set<int> ids) {
  if (ids.isEmpty) return null;
  final sorted = ids.toList()..sort();
  return sorted.join(',');
}

final subscribedProvidersProvider = StreamProvider<Set<int>>((ref) => ref
    .watch(settingsDaoProvider)
    .watch(SettingKeys.subscribedProviders)
    .map(parseSubscribedProviderIds));

/// Persisted set of category keys (e.g. `'anime'`) that the user chose to hide.
final excludedCategoriesProvider = StreamProvider<Set<String>>((ref) => ref
    .watch(settingsDaoProvider)
    .watch(SettingKeys.excludedCategories)
    .map((raw) {
      if (raw == null || raw.isEmpty) return const <String>{};
      return {
        for (final part in raw.split(','))
          if (kCategoryByKey.containsKey(part.trim())) part.trim(),
      };
    }));

String encodeTitleKey(TitleKey key) => '${key.mediaType.name}:${key.tmdbId}';

TitleKey? decodeTitleKey(String token) {
  final trimmed = token.trim();
  final idx = trimmed.indexOf(':');
  if (idx <= 0 || idx >= trimmed.length - 1) return null;
  final type = MediaType.tryParse(trimmed.substring(0, idx));
  final id = int.tryParse(trimmed.substring(idx + 1));
  if (type == null || id == null || id <= 0) return null;
  return (tmdbId: id, mediaType: type);
}

Set<TitleKey> parseFavoriteTitleKeys(String? raw) {
  if (raw == null || raw.isEmpty) return const <TitleKey>{};
  final result = <TitleKey>{};
  for (final part in raw.split(',')) {
    final decoded = decodeTitleKey(part);
    if (decoded != null) result.add(decoded);
  }
  return result;
}

String serializeFavoriteTitleKeys(Iterable<TitleKey> keys) =>
    keys.map(encodeTitleKey).join(',');

/// Live set of favorite titles backed directly by `library_items.is_favorite`.
final favoriteTitlesProvider = StreamProvider<Set<TitleKey>>((ref) {
  final db = ref.watch(appDatabaseProvider);
  final query = db.select(db.libraryItems)
    ..where((t) => t.isFavorite.equals(true));
  return query.watch().map((rows) => {
        for (final r in rows) (tmdbId: r.tmdbId, mediaType: r.mediaType),
      });
});

/// Toggles `is_favorite` on an existing library entry.
/// Returns the new favorite state (`true` if now favorite or if the entry does
/// not exist yet so callers can insert it with `isFavorite: true`).
Future<bool> toggleFavoriteTitle(WidgetRef ref, TitleKey key) async {
  final db = ref.read(appDatabaseProvider);
  final row = await (db.select(db.libraryItems)
        ..where((t) =>
            t.tmdbId.equals(key.tmdbId) &
            t.mediaType.equalsValue(key.mediaType)))
      .getSingleOrNull();
  if (row == null) return true;
  final next = !row.isFavorite;
  await (db.update(db.libraryItems)..where((t) => t.id.equals(row.id))).write(
    LibraryItemsCompanion(
      isFavorite: Value(next),
      updatedAt: Value(DateTime.now()),
    ),
  );
  return next;
}

<p align="center">
  <img src="assets/images/app_icon.png" alt="CineLog" width="76" height="76" />
</p>

<h1 align="center">CineLog</h1>

Kişisel kullanım için geliştirilmiş, çevrimdışı yerel veritabanı (**SQLite / Drift**) kullanan modern masaüstü film ve dizi takip uygulaması (**Flutter**).  
A modern, privacy-friendly desktop movie & TV show tracker built with **Flutter** and local **SQLite (Drift)** storage.

> **Platform Desteği / Platform Support:** Windows'ta test edildi; macOS ve Linux için derleme yapılandırması hazırdır. / Tested on Windows; macOS and Linux build configurations are included.

---

## 🇹🇷 Özellikler (Türkçe)

- **Keşfet ve Canlı Arama:** TMDB üzerinden en yüksek puanlı (*En İyiler*) ve popüler (*Popüler*) film/dizileri keşfetme, sonsuz kaydırma (infinite scroll) ve anlık arama.
- **Gerçekçi Puanlama (IMDb Bayes Formülü):** Az oylu yapımların sıralamayı bozmasını engelleyen ağırlıklı puan hesaplaması ve minimum oy eşikleri.
- **Kategori Filtreleme ve Kalıcı Kategori Gizleme:** 20 farklı kategori (Anime, Kore Dizileri, Bilim Kurgu, Suç vb.) ile filtreleme ve istemediğiniz türleri (ör. Anime veya Reality) kalıcı olarak gizleme.
- **Hızlı Aksiyonlar ve Favoriler (♥):** Poster kartlarının sağ üstünden tek tıkla **İzlenecek (`+`)**, **İzledim (`✓`)** ve **Favori (`♥`)** işaretleme; sol üstte puan rozeti.
- **Zengin İçerik Detayları:**
  - **Hangi Platformda Var? (Watch Providers):** Yapımın Türkiye (`TR`) veya seçili bölgede hangi dijital platformlarda (*Netflix, Prime Video, Disney+, MUBI, Apple TV+* vb.) yayında, kiralık veya satılık olduğunu resmi logolarıyla görme.
  - **Tıklanabilir Oyuncu ve Yönetmen Filmografisi:** Oyuncu kadrosuna veya yönetmene tıklayarak kişinin biyografisini ve diğer tüm film/dizilerini görüntüleme.
  - **YouTube Fragman ve Benzer Yapımlar:** Tek tıkla resmi fragmanı açma ve benzer içerikler arasında gezinme.
- **Kapsamlı Kütüphane Yönetimi:** Kütüphane içi Türkçe/aksan duyarlı anlık arama (başlık, orijinal ad, kişisel not, tür, `#etiket`), **♥ Favoriler** filtresi, dinamik tür ve etiket filtreleri, **Özel Listeler**, 1–10 kişisel puanlama, kısa not, **İzledim / İzliyorum / İzlenecek / Beklemede / Bıraktım** durumları ve **🎲 Ne İzlesem? (`Ctrl+R`)**.
- **İzleme Günlüğü & Tekrar İzleme:** Ay/yıl gruplamalı kronolojik **Günlük** görünümü, izlenme tarihi düzenleme ve **Tekrar İzledim (+1)** tarihçesi.
- **Gelişmiş Sezon, Bölüm ve Yayın Takibi:** Sezon genişletildiğinde bölüm adları, yayın tarihleri, süreler ve özetler (**Çip / Liste** görünüm geçişli), *"buraya kadar izledim"*, otomatik arka plan yayın kontrolü ve **"Yeni Bölüm"** rozetleri.
- **Gelişmiş İstatistikler:** Dönem filtreleri (*Tüm Zamanlar / Bu Yıl / Son 30 Gün*), son 52 haftalık **İzleme Aktivitesi ısı haritası**, 1–10 **puan dağılım histogramı**, en çok izlenen yönetmen/oyuncular, tahmini toplam ekran süresi (saat/gün), tür ve yıl dağılım grafikleri.
- **Masaüstü Güçlü Kullanıcı Deneyimi:** **Izgara / Tablo / Günlük** görünüm anahtarı, çoklu seçimle **toplu işlem çubuğu** (durum, liste, silme), sinematik `backdrop_path` detay başlığı, **`Ctrl+1..4` / `Ctrl+F` / `Ctrl+K` / `Ctrl+R`** klavye kısayolları ve gerçek **LRU görsel önbelleği** (Ayarlar'dan boyut görme/temizleme).
- **Abonelik Platform Filtresi & Meta Veri Yenileyici:** Ayarlar'dan izleme bölgesi ve aktif abonelikleri (*Netflix, Prime Video, Disney+, Max, Apple TV+, MUBI, TV+, Exxen*) seçip Keşfet'te **"Sadece Aboneliklerimde"** filtreleme; dil değiştiğinde kütüphane meta verilerini arka planda yenileme.
- **Çift Dil Desteği (`Türkçe` / `English`):** Ayarlar ekranından hem arayüz dilini hem de TMDB içerik dilini (`tr-TR` / `en-US`) anlık değiştirme.
- **Güvenlik, Otomatik Yedekleme ve İçe Aktarma:** İşletim sistemi destekli **Anahtar Kasası** (Windows DPAPI / macOS Keychain / Linux `secret-tool`), SQLite **WAL** modu + şema yükseltme/üzerine yazma öncesi atomik otomatik yedekleme (son 5 yedek), `BackupCodec v2` JSON yedekleme (`v1` uyumlu), **Letterboxd** (`.zip` / `.csv` + `diary.csv` tekrar izleme) ve **IMDb** (`.csv` `/find/{imdb_id}`) içe aktarma + eşleşmeyen başlıklar için etkileşimli **Elle Eşleştirme** diyaloğu.

---

## 🇬🇧 Features (English)

- **Discover & Instant Search:** Browse top-rated and popular movies & TV shows via TMDB with infinite scrolling and debounced multi-search.
- **Realistic Bayesian Ratings:** IMDb Top 250 style weighted rating calculation and vote-count thresholds.
- **Category Filters & Permanent Exclusion:** Filter by 20 curated categories or permanently hide specific categories (e.g., Anime, Reality) across the app.
- **Quick Actions & Favorites (♥):** One-click **Plan to Watch (`+`)**, **Watched (`✓`)**, and **Favorite (`♥`)** buttons directly on poster cards.
- **Rich Title Details:**
  - **Where to Watch (Watch Providers):** See streaming, rental, and purchase platforms (*Netflix, Prime Video, Disney+, MUBI, Apple TV+*, etc.) with official logos.
  - **Clickable Cast & Director Filmography:** Click any actor or director/creator to explore their biography and full filmography.
  - **YouTube Trailers & Similar Titles:** Watch official trailers and browse recommendations.
- **Library Management:** Turkish/accent-insensitive in-library search (title, original name, notes, genres, `#tag`), **♥ Favorites**, genre & tag filters, **Custom Lists**, 1–10 personal ratings, notes, **Watched / Watching / Plan to Watch / On Hold / Dropped** statuses, and **🎲 Surprise Me (`Ctrl+R`)**.
- **Watch Diary & Rewatches:** Chronological **Diary** grouped by month/year, editable watch dates, and **Rewatched (+1)** history logs.
- **Advanced Season, Episode & Airing Tracking:** Lazy-loaded episode names, air dates, runtimes, and overviews (**Chips / List** view toggle), *"watched up to here"*, background airing tracker, and **"New Episode"** badges.
- **Advanced Statistics:** Period filters (*All Time / This Year / Last 30 Days*), 52-week **Watch Activity heatmap**, 1–10 **rating histogram**, top directors/creators & actors, estimated watch time, and genre/year breakdowns.
- **Desktop Power-User UX:** **Grid / Table / Diary** view toggle, multi-select **Batch Action Bar** (status, list, delete), cinematic `backdrop_path` detail header, **`Ctrl+1..4` / `Ctrl+F` / `Ctrl+K` / `Ctrl+R`** shortcuts, and an **LRU image cache** with size stats and clear control in Settings.
- **Streaming Subscriptions & Metadata Refresh:** Pick your watch region and active subscriptions (*Netflix, Prime Video, Disney+, Max, Apple TV+, MUBI, TV+, Exxen*) to filter Discover by **"My Subscriptions Only"**, and refresh library metadata in place when switching languages.
- **Bilingual (`Türkçe` / `English`):** Switch both UI and TMDB metadata language (`tr-TR` / `en-US`) anytime from Settings.
- **Security, Auto-Backup & Importers:** OS-backed **Secure Key Store** (Windows DPAPI / macOS Keychain / Linux `secret-tool`), SQLite **WAL** mode with atomic rolling backups before upgrades/overwrites (last 5 kept), `BackupCodec v2` JSON backup (`v1`-compatible), **Letterboxd** (`.zip` / `.csv` incl. `diary.csv` rewatches) and **IMDb** (`.csv` via `/find/{imdb_id}`) importers with an interactive **Manual Match** dialog for unmatched titles.

---

## TMDB API Anahtarı Alma / Getting a TMDB API Key

Bu uygulama içerik verilerini [TMDB](https://www.themoviedb.org/) üzerinden çeker. Repo içinde hiçbir API anahtarı bulunmaz; herkes kendi ücretsiz anahtarını kullanır:

1. [themoviedb.org](https://www.themoviedb.org/) adresinden ücretsiz bir hesap oluşturun.
2. **Ayarlar (Settings) → API** sayfasından ücretsiz bir API anahtarı oluşturun.
3. **API Anahtarı (v3 auth)** veya **Okuma Erişim Jetonu (v4 Read Access Token)** değerini kopyalayın.
4. Uygulamada **Ayarlar (Settings)** sekmesine gidip anahtarı yapıştırın ve **Doğrula ve Kaydet (Verify & Save)** butonuna tıklayın. Anahtar yalnızca bilgisayarınızdaki yerel uygulama veritabanında saklanır.

---

## Kurulum ve Derleme / Setup & Build

### Gereksinimler / Prerequisites
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (Stable)
- **Windows:** Visual Studio 2022 (*"Desktop development with C++"* iş yükü) ve Windows **Geliştirici Modu (Developer Mode)** açık olmalıdır.
- **macOS:** Xcode & CocoaPods
- **Linux (Ubuntu/Debian):**
  ```bash
  sudo apt-get update
  sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libsqlite3-dev
  ```

### Çalıştırma ve Release Derlemesi / Run & Release Build

```bash
# Bağımlılıkları yükle / Install dependencies
flutter pub get

# Geliştirme modunda çalıştır / Run in debug mode
flutter run -d windows

# Windows Release derlemesi / Build Windows Release
# Çıktı / Output: build/windows/x64/runner/Release/
flutter build windows --release
```

---

## Lisans ve Yasal Bildirim / License & Attribution

- Bu proje [MIT Lisansı](LICENSE) altında lisanslanmıştır.
- **TMDB Attribution:** *This product uses the TMDB API but is not endorsed or certified by TMDB.*

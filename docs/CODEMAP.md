# Mio Manga code map (Flutter app in `app/`)

Read this first, then open only the files your task touches. The old Swift app (`MangaReader/`, `project.yml`, `.github/workflows/build.yml`) is retired: ignore it. Update this file when you add, move or rename files.

## Overview
Mio Manga is a manga reader for iPad (SideStore sideload) and Android (Obtainium), written in Flutter. It pulls from many sites (MangaDex via API, the rest scraped) and shows each title once, with chapters merged across sources. Features: Discover with merged tag filters, saved Library with statuses and folders, an Updates tab, a reader (paged and long-strip), downloads, backups, MyAnimeList scores and recommendations, and per-source quality ranking. State is a handful of JSON files; there is no database. UI is plain `StatefulWidget`s listening to `ChangeNotifier` services. All code is in `app/lib/`, tests in `app/test/`.

## Areas
| Area | Key files | Main classes |
|---|---|---|
| Sources / scrapers | `sources/source.dart` (interface and `SourceRegistry`, one line per site), `sources/engines.dart` (shared engines), `mangadex.dart`, `mangafox.dart`, `weebcentral.dart` | `MangaSource`, `TagBrowsable`, `AuthorSearchable`, `MadaraSource`, `ThemesiaSource`, `Manga18fxSource`, `MangaDexSource` |
| HTTP / scraping helpers | `core/http.dart`, `core/net.dart` | `Http`, `Pacer` (spaces MangaDex calls 500 ms apart; searches go ahead of background lookups), `WebFetcher` (browser-based fetch), `Soup` (HTML parsing), error types |
| Merging chapters / search | `services/chapter_merge.dart`, `services/chapter_service.dart` | `ChapterMerger` (every chapter a site lists must survive; doubts are recorded; N.1..N.k splits join a whole N on another site, decimals like 16.5 are never split off as extras), `ChapterService`, `ChapterCache`, `SourceStats` |
| Search + Discover (one screen: name search, tag filters, sort) | `services/tags.dart`, `services/discover_model.dart`, `ui/search_page.dart` | `MergedTag`, `ContentRating`, `OriginalLanguage`, `BrowseSort`, `DiscoverModel` (tri-state tags, presets, "?" uncertain verdicts, minimum chapters, hides Dropped/Completed titles; redraws throttled to 150 ms and the visible list cached per redraw), `TagSheet` |
| MyAnimeList data | `services/mal.dart` (via Tenrai, Jikan v4 JSON) | `MyAnimeList`, `JikanPacer`, `MalRatings`, `FactsStore` |
| Reader | `ui/reader/reader_page.dart`, `ui/reader/page_image.dart`, `ui/reader/page_enhance.dart` (faded-scan restoration: samples 3 pages, one levels decision per chapter, applied as a GPU colour matrix (pixels counted on a background isolate); the reader's hold menu has a per-chapter "Boost contrast" switch that forces it and shows what was decided; `enhanceFaded` setting), `core/net_image.dart`, `core/image_store.dart` | `ReaderPage`, `PageEnhance`, `ChapterLevels`, `PageShapes`, `PageImage`, `NetImage`, `ImageStore` |
| Game controller (iPad) | `ios/Runner/GamepadBridge.swift` (GameController -> EventChannel `mio/gamepad`), `core/gamepad.dart` (rotation calibration), `ui/settings/controller_page.dart`, handlers `_onPad` in `reader_page.dart` | `Gamepad`, `PadEvent` |
| Series page | `ui/series_page.dart` (status, notes, cover picker/freeze, mark all read/unread) | `SeriesPage`, `LinkSourceSheet` (swap or link a source) |
| Library / updates | `services/library_store.dart`, `services/library_jobs.dart`, `services/updates_view.dart`, `ui/library_page.dart`, `ui/updates_page.dart` | `LibraryStore`, `AppSettings`, `LibraryUpdater`, `GenreLookup`, `UpdateSection` |
| Downloads | `services/library_jobs.dart`, `ui/settings_page.dart` (`DownloadsPage` = series list with covers; `DownloadedSeriesPage` = chapters with select/delete). Automatic downloads are swept after reading (`sweep`); `ImageStore.trim` caps the page cache at 500 MB | `DownloadManager`, `DownloadJob` |
| Authors | `ui/author_page.dart`, `AuthorWorksModel` in `library_jobs.dart` | `AuthorPage` |
| Backups | `services/backup.dart`, `ui/settings/backup_page.dart` | `Backup`, `BackupPart`, `BackupSummary`, `ImportMode` |
| Recommendations | `services/recommendations.dart`, `ui/recommendations_page.dart` | `Recommendations`, `Taste`, `Pick`, `SeedRow`, `SimilarSeries` |
| Source quality ranking | `services/source_quality.dart` | `SourceQuality`, `CopyQuality` (samples a page: resolution, bytes per pixel, speed) |
| Settings | `ui/settings_page.dart` (also `SourcesPage`, `SiteBrowserPage`), `AppSettings` in `library_store.dart` | `SettingsPage`, `SourcesPage` |
| Tester feedback | `services/feedback.dart`, `ui/settings/feedback_page.dart`, `firebase/firestore.rules` (`feedback` collection, create-only) | `FeedbackService`, `FeedbackPage` |
| Shared UI | `ui/widgets.dart` | `SeriesCard`, `CoverImage` (loads only after 120 ms mounted, so fast scrolls do not queue covers), `SourceBadge`, `LevelBadge`, `MalScoreBadge`, `TriChip`, `kGridDelegate` |
| App shell | `main.dart` | `MioApp`, `RootPage` (tabs, service wiring) |
| Models | `models/models.dart` | `SourceManga`, `SourceChapter`, `ChapterKey`, `PageRef`, enums `ReadingLayout`, `PageDirection`, `LibrarySort`, `UpdatesGroup` |
| Build / release | `.github/workflows/flutter.yml`, `app/pubspec.yaml`, `app/android/`, `app/ios/` | see below |

User-facing docs: `docs/INSTALL.md` (tester install steps) and `docs/USER_GUIDE.md` (feature tour). Update USER_GUIDE.md when a user-visible feature changes.

Tests (`app/test/`): `chapter_merge_test`, `backup_test`, `recommendations_test`, `source_quality_test`, `updates_view_test`, `core_test`, `app_test`, `page_enhance_test`, `discover_reload_test` (closing the tag sheet keeps results), `pacer_test` (MangaDex request pacing and priority). Pure logic services are testable; scrapers are not (see Gotchas).

## Data storage
All in the app documents/support directory (`path_provider`).
- `mio_library.json`: saved titles, per-title source choice and per-chapter overrides, read progress, statuses (Reading/Completed/Dropped/Planning to Read; an old stored "read" loads as Completed), folders, updates, `AppSettings`. Written by `LibraryStore`. Field names and the date format (seconds since 2001-01-01) match the old Swift `library.json`, which is only ever read once on first launch for migration. Do not rename fields.
- `mio_prefs.json`: `KV` store for caches and preferences (MAL scores, tag lists, filters, presets, source quality samples). Loaded at launch, writes batched in the background.
- Image cache on disk: `ImageStore` (covers, pages, downloads; each image downloaded once).
- Backups: JSON files, `Mio Backup YYYY-MM-DD HHMM.json` for manual export, `daily-<day>.json` and `<reason>-<ms>.json` for automatic copies. `Backup` also accepts a bare library file.

## Conventions and gotchas
- **No lag or quality trade-offs.** The user rejects anything that costs smoothness or image quality. Decode and download off the UI thread (`NetImage` hands files to the engine), batch writes.
- **Each title shows once.** Never create one entry per source. Tags, ratings and content level are pooled across every source of a title. MangaDex content rating always wins; genres only guess when MangaDex has no entry.
- **Never drop a chapter.** If the merger is unsure, keep both and record why in `doubts`.
- **Scroll anchoring (reader).** Long-strip uses a two-sliver `CustomScrollView` with `center: _centerKey` (`_before` grows up, `_after` grows down). Pages remember their shape in `PageShapes` so they keep size when scrolled away. `_onPageResize` calls `position.correctBy` so nothing jumps when a page above the viewport changes height; heights snap (`_SnappedHeight`). Do not replace with `jumpTo` corrections or drop the cached shapes. Preload next chapter and pages ahead: `_warmAhead` decodes ~10 screens ahead one page at a time into a 1 GB image cache (reader raises it, restores 250 MB on close).
- **Reader route and downloads.** The reader is pushed with `PageRouteBuilder` (fade), never `MaterialPageRoute`: on iOS that adds a left-edge swipe-back that clashes with page turning. `DownloadManager` fetches pages through `ImageStore` (worker isolate) and copies files; never pull image bytes on the UI isolate (it made the long-strip stutter during download-ahead).
- **Sources.** Adding a site on an existing engine is one line in `SourceRegistry`. Every source is toggleable in Settings and has an editable base URL (domains move). Global source order plus per-title preference, saved when the user swaps.
- **MAL.** The public Jikan API is dead (shut down 2026-10-01); `mal.dart` uses Tenrai (`api.tenrai.org/v1`). Rate-limited through `JikanPacer`.
- **Agent sandbox cannot reach manga sites or Tenrai.** Scrapers are unverifiable here; the user tests them on-device in Settings › Sources › Test. Keep parsing code defensive and unit-test pure logic only.
- Everything paid is a no-go (no Apple developer account). iOS ships as an unsigned IPA for SideStore.
- Update this file when you add or move files. Keep it under ~250 lines.

## Build and release
- `flutter.yml` runs on push to `main` or PRs that touch `app/**` or the workflow itself, plus manual dispatch. **Changes only under `docs/` do not trigger it, so docs-only commits cause no build or release.**
- Jobs: Android (analyze, test, signed APK) and iOS (unsigned IPA), then on `main` only a publish job that creates release `0.3.<run_number>` marked latest and writes the SideStore `apps.json`, then a verify step. Only the 3 newest Flutter releases are kept.
- **Release gate.** Nothing is published unless the APK is signed with the release key (cert SHA-256 `CERT_SHA256` in the workflow; the keystore comes from the `ANDROID_KEYSTORE_B64` secret) and the IPA holds a real arm64 executable and `App.framework`. Never change the signing cert: Android updates only install if it is stable.
- Every merge to `main` that touches `app/` ships a release, so batch changes into fewer merges and check CI sparingly (wait several minutes between checks).
- Flutter version pinned by `FLUTTER_VERSION` in the workflow. `flutter analyze` and `flutter test` must pass in CI.
- `build.yml` is the retired Swift build (manual dispatch only).
- SideStore source: `https://github.com/Alyttra/manga-reader/releases/latest/download/apps.json`.

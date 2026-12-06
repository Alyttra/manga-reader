# Manga Reader

A personal iPad manga reader written in SwiftUI. MangaDex is the main source, with many other sites as fallbacks; each manga appears once and its chapters are filled from whichever enabled site has them.

## Features

- Library with sorting (recently read, recently added, title, most unread), filtering and unread badges
- One search across every enabled source; results for the same manga are merged
- Chapters merged across sources, with a global source order, a per-manga preferred source, and a per-chapter source pick (long-press a chapter)
- Fullscreen reader: right-to-left, left-to-right, or vertical scroll (manhwa and manhua default to vertical)
- Fit screen, width, height or original size, plus pinch and double-tap zoom
- Page preloading, next-chapter preloading, and automatic download-ahead for saved manga
- Offline downloads (also visible in the Files app)
- Sources can be turned on and off, reordered, and tested from Settings

## Install on iPad (no Mac, nothing paid)

Friends: send them [docs/INSTALL.md](docs/INSTALL.md).

Every push to `main` builds an unsigned IPA on GitHub Actions and publishes it as a release, together with a SideStore source file.

1. Set up SideStore on the iPad once, using a Windows PC and a free Apple ID: follow https://docs.sidestore.io/docs/installation/prerequisites
2. In SideStore, open **Sources**, tap **+**, and add:
   `https://github.com/Alyttra/manga-reader/releases/latest/download/apps.json`
3. Install **Manga Reader** from that source. New builds then show up as updates in SideStore.

Free Apple IDs sign apps for 7 days; SideStore refreshes them on the iPad by itself (with its background refresh enabled).

## Building

The Xcode project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `project.yml`:

```sh
brew install xcodegen
xcodegen generate
open MangaReader.xcodeproj
```

## Adding a site

Most manga sites run on a few shared engines (Madara, MangaThemesia, Manganato). To add one, append a line to `SourceRegistry.all` in `MangaReader/Sources/Source.swift`, for example:

```swift
MadaraSource(id: "example", name: "Example", baseURL: "https://example.com"),
```

Sites with their own layout get their own `MangaSource` implementation, like `MangaFoxSource`.

import SwiftUI

@main
struct MangaReaderApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: LibraryStore
    @State private var updater: LibraryUpdater
    @State private var downloads = DownloadManager()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let store = LibraryStore()
        _store = State(initialValue: store)
        _updater = State(initialValue: LibraryUpdater(store: store))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(updater)
                .environment(downloads)
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        Task { await updater.checkIfStale() }
                    } else {
                        store.save()
                        ImageLoader.shared.trimDisk()
                    }
                }
        }
    }
}

struct RootView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        TabView {
            LibraryView()
                .tabItem { Label("Library", systemImage: "books.vertical") }
            UpdatesView()
                .tabItem { Label("Updates", systemImage: "bell") }
                .badge(store.unseenUpdateCount)
            SearchView()
                .tabItem { Label("Search", systemImage: "magnifyingglass") }
            DownloadsView()
                .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .onChange(of: store.settings) { _, _ in store.settingsDidChange() }
    }
}

// MARK: - Shared pieces

struct RemoteImage: View {
    let page: Page?
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(.quaternary)
                if failed { Image(systemName: "photo").foregroundStyle(.secondary) }
            }
        }
        .task(id: page?.url) {
            guard let page else { return }
            if let img = ImageLoader.shared.cached(page.url) { image = img; return }
            do { image = try await ImageLoader.shared.image(for: page) } catch { failed = true }
        }
    }
}

struct CoverView: View {
    let url: URL?
    let source: SourceID?

    var body: some View {
        RemoteImage(page: url.map { Page(url: $0, headers: source.flatMap { SourceRegistry.source($0)?.imageHeaders } ?? [:]) })
            .aspectRatio(2 / 3, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct SourceBadge: View {
    let source: SourceID

    var body: some View {
        Text(SourceRegistry.name(source))
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }

    private var color: Color {
        let palette: [Color] = [.orange, .blue, .green, .purple, .pink, .teal, .indigo, .brown, .mint, .cyan]
        if source == "mangadex" { return .orange }
        let h = source.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff }
        return palette[1 + h % (palette.count - 1)]
    }
}

struct SeriesCard: View {
    let title: String
    let coverURL: URL?
    let coverSource: SourceID?
    var badge: Int = 0
    var sources: [SourceID] = []
    var status: ReadStatus?
    /// Other names for the manga, used to match it on MyAnimeList for the score badge.
    var altTitles: [String] = []
    /// Content level the sites gave, if known (otherwise MyAnimeList's genres are used).
    var contentRating: ContentRating?
    var malID: Int?
    /// Discover couldn't confirm this title passes the filters yet: marked with a "?".
    var unidentified = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CoverView(url: coverURL, source: coverSource)
                .overlay(alignment: .bottomTrailing) {
                    if unidentified {
                        Image(systemName: "questionmark")
                            .font(.caption.bold()).foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(.gray.opacity(0.85), in: Circle())
                            .padding(6)
                            .accessibilityLabel("Not confirmed to match your filters")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text("\(badge)")
                            .font(.caption.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.red, in: Capsule())
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let status { StatusTag(status: status).padding(6) }
                }
                .overlay(alignment: .topLeading) {
                    MALScoreBadge(title: title, altTitles: altTitles, malID: malID, contentRating: contentRating).padding(6)
                }
            Text(title).font(.subheadline.weight(.medium)).lineLimit(2)
            if !sources.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) { ForEach(sources, id: \.self) { SourceBadge(source: $0) } }
                }
            }
        }
    }
}

struct StatusTag: View {
    let status: ReadStatus

    var body: some View {
        Label(status.label, systemImage: status.icon)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(color, in: Capsule())
            .foregroundStyle(.white)
    }

    var color: Color {
        switch status {
        case .reading: return .blue
        case .read: return .green
        case .dropped: return .gray
        }
    }
}

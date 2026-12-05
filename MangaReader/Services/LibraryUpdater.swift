import Foundation
import Observation
import SwiftSoup

/// Checks saved titles for new chapters and fills in missing genres.
/// All store changes happen on the main actor; network work runs in child tasks that only return values.
@Observable @MainActor
final class LibraryUpdater {
    private(set) var checking = false
    private(set) var done = 0
    private(set) var total = 0
    private(set) var failed = 0
    private(set) var fillingGenres = false

    @ObservationIgnored private let store: LibraryStore

    init(store: LibraryStore) {
        self.store = store
    }

    /// Titles marked Reading that are still in the library.
    var readingIDs: [String] {
        store.library.filter { $0.readStatus == .reading }.map(\.id)
    }

    /// Checks for new chapters. `ids` nil means every saved title.
    func check(_ ids: [String]? = nil) async {
        guard !checking else { return }
        let targets = (ids ?? store.library.map(\.id)).compactMap { store.series[$0] }
        checking = true
        done = 0
        failed = 0
        total = targets.count
        let enabled = store.settings.enabledOrder
        let jobs = targets.map { s in (s, store.sourceOrder(for: s)) }

        await withTaskGroup(of: (String, [MergedChapter]).self) { group in
            // At most four titles load at once so sites aren't flooded.
            var next = 0
            while next < min(4, jobs.count) {
                let (s, order) = jobs[next]
                next += 1
                group.addTask { await Self.load(s, order: order, enabled: enabled) }
            }
            for await (id, merged) in group {
                if merged.isEmpty { failed += 1 } else { store.ingest(merged, for: id) }
                done += 1
                if next < jobs.count {
                    let (s, order) = jobs[next]
                    next += 1
                    group.addTask { await Self.load(s, order: order, enabled: enabled) }
                }
            }
        }
        store.lastUpdateCheck = Date()
        store.scheduleSave()
        checking = false
        await fillGenres()
    }

    private nonisolated static func load(_ s: Series, order: [SourceID], enabled: [SourceID]) async -> (String, [MergedChapter]) {
        let (lists, _) = await ChapterService.fetchChapters(s, sources: enabled)
        return (s.id, ChapterService.merge(lists, order: order, overrides: s.chapterOverrides))
    }

    /// Checks Reading titles when the last check is older than `maxAge`.
    func checkIfStale(maxAge: TimeInterval = 30 * 60) async {
        if let last = store.lastUpdateCheck, Date().timeIntervalSince(last) < maxAge { return }
        let ids = readingIDs
        if ids.isEmpty { await fillGenres() } else { await check(ids) }
    }

    /// Looks up genres for saved titles that have none, one title at a time (MyAnimeList allows few requests).
    func fillGenres() async {
        guard !fillingGenres else { return }
        let weekAgo = Date().addingTimeInterval(-7 * 86400)
        let targets = store.library.filter { $0.genres.isEmpty && ($0.genresChecked ?? .distantPast) < weekAgo }
        guard !targets.isEmpty else { return }
        fillingGenres = true
        let enabled = store.settings.enabledOrder
        for s in targets {
            if Task.isCancelled { break }
            let found = await GenreLookup.genres(for: s, order: store.sourceOrder(for: s).filter { enabled.contains($0) })
            store.mutate(s.id) { $0.genres = found; $0.genresChecked = Date() }
        }
        fillingGenres = false
    }

    /// Looks up one title's genres right away, e.g. when it is added to the library.
    func fillGenres(for id: String) async {
        guard let s = store.series[id], s.genres.isEmpty else { return }
        let enabled = store.settings.enabledOrder
        let found = await GenreLookup.genres(for: s, order: store.sourceOrder(for: s).filter { enabled.contains($0) })
        store.mutate(id) { $0.genres = found; $0.genresChecked = Date() }
    }
}

// MARK: - Genre lookup

enum GenreLookup {
    /// Asks each linked site in order, then MyAnimeList by title.
    static func genres(for s: Series, order: [SourceID]) async -> [String] {
        let links = s.links.sorted { (order.firstIndex(of: $0.source) ?? 999) < (order.firstIndex(of: $1.source) ?? 999) }
        for link in links where order.contains(link.source) {
            if let g = try? await fromSource(link), !g.isEmpty { return g }
        }
        return (try? await fromMyAnimeList([s.title] + s.altTitles)) ?? []
    }

    static func fromSource(_ m: SourceManga) async throws -> [String] {
        if m.source == "mangadex" { return try await fromMangaDex(m.ref) }
        guard let src = SourceRegistry.source(m.source), let url = pageURL(m, base: src.baseURL) else { return [] }
        return try await fromPage(url)
    }

    private static func pageURL(_ m: SourceManga, base: String) -> URL? {
        switch m.source {
        case "mangafox": return URL(string: "\(base)/manga/\(m.ref)/")
        case "weebcentral": return URL(string: "\(base)/series/\(m.ref)")
        default:
            if m.ref.hasPrefix("http") { return URL(string: m.ref) }
            return URL(string: base + (m.ref.hasPrefix("/") ? m.ref : "/" + m.ref))
        }
    }

    // Genre lists on the detail pages of the site engines the app supports, most specific first.
    private static let selectors = [
        ".genres-content a", ".wp-manga-tags-list a",            // Madara
        ".mgen a", ".seriestugenre a", ".genxed a",               // MangaThemesia
        ".detail-info-right-tag-list a",                          // MangaFox
        "li.genres a", ".genres-wrap a", ".manga-info-text li:contains(Genres) a",
        ".variations-tableInfo td:has(i.info-genres) ~ td a",     // Manganato family
        "li:has(strong:contains(Tags)) a",                        // WeebCentral
    ]

    @SoupActor static func fromPage(_ url: URL) async throws -> [String] {
        let doc = try await HTTP.document(url)
        for sel in selectors {
            guard let links = try? doc.select(sel).array(), !links.isEmpty else { continue }
            let names = clean(links.compactMap { try? $0.text() })
            // A long list is a site-wide genre menu, not this title's genres.
            if !names.isEmpty, names.count <= 30 { return names }
        }
        return []
    }

    private static func clean(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names
            .map { TagParse.cleanName($0.trimmingCharacters(in: CharacterSet(charactersIn: " ,\n\t"))) }
            .filter { !$0.isEmpty && $0.count < 40 && seen.insert(TagMerger.key($0)).inserted }
    }

    // MangaDex

    private struct MDResponse: Decodable {
        struct Data: Decodable { let attributes: Attributes }
        struct Attributes: Decodable { let tags: [Tag] }
        struct Tag: Decodable {
            struct A: Decodable { let name: [String: String] }
            let attributes: A
        }
        let data: Data
    }

    static func fromMangaDex(_ id: String) async throws -> [String] {
        let r = try await HTTP.json(MDResponse.self, URL(string: "https://api.mangadex.org/manga/\(id)")!,
                                    headers: ["User-Agent": "MangaReader-iPad/0.1"])
        return r.data.attributes.tags.compactMap { $0.attributes.name["en"] ?? $0.attributes.name.values.first }
    }

    // MyAnimeList, through the free Jikan API

    private struct JKList: Decodable {
        struct Named: Decodable { let name: String }
        struct Title: Decodable { let title: String }
        struct Item: Decodable {
            let title: String?
            let titles: [Title]?
            let genres: [Named]?
            let themes: [Named]?
            let demographics: [Named]?
        }
        let data: [Item]
    }

    static func fromMyAnimeList(_ titles: [String]) async throws -> [String] {
        guard let q = titles.first else { return [] }
        // Jikan allows about three requests a second.
        try await Task.sleep(for: .milliseconds(450))
        let url = HTTP.url("https://api.jikan.moe/v4/manga", [("q", q), ("limit", "5")])
        let list = try await HTTP.json(JKList.self, url)
        let match = list.data.first { item in
            let names = [item.title].compactMap { $0 } + (item.titles ?? []).map(\.title)
            return TitleMatcher.matches(titles, names)
        }
        guard let m = match else { return [] }
        return clean(((m.genres ?? []) + (m.themes ?? []) + (m.demographics ?? [])).map(\.name))
    }
}

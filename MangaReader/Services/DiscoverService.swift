import Foundation
import Observation

/// State behind the Discover screen: the merged tag list, the chosen include/exclude tags and the results.
@MainActor @Observable
final class DiscoverModel {
    enum TagState { case none, include, exclude }

    // Tags
    private(set) var catalogs: [SourceID: [SourceTag]] = [:]
    private(set) var tagFailures: [SourceID: String] = [:]
    private(set) var malGenres: [SourceTag] = []
    private(set) var tags: [MergedTag] = []
    private(set) var loadingTags = false

    // Filters (saved between launches)
    var include: Set<String> = [] { didSet { saveFilters() } }
    var exclude: Set<String> = [] { didSet { saveFilters() } }
    var sort: BrowseSort = .popular { didSet { saveFilters() } }

    // Results
    private(set) var results: [ChapterService.SearchResult] = []
    private(set) var rated: [RatedManga] = []
    private(set) var failures: [SourceID: String] = [:]
    private(set) var skipped: [SourceID: String] = [:]
    private(set) var ignoredForRating: [String] = []
    private(set) var loading = false
    private(set) var hasMore = false
    private(set) var ratingError: String?
    private(set) var loadedOnce = false

    private var sources: [SourceID] = []
    private var plans: [SourceID: Plan] = [:]
    private var pages: [SourceID: Int] = [:]
    private var seen: [SourceID: Set<String>] = [:]
    private var exhausted: Set<SourceID> = []
    private var malPage = 0
    private var allowAdult = false
    private var generation = 0

    init() { loadFilters() }

    func state(of key: String) -> TagState {
        include.contains(key) ? .include : exclude.contains(key) ? .exclude : .none
    }

    /// MangaDex-style tap: off → include → exclude → off.
    func cycle(_ key: String) {
        switch state(of: key) {
        case .none: include.insert(key)
        case .include: include.remove(key); exclude.insert(key)
        case .exclude: exclude.remove(key)
        }
    }

    func clearTags() { include = []; exclude = [] }

    func name(of key: String) -> String {
        tags.first { $0.key == key }?.name ?? malGenres.first { $0.key == key }?.name ?? key
    }

    // MARK: Tag catalogs

    /// Loads each enabled site's tags (cached for three days) and merges them.
    func loadTags(sources: [SourceID], force: Bool = false) async {
        self.sources = sources
        loadingTags = true
        defer { loadingTags = false }
        let browsable = sources.compactMap { SourceRegistry.source($0) as? any TagBrowsable }
        let fetched = await withTaskGroup(of: (SourceID, Result<[SourceTag], Error>).self) { group in
            for src in browsable {
                group.addTask {
                    if !force, let cached = TagCache.load(src.id) { return (src.id, .success(cached)) }
                    do {
                        let t = try await src.fetchTags()
                        if t.isEmpty { throw SourceError.parse("genre list") }
                        TagCache.save(src.id, t)
                        return (src.id, .success(t))
                    } catch {
                        // A stale list beats none.
                        if let stale = TagCache.load(src.id, maxAge: .infinity) { return (src.id, .success(stale)) }
                        return (src.id, .failure(error))
                    }
                }
            }
            group.addTask {
                if !force, let cached = TagCache.load("mal") { return ("mal", .success(cached)) }
                do {
                    let g = try await MyAnimeList.genres()
                    TagCache.save("mal", g)
                    return ("mal", .success(g))
                } catch {
                    return ("mal", .failure(error))
                }
            }
            var out: [SourceID: Result<[SourceTag], Error>] = [:]
            for await (id, r) in group { out[id] = r }
            return out
        }
        var cats: [SourceID: [SourceTag]] = [:]
        var fails: [SourceID: String] = [:]
        for (id, r) in fetched {
            switch r {
            case .success(let t): if id == "mal" { malGenres = t } else { cats[id] = t }
            case .failure(let e): if id != "mal" { fails[id] = e.localizedDescription }
            }
        }
        catalogs = cats
        tagFailures = fails
        tags = TagMerger.merge(cats, order: sources)
    }

    // MARK: Browsing

    private struct Plan {
        var include: [SourceTag]
        var exclude: [SourceTag]
        var postInclude: Set<String>
        var postExclude: Set<String>
    }

    /// Starts a fresh browse with the current tags and sort.
    func reload(sources: [SourceID], allowAdult: Bool) async {
        generation += 1
        self.sources = sources
        self.allowAdult = allowAdult
        results = []
        rated = []
        failures = [:]
        skipped = [:]
        plans = [:]
        pages = [:]
        seen = [:]
        exhausted = []
        malPage = 0
        ratingError = nil
        ignoredForRating = []
        loading = false
        loadedOnce = true

        if sort == .rating {
            let malKeys = Set(malGenres.map(\.key))
            ignoredForRating = (include.union(exclude)).filter { !malKeys.contains($0) }.map(name(of:)).sorted()
            hasMore = true
        } else {
            for id in sources {
                guard let src = SourceRegistry.source(id) as? any TagBrowsable else { continue }
                guard let catalog = catalogs[id] else {
                    if tagFailures[id] != nil { skipped[id] = "Its tag list didn't load." }
                    continue
                }
                switch plan(src.tagCapabilities, catalog: catalog) {
                case .success(let p): plans[id] = p
                case .failure(let reason): skipped[id] = reason.message
                }
            }
            hasMore = !plans.isEmpty
        }
        await loadMore()
    }

    private struct SkipReason: Error { var message: String }

    private func plan(_ caps: TagCapabilities, catalog: [SourceTag]) -> Result<Plan, SkipReason> {
        let byKey = Dictionary(catalog.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var inc: [SourceTag] = []
        for k in include.sorted() {
            guard let t = byKey[k] else { return .failure(SkipReason(message: "No \(name(of: k)) tag on this site.")) }
            inc.append(t)
        }
        var postInclude = Set<String>()
        if caps.include == .single && inc.count > 1 {
            guard caps.resultsListTags else { return .failure(SkipReason(message: "Can only filter by one tag at a time.")) }
            postInclude = Set(inc.dropFirst().map(\.key))
            inc = [inc[0]]
        }
        let exc = exclude.sorted().compactMap { byKey[$0] }
        var postExclude = Set<String>()
        if !caps.exclude {
            if caps.resultsListTags {
                postExclude = exclude
            } else if !exc.isEmpty {
                return .failure(SkipReason(message: "Can't leave out tags."))
            }
        }
        return .success(Plan(include: inc, exclude: caps.exclude ? exc : [], postInclude: postInclude, postExclude: postExclude))
    }

    /// Fetches the next page from every site that still has more.
    func loadMore() async {
        guard !loading, hasMore else { return }
        loading = true
        let gen = generation
        if sort == .rating {
            await loadRated(gen)
        } else {
            await loadSources(gen)
        }
        if gen == generation { loading = false }
    }

    private func loadSources(_ gen: Int) async {
        let active = sources.filter { plans[$0] != nil && !exhausted.contains($0) }
        let sort = self.sort
        let jobs: [(SourceID, any TagBrowsable, Plan, Int)] = active.compactMap { id in
            guard let src = SourceRegistry.source(id) as? any TagBrowsable, let p = plans[id] else { return nil }
            return (id, src, p, (pages[id] ?? 0) + 1)
        }
        let fetched = await withTaskGroup(of: (SourceID, Result<[BrowseHit], Error>).self) { group in
            for (id, src, p, page) in jobs {
                group.addTask {
                    do { return (id, .success(try await src.browse(include: p.include, exclude: p.exclude, sort: sort, page: page))) }
                    catch { return (id, .failure(error)) }
                }
            }
            var out: [SourceID: Result<[BrowseHit], Error>] = [:]
            for await (id, r) in group { out[id] = r }
            return out
        }
        guard gen == generation else { return }
        for id in active {
            switch fetched[id] {
            case .success(let hits):
                pages[id, default: 0] += 1
                let fresh = hits.filter { seen[id, default: []].insert($0.manga.ref).inserted }
                if fresh.isEmpty { exhausted.insert(id); continue }
                let p = plans[id]!
                for h in fresh where keep(h, p) { ChapterService.add(h.manga, to: &results) }
            case .failure(let e):
                failures[id] = e.localizedDescription
                exhausted.insert(id)
            case nil:
                exhausted.insert(id)
            }
        }
        hasMore = sources.contains { plans[$0] != nil && !exhausted.contains($0) }
    }

    private func keep(_ h: BrowseHit, _ p: Plan) -> Bool {
        guard let names = h.tagNames else { return true }
        let keys = Set(names.map(TagMerger.key))
        return p.postInclude.isSubset(of: keys) && p.postExclude.isDisjoint(with: keys)
    }

    private func loadRated(_ gen: Int) async {
        let byKey = Dictionary(malGenres.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        let inc = include.compactMap { byKey[$0] }
        let exc = exclude.compactMap { byKey[$0] }
        do {
            let page = try await MyAnimeList.topRated(include: inc, exclude: exc, page: malPage + 1, sfw: !allowAdult)
            guard gen == generation else { return }
            malPage += 1
            let known = Set(rated.map(\.malID))
            rated += page.items.filter { !known.contains($0.malID) }
            hasMore = page.hasNext
        } catch {
            guard gen == generation else { return }
            ratingError = error.localizedDescription
            hasMore = false
        }
    }

    /// Finds a MyAnimeList title on the enabled sites and returns its merged result, if any site has it.
    func findOnSources(_ m: RatedManga) async -> [SourceManga]? {
        var queries = [m.title]
        if let en = m.englishTitle, en != m.title { queries.append(en) }
        for q in queries {
            let (found, _) = await ChapterService.search(q, sources: sources)
            if let hit = found.first(where: { TitleMatcher.matches($0.links.flatMap { [$0.title] + $0.altTitles }, m.allTitles) }) {
                return hit.links
            }
        }
        return nil
    }

    // MARK: Saving filters

    private func saveFilters() {
        let d = UserDefaults.standard
        d.set(Array(include), forKey: "discover.include")
        d.set(Array(exclude), forKey: "discover.exclude")
        d.set(sort.rawValue, forKey: "discover.sort")
    }

    private func loadFilters() {
        let d = UserDefaults.standard
        include = Set(d.stringArray(forKey: "discover.include") ?? [])
        exclude = Set(d.stringArray(forKey: "discover.exclude") ?? [])
        sort = d.string(forKey: "discover.sort").flatMap(BrowseSort.init(rawValue:)) ?? .popular
    }
}

/// Each site's tag list, kept for a few days so the tag sheet opens instantly.
enum TagCache {
    private struct Entry: Codable { var date: Date; var tags: [SourceTag] }

    static func load(_ id: String, maxAge: TimeInterval = 3 * 86400) -> [SourceTag]? {
        guard let data = UserDefaults.standard.data(forKey: "tags." + id),
              let e = try? JSONDecoder().decode(Entry.self, from: data),
              Date().timeIntervalSince(e.date) < maxAge, !e.tags.isEmpty else { return nil }
        return e.tags
    }

    static func save(_ id: String, _ tags: [SourceTag]) {
        if let data = try? JSONEncoder().encode(Entry(date: Date(), tags: tags)) {
            UserDefaults.standard.set(data, forKey: "tags." + id)
        }
    }
}

// MARK: - MyAnimeList (through the free Jikan API, no account needed)

struct RatedManga: Identifiable, Hashable {
    var malID: Int
    var title: String
    var englishTitle: String?
    var allTitles: [String]
    var coverURL: URL?
    var score: Double?
    var type: String?
    var id: Int { malID }
}

enum MyAnimeList {
    private static let api = "https://api.jikan.moe/v4"

    static func genres() async throws -> [SourceTag] {
        let r = try await get(JKList<JKGenre>.self, HTTP.url(api + "/genres/manga"))
        return r.data.map { SourceTag(source: "mal", value: String($0.mal_id), name: $0.name) }
    }

    static func topRated(include: [String], exclude: [String], page: Int, sfw: Bool) async throws -> (items: [RatedManga], hasNext: Bool) {
        var q: [(String, String)] = [("order_by", "score"), ("sort", "desc"), ("min_score", "1"), ("page", String(page)), ("limit", "25")]
        if !include.isEmpty { q.append(("genres", include.joined(separator: ","))) }
        if !exclude.isEmpty { q.append(("genres_exclude", exclude.joined(separator: ","))) }
        if sfw { q.append(("sfw", "true")) }
        let r = try await get(JKList<JKManga>.self, HTTP.url(api + "/manga", q))
        let items = r.data.filter { !["Light Novel", "Novel"].contains($0.type ?? "") }.map { m in
            var titles = [m.title] + (m.title_synonyms ?? []) + (m.titles ?? []).map(\.title)
            if let e = m.title_english { titles.append(e) }
            if let j = m.title_japanese { titles.append(j) }
            let img = m.images?.jpg?.large_image_url ?? m.images?.jpg?.image_url
            return RatedManga(malID: m.mal_id, title: m.title, englishTitle: m.title_english, allTitles: titles,
                              coverURL: img.flatMap(URL.init(string:)), score: m.score, type: m.type)
        }
        return (items, r.pagination?.has_next_page ?? false)
    }

    /// Jikan allows about 3 requests a second; wait and retry once when it says slow down.
    private static func get<T: Decodable>(_ type: T.Type, _ url: URL) async throws -> T {
        do {
            return try await HTTP.json(type, url)
        } catch HTTPError.status(429, _) {
            try await Task.sleep(nanoseconds: 1_500_000_000)
            return try await HTTP.json(type, url)
        }
    }

    private struct JKList<T: Decodable>: Decodable {
        struct Pagination: Decodable { let has_next_page: Bool? }
        let data: [T]
        let pagination: Pagination?
    }

    private struct JKGenre: Decodable {
        let mal_id: Int
        let name: String
    }

    private struct JKManga: Decodable {
        struct Images: Decodable {
            struct JPG: Decodable { let image_url: String?; let large_image_url: String? }
            let jpg: JPG?
        }
        struct Title: Decodable { let title: String }
        let mal_id: Int
        let title: String
        let title_english: String?
        let title_japanese: String?
        let title_synonyms: [String]?
        let titles: [Title]?
        let images: Images?
        let score: Double?
        let type: String?
    }
}

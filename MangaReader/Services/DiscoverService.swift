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
    /// Content ratings to show. Only ratings turned on in Settings › Content count.
    var ratings: Set<ContentRating> = [.safe, .suggestive] { didSet { saveFilters() } }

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
    private var allowedRatings: Set<ContentRating> = [.safe, .suggestive]

    /// The ratings actually used: the chosen ones that Settings allows (all allowed ones if none are chosen).
    var effectiveRatings: Set<ContentRating> {
        let r = ratings.intersection(allowedRatings)
        return r.isEmpty ? allowedRatings : r
    }

    func toggle(_ r: ContentRating) {
        if ratings.contains(r) { ratings.remove(r) } else { ratings.insert(r) }
    }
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

    private var tagGeneration = 0
    private var tagTask: Task<Void, Never>?

    /// Loads each enabled site's tags and waits for all of them.
    func loadTags(sources: [SourceID], force: Bool = false) async {
        await startTags(sources: sources, force: force).value
    }

    /// Starts loading each enabled site's tags (cached for three days). Each site's list is merged in as soon as it arrives.
    @discardableResult
    func startTags(sources: [SourceID], force: Bool = false) -> Task<Void, Never> {
        self.sources = sources
        tagGeneration += 1
        let g = tagGeneration
        let ids = sources.filter { SourceRegistry.source($0) is any TagBrowsable }
        catalogs = catalogs.filter { ids.contains($0.key) }
        tagFailures = [:]
        tags = TagMerger.merge(catalogs, order: sources)
        loadingTags = true
        let task = Task {
            // One task per site, all on the main actor; only the network/parsing work runs elsewhere.
            var jobs: [Task<Void, Never>] = ids.map { id in
                Task {
                    let r = await DiscoverFetch.tags(id, force: force)
                    guard g == self.tagGeneration else { return }
                    switch r {
                    case .success(let t): self.catalogs[id] = t; self.tagFailures[id] = nil
                    case .failure(let e): self.tagFailures[id] = e.localizedDescription
                    }
                    self.tags = TagMerger.merge(self.catalogs, order: self.sources)
                }
            }
            jobs.append(Task {
                if case .success(let t) = await DiscoverFetch.malGenres(force: force), g == self.tagGeneration {
                    self.malGenres = t
                }
            })
            for j in jobs { await j.value }
            if g == self.tagGeneration { self.loadingTags = false }
        }
        tagTask = task
        return task
    }

    // MARK: Browsing

    private struct Plan {
        var include: [SourceTag]
        var exclude: [SourceTag]
        var postInclude: Set<String>
        var postExclude: Set<String>
        /// Ratings to keep when the app rates results from their genres; nil = no check.
        var postRatings: Set<ContentRating>?
    }

    /// Starts a fresh browse with the current tags and sort.
    func reload(sources: [SourceID], allowed: Set<ContentRating>) async {
        generation += 1
        self.sources = sources
        self.allowedRatings = allowed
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

        let gen = generation
        if !(include.isEmpty && exclude.isEmpty), let tagTask {
            loading = true
            await tagTask.value
            guard gen == generation else { return }
            loading = false
        }

        if sort == .rating {
            let malKeys = Set(malGenres.map(\.key))
            ignoredForRating = (include.union(exclude)).filter { !malKeys.contains($0) }.map(name(of:)).sorted()
            hasMore = true
        } else {
            for id in sources {
                guard let src = SourceRegistry.source(id) as? any TagBrowsable else { continue }
                guard let catalog = catalogs[id] ?? (include.isEmpty && exclude.isEmpty ? [] : nil) else {
                    skipped[id] = "Its tag list didn't load."
                    continue
                }
                switch plan(src.tagCapabilities, catalog: catalog, adultSite: src.isAdult) {
                case .success(let p): plans[id] = p
                case .failure(let reason): skipped[id] = reason.message
                }
            }
            hasMore = !plans.isEmpty
        }
        await loadMore()
    }

    private struct SkipReason: Error { var message: String }

    private func plan(_ caps: TagCapabilities, catalog: [SourceTag], adultSite: Bool) -> Result<Plan, SkipReason> {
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
        var serverExclude = caps.exclude ? exc : []

        // Content ratings. MangaDex rates titles itself; elsewhere a title is rated from its genres.
        var postRatings: Set<ContentRating>?
        let eff = effectiveRatings
        let hidden = ContentRating.allCases.filter { !eff.contains($0) }
        if !caps.serverRatings && !hidden.isEmpty {
            let hiddenKeys = hidden.reduce(into: Set<String>()) { $0.formUnion($1.tagKeys) }
            if caps.resultsListTags {
                postRatings = eff
            } else if !eff.contains(.safe) && !adultSite {
                return .failure(SkipReason(message: "Can't pick out \(eff.sorted().map(\.label).joined(separator: "/")) titles."))
            } else if caps.exclude && eff.contains(.safe) {
                let ratingTags = catalog.filter { hiddenKeys.contains($0.key) }
                serverExclude += ratingTags.filter { t in !serverExclude.contains { $0.value == t.value } }
            } else if adultSite && hidden.contains(.pornographic) {
                return .failure(SkipReason(message: "Mostly 18+ titles, and it can't leave them out."))
            }
        }
        return .success(Plan(include: inc, exclude: serverExclude, postInclude: postInclude, postExclude: postExclude,
                             postRatings: postRatings))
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
        let ratingNames = effectiveRatings.sorted().map(\.rawValue)
        // Each site's page is added to the grid as soon as it arrives.
        let jobs: [Task<Void, Never>] = active.map { id in
            let p = plans[id]!
            let page = (pages[id] ?? 0) + 1
            return Task {
                let r = await DiscoverFetch.browse(id, include: p.include, exclude: p.exclude, sort: sort, page: page,
                                                   ratings: ratingNames)
                guard gen == self.generation else { return }
                switch r {
                case .success(let hits):
                    self.pages[id] = page
                    var seenHere = self.seen[id] ?? []
                    let fresh = hits.filter { seenHere.insert($0.manga.ref).inserted }
                    self.seen[id] = seenHere
                    if fresh.isEmpty { self.exhausted.insert(id); return }
                    for h in fresh where self.keep(h, p) { ChapterService.add(h.manga, to: &self.results) }
                case .failure(let e):
                    self.failures[id] = e.localizedDescription
                    self.exhausted.insert(id)
                }
            }
        }
        for j in jobs { await j.value }
        guard gen == generation else { return }
        hasMore = sources.contains { plans[$0] != nil && !exhausted.contains($0) }
    }

    private func keep(_ h: BrowseHit, _ p: Plan) -> Bool {
        guard let names = h.tagNames else { return true }
        let keys = Set(names.map(TagMerger.key))
        if let allowed = p.postRatings, !allowed.contains(ContentRating.from(tagKeys: keys)) { return false }
        return p.postInclude.isSubset(of: keys) && p.postExclude.isDisjoint(with: keys)
    }

    private func loadRated(_ gen: Int) async {
        let byKey = Dictionary(malGenres.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        let inc = include.compactMap { byKey[$0] }
        let exc = exclude.compactMap { byKey[$0] }
        do {
            let page = try await DiscoverFetch.rated(include: inc, exclude: exc, page: malPage + 1, sfw: effectiveRatings.isDisjoint(with: [.erotica, .pornographic]))
            guard gen == generation else { return }
            malPage += 1
            let known = Set(rated.map(\.malID))
            rated += page.items.filter { !known.contains($0.malID) }
            MALRatings.shared.remember(page.items)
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
            var found: [ChapterService.SearchResult] = []
            let jobs = sources.map { id in Task { await ChapterService.searchOne(id, q) } }
            for j in jobs {
                if case .success(let list) = await j.value { for x in list { ChapterService.add(x, to: &found) } }
            }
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
        d.set(ratings.map(\.rawValue), forKey: "discover.ratings")
    }

    private func loadFilters() {
        let d = UserDefaults.standard
        include = Set(d.stringArray(forKey: "discover.include") ?? [])
        exclude = Set(d.stringArray(forKey: "discover.exclude") ?? [])
        sort = d.string(forKey: "discover.sort").flatMap(BrowseSort.init(rawValue:)) ?? .popular
        if let r = d.stringArray(forKey: "discover.ratings") { ratings = Set(r.compactMap(ContentRating.init(rawValue:))) }
    }
}

/// The network and parsing side of Discover. Nothing here touches the model, so it is safe off the main actor.
enum DiscoverFetch {
    /// How long one site gets before it's skipped.
    static let timeout: Double = 12

    static func tags(_ id: SourceID, force: Bool) async -> Result<[SourceTag], Error> {
        guard let src = SourceRegistry.source(id) as? any TagBrowsable else { return .success([]) }
        if !force, let cached = TagCache.load(id) { return .success(cached) }
        do {
            let t = try await withTimeout(timeout) { try await src.fetchTags() }
            if t.isEmpty { throw SourceError.parse("genre list") }
            TagCache.save(id, t)
            return .success(t)
        } catch {
            // A stale list beats none.
            if let stale = TagCache.load(id, maxAge: .infinity) { return .success(stale) }
            return .failure(error)
        }
    }

    static func malGenres(force: Bool) async -> Result<[SourceTag], Error> {
        if !force, let cached = TagCache.load("mal") { return .success(cached) }
        do {
            let g = try await withTimeout(timeout) { try await MyAnimeList.genres() }
            TagCache.save("mal", g)
            return .success(g)
        } catch {
            if let stale = TagCache.load("mal", maxAge: .infinity) { return .success(stale) }
            return .failure(error)
        }
    }

    static func browse(_ id: SourceID, include: [SourceTag], exclude: [SourceTag], sort: BrowseSort, page: Int,
                       ratings: [String]) async -> Result<[BrowseHit], Error> {
        guard let src = SourceRegistry.source(id) as? any TagBrowsable else { return .success([]) }
        do {
            return .success(try await withTimeout(timeout) {
                try await src.browse(include: include, exclude: exclude, sort: sort, page: page, ratings: ratings)
            })
        } catch {
            return .failure(error)
        }
    }

    static func rated(include: [String], exclude: [String], page: Int, sfw: Bool) async throws -> (items: [RatedManga], hasNext: Bool) {
        try await withTimeout(15) { try await MyAnimeList.topRated(include: include, exclude: exclude, page: page, sfw: sfw) }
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
    /// From MyAnimeList's genres: Hentai = R18, Erotica = Mature, Ecchi = Ecchi, otherwise Safe.
    var contentRating: ContentRating?
    var id: Int { malID }
}

enum MyAnimeList {
    /// Tenrai serves MyAnimeList data in the Jikan v4 format. The public Jikan API (api.jikan.moe)
    /// shut down on 2026-10-01, which is why scores had stopped appearing.
    private static let api = "https://api.tenrai.org/v1"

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
        let items = r.data.filter { !["Light Novel", "Novel"].contains($0.type ?? "") }.map(rated)
        return (items, r.pagination?.has_next_page ?? false)
    }

    /// Title search, best matches first. A 429 (slow down) is passed on to the caller.
    static func search(_ title: String) async throws -> [RatedManga] {
        // Most-read first, so the main series beats its spin-offs and side stories.
        let q: [(String, String)] = [("q", title), ("limit", "15"), ("order_by", "members"), ("sort", "desc")]
        let r = try await HTTP.json(JKList<JKManga>.self, HTTP.url(api + "/manga", q))
        return r.data.map(rated)
    }

    /// Everything MyAnimeList lists for a person (author or artist), most popular first.
    static func works(byPerson name: String) async throws -> [RatedManga] {
        let people = try await HTTP.json(JKList<JKPerson>.self,
                                         HTTP.url(api + "/people", [("q", name), ("limit", "10"), ("order_by", "favorites"), ("sort", "desc")]))
        // MyAnimeList writes "Oda, Eiichiro"; compare the words, in any order.
        func words(_ s: String) -> [String] {
            s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).sorted()
        }
        let want = words(name)
        guard let person = people.data.first(where: { words($0.name) == want }) else { return [] }
        let r = try await HTTP.json(JKList<JKWork>.self, URL(string: "\(api)/people/\(person.mal_id)/manga")!)
        var seen = Set<Int>()
        return r.data.compactMap { w in
            guard seen.insert(w.manga.mal_id).inserted else { return nil }
            let img = w.manga.images?.jpg?.large_image_url ?? w.manga.images?.jpg?.image_url
            return RatedManga(malID: w.manga.mal_id, title: w.manga.title, englishTitle: nil, allTitles: [w.manga.title],
                              coverURL: img.flatMap(URL.init(string:)), score: nil, type: nil, contentRating: nil)
        }
    }

    private struct JKPerson: Decodable { let mal_id: Int; let name: String }
    private struct JKWork: Decodable {
        struct Entry: Decodable { let mal_id: Int; let title: String; let images: JKManga.Images? }
        let manga: Entry
    }

    /// One manga by its MyAnimeList id. A 429 (slow down) is passed on to the caller.
    static func manga(id: Int) async throws -> RatedManga {
        let r = try await HTTP.json(JKOne<JKManga>.self, URL(string: "\(api)/manga/\(id)")!)
        return rated(r.data)
    }

    private struct JKOne<T: Decodable>: Decodable { let data: T }

    private static func rated(_ m: JKManga) -> RatedManga {
        var titles = [m.title] + (m.title_synonyms ?? []) + (m.titles ?? []).map(\.title)
        if let e = m.title_english { titles.append(e) }
        if let j = m.title_japanese { titles.append(j) }
        let img = m.images?.jpg?.large_image_url ?? m.images?.jpg?.image_url
        return RatedManga(malID: m.mal_id, title: m.title, englishTitle: m.title_english, allTitles: titles,
                          coverURL: img.flatMap(URL.init(string:)), score: m.score, type: m.type,
                          contentRating: level(m))
    }

    private static func level(_ m: JKManga) -> ContentRating {
        let names = (m.genres ?? []) + (m.explicit_genres ?? []) + (m.themes ?? [])
        let keys = Set(names.map { TagMerger.key($0.name) })
        if keys.contains("hentai") { return .pornographic }
        if keys.contains("erotica") { return .erotica }
        if keys.contains("ecchi") { return .suggestive }
        return .safe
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
        let genres: [Named]?
        let explicit_genres: [Named]?
        let themes: [Named]?
    }

    private struct Named: Decodable { let name: String }
}

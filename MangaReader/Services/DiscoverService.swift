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

    init() { loadFilters(); loadPresets() }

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
    }

    /// Original languages to show (Japanese ≈ manga, Korean ≈ manhwa, Chinese ≈ manhua).
    var languages: Set<OriginalLanguage> = Set(OriginalLanguage.allCases) { didSet { saveFilters() } }

    func toggle(_ l: OriginalLanguage) {
        if languages.contains(l) { languages.remove(l) } else { languages.insert(l) }
        if languages.isEmpty { languages = Set(OriginalLanguage.allCases) }
    }

    /// Every result from the sites, in arrival order; `visible` is what the filters let through.
    private var found: [ChapterService.SearchResult] = []
    /// Tag keys each site result is known to have: the genres it listed, plus the tags the site filtered by.
    private var listedTags: [String: Set<String>] = [:]
    private var serverTags: [String: Set<String>] = [:]
    /// Sites still loading a page, for "Waiting on…".
    private(set) var waitingOn: Set<SourceID> = []

    struct Shown: Identifiable {
        var result: ChapterService.SearchResult
        /// Content level: MangaDex's when known, otherwise guessed from genres.
        var level: ContentRating?
        /// Why the card carries a "?": each thing that couldn't be confirmed. Empty = no "?".
        var doubts: [String]
        var id: String { result.id }
    }

    /// Results that pass the filters, judged on everything every source (and lookup) says about each manga.
    var visible: [Shown] {
        found.compactMap { r in
            let a = assess(r)
            switch a.verdict {
            case .show: return Shown(result: r, level: a.level, doubts: a.doubts)
            case .hide, .checking: return nil
            }
        }
    }

    /// How many results are held back while their tags are looked up.
    var checkingCount: Int { found.filter { assess($0).verdict == .checking }.count }

    private var needTags: Bool { !include.isEmpty || !exclude.isEmpty }
    private var needLevel: Bool { effectiveRatings.count < ContentRating.allCases.count }
    private var needLanguage: Bool { languages.count < OriginalLanguage.allCases.count }

    private enum Verdict { case show, hide, checking }
    private struct Assessment {
        var verdict: Verdict
        var level: ContentRating?
        var doubts: [String] = []
    }

    private func assess(_ r: ChapterService.SearchResult) -> Assessment {
        var tags = Set<String>(), guaranteed = Set<String>()
        var haveTags = false
        var lang: OriginalLanguage?
        var mdLevel: ContentRating?
        var siteLevel: ContentRating?
        for l in r.links {
            if let t = listedTags[l.id] { tags.formUnion(t); haveTags = true }
            if let t = serverTags[l.id] { guaranteed.formUnion(t) }
            if lang == nil { lang = OriginalLanguage.from(code: l.originalLanguage) }
            if let c = l.contentRating.flatMap(ContentRating.init(rawValue:)) {
                if l.source == "mangadex" { mdLevel = c } else { siteLevel = max(siteLevel ?? c, c) }
            }
        }
        let hasMangaDex = r.links.contains { $0.source == "mangadex" }
        let titles = r.links.flatMap { [$0.title] + $0.altTitles }
        let facts = FactsStore.shared.facts(for: titles)
        let pending = facts == nil && FactsStore.shared.isPending(titles)
        if let f = facts, f.found {
            tags.formUnion(f.tags)
            haveTags = true
            if lang == nil { lang = f.language }
            if let c = f.level {
                if f.fromMangaDex == true { mdLevel = mdLevel ?? c } else { siteLevel = max(siteLevel ?? c, c) }
            }
        }
        if lang == nil, haveTags { lang = OriginalLanguage.from(tagKeys: tags) }

        // MangaDex's rating always wins. Genres only decide when MangaDex has no entry.
        let level: ContentRating
        var guessed = false
        if let mdLevel {
            level = mdLevel
        } else {
            level = max(siteLevel ?? .safe, ContentRating.from(tagKeys: tags))
            guessed = true
        }

        var doubts: [String] = []
        if needTags {
            if haveTags {
                if !tags.isDisjoint(with: exclude) { return Assessment(verdict: .hide, level: level) }
                if !include.isSubset(of: tags.union(guaranteed)) { return Assessment(verdict: .hide, level: level) }
            } else {
                doubts.append("Tags unknown: its sites don't list genres, and it wasn't found on MangaDex or MyAnimeList, so your tag filters couldn't be checked.")
            }
        }
        if needLevel && !effectiveRatings.contains(level) { return Assessment(verdict: .hide, level: level) }
        if needLanguage {
            if let lang {
                if !languages.contains(lang) { return Assessment(verdict: .hide, level: level) }
            } else {
                doubts.append("Original language unknown, so the language filter couldn't be checked.")
            }
        }
        if guessed && !hasMangaDex && (facts == nil || facts?.fromMangaDex != true) {
            // Still looking it up on MangaDex: hold it back if the level filter matters.
            if pending && needLevel { return Assessment(verdict: .checking, level: level) }
            doubts.append(haveTags || siteLevel != nil
                ? "Content level \(level.label) is a guess from site genres: not found on MangaDex."
                : "Content level unknown: not found on MangaDex and its sites list no genres.")
        }
        if !doubts.isEmpty && pending && (needTags || needLanguage) {
            return Assessment(verdict: .checking, level: level)
        }
        return Assessment(verdict: .show, level: level, doubts: doubts)
    }

    /// Starts a fresh browse with the current tags and sort.
    func reload(sources: [SourceID], allowed: Set<ContentRating>) async {
        generation += 1
        self.sources = sources
        self.allowedRatings = allowed
        found = []
        listedTags = [:]
        serverTags = [:]
        waitingOn = []
        FactsStore.shared.clearQueue()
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
                guard SourceRegistry.source(id) is any TagBrowsable,
                      let src = SourceRegistry.source(id) as? any TagBrowsable else { continue }
                guard let catalog = catalogs[id] ?? (include.isEmpty && exclude.isEmpty ? [] : nil) else {
                    skipped[id] = "Its tag list didn't load."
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

    /// What to ask each site for. Exclusions, content levels and languages are checked afterwards on
    /// the pooled tags, so a site only needs to be skipped when it can't have the required tags at all.
    private func plan(_ caps: TagCapabilities, catalog: [SourceTag]) -> Result<Plan, SkipReason> {
        let byKey = Dictionary(catalog.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var inc: [SourceTag] = []
        for k in include.sorted() {
            guard let t = byKey[k] else { return .failure(SkipReason(message: "No \(name(of: k)) tag on this site.")) }
            inc.append(t)
        }
        if caps.include == .single && inc.count > 1 { inc = [inc[0]] }
        let exc = caps.exclude ? exclude.sorted().compactMap { byKey[$0] } : []
        return .success(Plan(include: inc, exclude: exc))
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
        // MangaDex can filter by original language itself, unless "Other" is wanted (it can't list those).
        let languageCodes = needLanguage && !languages.contains(.other) ? languages.sorted().flatMap(\.mangaDexCodes) : []
        waitingOn.formUnion(active)
        // Each site's page is added to the grid as soon as it arrives.
        let jobs: [Task<Void, Never>] = active.map { id in
            let p = plans[id]!
            let page = (pages[id] ?? 0) + 1
            return Task {
                let r = await DiscoverFetch.browse(id, include: p.include, exclude: p.exclude, sort: sort, page: page,
                                                   ratings: ratingNames, languages: languageCodes)
                guard gen == self.generation else { return }
                self.waitingOn.remove(id)
                switch r {
                case .success(let hits):
                    self.pages[id] = page
                    var seenHere = self.seen[id] ?? []
                    let fresh = hits.filter { seenHere.insert($0.manga.ref).inserted }
                    self.seen[id] = seenHere
                    if fresh.isEmpty { self.exhausted.insert(id); return }
                    let required = Set(p.include.map(\.key))
                    for h in fresh {
                        if let names = h.tagNames { self.listedTags[h.manga.id] = Set(names.map(TagMerger.key)) }
                        self.serverTags[h.manga.id] = required
                        ChapterService.add(h.manga, to: &self.found)
                    }
                    self.lookUpUnknowns()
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

    /// Queues a MangaDex / MyAnimeList lookup for every result the filters can't judge yet.
    /// Looks up, on MangaDex (then MyAnimeList), every title that has no MangaDex copy among its sites,
    /// for its rating, tags and original language.
    private func lookUpUnknowns() {
        for r in found where !r.links.contains(where: { $0.source == "mangadex" }) {
            FactsStore.shared.want(r.links.flatMap { [$0.title] + $0.altTitles })
        }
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
            let langs = languages
            rated += page.items.filter { m in
                guard !known.contains(m.malID) else { return false }
                guard let l = OriginalLanguage.from(malType: m.type) else { return true }
                return langs.contains(l)
            }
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

    // MARK: Presets

    /// A named set of Discover filters.
    struct Preset: Codable, Identifiable, Hashable {
        var id = UUID()
        var name: String
        var include: [String]
        var exclude: [String]
        var ratings: [String]
        var languages: [String]
        var sort: String
    }

    private(set) var presets: [Preset] = [] { didSet { savePresets() } }

    func savePreset(named name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        let p = Preset(name: n, include: include.sorted(), exclude: exclude.sorted(),
                       ratings: ratings.map(\.rawValue).sorted(), languages: languages.map(\.rawValue).sorted(),
                       sort: sort.rawValue)
        // Saving under an existing name updates that preset.
        if let i = presets.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(n) == .orderedSame }) {
            presets[i] = Preset(id: presets[i].id, name: n, include: p.include, exclude: p.exclude,
                                ratings: p.ratings, languages: p.languages, sort: p.sort)
        } else {
            presets.append(p)
        }
    }

    func apply(_ p: Preset) {
        include = Set(p.include)
        exclude = Set(p.exclude)
        let r = Set(p.ratings.compactMap(ContentRating.init(rawValue:)))
        if !r.isEmpty { ratings = r }
        let l = Set(p.languages.compactMap(OriginalLanguage.init(rawValue:)))
        languages = l.isEmpty ? Set(OriginalLanguage.allCases) : l
        if let s = BrowseSort(rawValue: p.sort) { sort = s }
    }

    func rename(_ p: Preset, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, let i = presets.firstIndex(where: { $0.id == p.id }) else { return }
        presets[i].name = n
    }

    func deletePresets(at offsets: IndexSet) { presets.remove(atOffsets: offsets) }
    func movePresets(from: IndexSet, to: Int) { presets.move(fromOffsets: from, toOffset: to) }

    /// True when the current filters are exactly this preset's.
    func isCurrent(_ p: Preset) -> Bool {
        Set(p.include) == include && Set(p.exclude) == exclude && p.sort == sort.rawValue
            && Set(p.ratings) == Set(ratings.map(\.rawValue))
            && Set(p.languages.isEmpty ? OriginalLanguage.allCases.map(\.rawValue) : p.languages) == Set(languages.map(\.rawValue))
    }

    private func savePresets() {
        if let data = try? JSONEncoder().encode(presets) {
            UserDefaults.standard.set(data, forKey: "discover.presets")
        }
    }

    private func loadPresets() {
        if let data = UserDefaults.standard.data(forKey: "discover.presets"),
           let p = try? JSONDecoder().decode([Preset].self, from: data) {
            presets = p
        }
    }

    private func saveFilters() {
        let d = UserDefaults.standard
        d.set(Array(include), forKey: "discover.include")
        d.set(Array(exclude), forKey: "discover.exclude")
        d.set(sort.rawValue, forKey: "discover.sort")
        d.set(ratings.map(\.rawValue), forKey: "discover.ratings")
        d.set(languages.map(\.rawValue), forKey: "discover.languages")
    }

    private func loadFilters() {
        let d = UserDefaults.standard
        include = Set(d.stringArray(forKey: "discover.include") ?? [])
        exclude = Set(d.stringArray(forKey: "discover.exclude") ?? [])
        sort = d.string(forKey: "discover.sort").flatMap(BrowseSort.init(rawValue:)) ?? .popular
        if let r = d.stringArray(forKey: "discover.ratings") { ratings = Set(r.compactMap(ContentRating.init(rawValue:))) }
        if let l = d.stringArray(forKey: "discover.languages"), !l.isEmpty {
            languages = Set(l.compactMap(OriginalLanguage.init(rawValue:)))
        }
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
                       ratings: [String], languages: [String]) async -> Result<[BrowseHit], Error> {
        guard let src = SourceRegistry.source(id) as? any TagBrowsable else { return .success([]) }
        do {
            return .success(try await SourceStats.timed(id) {
                try await withTimeout(timeout) {
                    try await src.browse(include: include, exclude: exclude, sort: sort, page: page,
                                         ratings: ratings, languages: languages)
                }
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
    /// MyAnimeList genres, themes and demographics.
    var genreNames: [String] = []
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
                          contentRating: level(m),
                          genreNames: ((m.genres ?? []) + (m.explicit_genres ?? []) + (m.themes ?? []) + (m.demographics ?? [])).map(\.name))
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
        let demographics: [Named]?
    }

    private struct Named: Decodable { let name: String }
}

import Foundation

// Tag-based discovery. Each site that can list manga by genre adopts TagBrowsable.
// Tags from every enabled site are merged into one list: "Sci-Fi", "Science Fiction" and
// "sci fi" become one tag, and the browse screen sends each site its own version of it.

/// A tag as one site knows it.
struct SourceTag: Codable, Hashable {
    var source: SourceID
    /// The value the site expects in its query (an id, a slug or the name itself).
    var value: String
    var name: String
    /// MangaDex groups its tags into genre / theme / format / content.
    var group: String?

    var key: String { TagMerger.key(name) }
}

enum BrowseSort: String, Codable, CaseIterable, Identifiable {
    case popular, latest, newest, rating
    var id: String { rawValue }
    var label: String {
        switch self {
        case .popular: return "Popular"
        case .latest: return "Latest update"
        case .newest: return "Newly added"
        case .rating: return "Rating (MyAnimeList)"
        }
    }
}

/// Content levels Safe / Ecchi / Mature / R18, matching MangaDex's safe / suggestive / erotica /
/// pornographic ratings. Other sites are rated from their genres (Ecchi, Mature, Smut, Hentai…).
enum ContentRating: String, Codable, CaseIterable, Identifiable, Comparable {
    case safe, suggestive, erotica, pornographic
    var id: String { rawValue }
    var label: String {
        switch self {
        case .safe: return "Safe"
        case .suggestive: return "Ecchi"
        case .erotica: return "Mature"
        case .pornographic: return "R18"
        }
    }
    var detail: String {
        switch self {
        case .safe: return "No sexual content"
        case .suggestive: return "Fan service and ecchi (MangaDex: Suggestive)"
        case .erotica: return "Sexual content, no explicit sex (MangaDex: Erotica)"
        case .pornographic: return "Explicit sex, 18+ (MangaDex: Pornographic)"
        }
    }
    private var order: Int { Self.allCases.firstIndex(of: self)! }
    static func < (a: Self, b: Self) -> Bool { a.order < b.order }

    /// Tag keys that put a title in this rating on sites without real ratings.
    var tagKeys: Set<String> {
        switch self {
        case .safe: return []
        case .suggestive: return ["ecchi", "suggestive", "fanservice"]
        case .erotica: return ["mature", "erotica"]
        case .pornographic: return ["hentai", "smut", "adult", "pornographic", "porn", "18", "r18", "explicit"]
        }
    }

    /// Short card label.
    var badge: String { self == .pornographic ? "R18" : label }

    /// The best-known level for a manga: MangaDex's own rating first, else the strongest any site gave.
    static func of(_ links: [SourceManga]) -> ContentRating? {
        if let md = links.first(where: { $0.source == "mangadex" })?.contentRating.flatMap(ContentRating.init(rawValue:)) {
            return md
        }
        return links.compactMap { $0.contentRating.flatMap(ContentRating.init(rawValue:)) }.max()
    }

    /// The rating a title gets from its tags: the strongest one any tag implies.
    static func from(tagKeys keys: Set<String>) -> ContentRating {
        for r in allCases.reversed() where !r.tagKeys.isDisjoint(with: keys) { return r }
        return .safe
    }
}

struct TagCapabilities {
    enum Include { case single, multiple }
    var include: Include
    /// The site can leave out excluded tags itself.
    var exclude: Bool
    /// Result cards list their genres, so the app can filter what the site can't.
    var resultsListTags: Bool
    /// The site filters by content rating itself (MangaDex).
    var serverRatings = false
}

/// One manga from a browse page, with its genres when the page shows them.
struct BrowseHit {
    var manga: SourceManga
    var tagNames: [String]?
}

protocol TagBrowsable: MangaSource {
    var tagCapabilities: TagCapabilities { get }
    func fetchTags() async throws -> [SourceTag]
    /// `page` starts at 1. `sort` is never `.rating` (that sort comes from MyAnimeList).
    func browse(include: [SourceTag], exclude: [SourceTag], sort: BrowseSort, page: Int, ratings: [String], languages: [String]) async throws -> [BrowseHit]
}

// MARK: - Merging tags across sites

/// One tag in the merged list, with each site's version of it.
struct MergedTag: Identifiable, Hashable {
    var key: String
    var name: String
    var group: String
    var perSource: [SourceID: SourceTag]
    var id: String { key }
}

enum TagMerger {
    /// Names that mean the same thing on different sites, folded to one key.
    private static let synonyms: [String: String] = [
        "scifi": "scifi", "sciencefiction": "scifi", "sf": "scifi",
        "shonen": "shounen", "shoujo": "shoujo", "shojo": "shoujo",
        "shonenai": "boyslove", "shounenai": "boyslove", "bl": "boyslove", "yaoi": "boyslove", "boyslove": "boyslove", "boylove": "boyslove",
        "shojoai": "girlslove", "shoujoai": "girlslove", "gl": "girlslove", "yuri": "girlslove", "girlslove": "girlslove", "girllove": "girlslove",
        "oneshot": "oneshot", "oneshots": "oneshot",
        "school": "schoollife", "schoollife": "schoollife",
        "genderbender": "genderswap", "genderswap": "genderswap",
        "webtoon": "longstrip", "webtoons": "longstrip", "longstrip": "longstrip",
        "fullcolor": "fullcolor", "fullcolour": "fullcolor", "colored": "fullcolor", "coloured": "fullcolor",
        "4koma": "4koma", "yonkoma": "4koma",
        "magicalgirl": "magicalgirls", "magicalgirls": "magicalgirls", "mahoushoujo": "magicalgirls",
        "monstergirl": "monstergirls", "monstergirls": "monstergirls",
        "postapocalyptic": "postapocalyptic", "apocalypse": "postapocalyptic",
        "history": "historical", "historical": "historical",
        "sport": "sports", "sports": "sports",
        "superpower": "superpower", "superpowers": "superpower", "powers": "superpower",
        "martialart": "martialarts", "martialarts": "martialarts",
        "slice": "sliceoflife", "sliceoflife": "sliceoflife",
        "timetravel": "timetravel", "reincarnation": "reincarnation", "reincarnated": "reincarnation",
        "romcom": "romcom", "harem": "harem", "reverseharem": "reverseharem",
        "doujinshi": "doujinshi", "doujin": "doujinshi",
        "vampire": "vampires", "vampires": "vampires", "zombie": "zombies", "zombies": "zombies",
        "monster": "monsters", "monsters": "monsters", "ghost": "ghosts", "ghosts": "ghosts", "alien": "aliens", "aliens": "aliens",
        "demon": "demons", "demons": "demons", "videogame": "videogames", "videogames": "videogames", "game": "games",
    ]

    static func key(_ name: String) -> String {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: "and")
        let k = folded.lowercased().filter { $0.isLetter || $0.isNumber }
        return synonyms[k] ?? k
    }

    private static let groupOrder = ["genre", "theme", "format", "other", "content"]

    /// Sexual content, fetish and content-warning tags. They're gathered in their own group
    /// so they're easy to find and to leave out.
    static let contentKeys: Set<String> = {
        var k: Set<String> = [
            "gore", "sexualviolence", "nudity", "selfharm", "suicide", "drugs",
            "netorare", "ntr", "netori", "cheating", "infidelity", "incest", "milf", "dilf", "bdsm", "bondage",
            "femdom", "maledom", "futanari", "tentacles", "rape", "noncon", "nonconsensual", "dubcon",
            "lolicon", "shotacon", "loli", "shota", "nakadashi", "creampie", "bigbreasts", "bigboobs", "bigtits",
            "paizuri", "virgin", "uncensored", "censored", "sexualabuse", "exhibitionism", "ahegao", "anal",
            "oral", "blowjob", "threesome", "groupsex", "orgy", "masturbation", "pregnant", "pregnancy",
            "prostitution", "harassment", "voyeurism", "footjob", "feet", "lingerie", "swimsuit", "bikini",
            "omegaverse", "mindbreak", "mindcontrol", "hypnosis", "corruption", "blackmail", "humiliation",
            "slave", "slavery", "sexualcontent",
            "fanservice", "lewd", "softcore", "hardcore",
        ]
        for r in ContentRating.allCases { k.formUnion(r.tagKeys) }
        return k
    }()

    static func groupLabel(_ g: String) -> String {
        switch g {
        case "genre": return "Genres"
        case "theme": return "Themes"
        case "format": return "Format"
        case "content": return "Mature content & fetishes"
        default: return "Other tags"
        }
    }

    /// Merges every site's tags. Names come from the first site in `order` that has the tag,
    /// so MangaDex's spelling wins when it's enabled and first.
    static func merge(_ catalogs: [SourceID: [SourceTag]], order: [SourceID]) -> [MergedTag] {
        var merged: [String: MergedTag] = [:]
        for id in order {
            for t in catalogs[id] ?? [] {
                let k = t.key
                guard !k.isEmpty else { continue }
                if merged[k] == nil {
                    merged[k] = MergedTag(key: k, name: tidy(t.name), group: t.group ?? "", perSource: [:])
                }
                if merged[k]!.perSource[id] == nil { merged[k]!.perSource[id] = t }
                if merged[k]!.group.isEmpty, let g = t.group { merged[k]!.group = g }
            }
        }
        return merged.values.map { m in
            var m = m
            if contentKeys.contains(m.key) { m.group = "content" }
            if m.group.isEmpty { m.group = "other" }
            return m
        }
        .sorted { a, b in
            let ga = groupOrder.firstIndex(of: a.group) ?? 99, gb = groupOrder.firstIndex(of: b.group) ?? 99
            return ga == gb ? a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending : ga < gb
        }
    }

    private static func tidy(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // Sites often send all-lowercase slugs as names.
        if t == t.lowercased() { return t.replacingOccurrences(of: "-", with: " ").capitalized }
        return t
    }
}

// MARK: - Shared helpers for site implementations

enum TagParse {
    /// Turns a genre link like ".../manga-genre/slice-of-life/" into ("slice-of-life", "Slice of Life").
    static func slug(after marker: String, in href: String) -> String? {
        guard let r = href.range(of: marker) else { return nil }
        let rest = href[r.upperBound...]
        let s = rest.split(whereSeparator: { $0 == "/" || $0 == "?" || $0 == "#" }).first.map(String.init)
        guard let s, !s.isEmpty, s != "page" else { return nil }
        return s
    }

    static func dedupe(_ tags: [SourceTag]) -> [SourceTag] {
        var seen = Set<String>()
        return tags.filter { !$0.name.isEmpty && seen.insert($0.value).inserted }
    }

    /// "Action (1,234)" -> "Action"
    static func cleanName(_ s: String) -> String {
        s.replacingOccurrences(of: #"\s*\(?[0-9][0-9,.kK]*\)?\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

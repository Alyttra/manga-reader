import Foundation
import Observation

// Facts about a title that don't depend on which site it came from: its tags, original language and
// content level. Discover pools what every source says about a manga, and fills in titles that only
// came from tag-less sites by looking them up on MangaDex (tags, language) or MyAnimeList (type, genres).

/// Where a series comes from. Japanese ≈ manga, Korean ≈ manhwa, Chinese ≈ manhua.
enum OriginalLanguage: String, Codable, CaseIterable, Identifiable, Comparable {
    case japanese, korean, chinese, other
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var detail: String {
        switch self {
        case .japanese: return "Manga"
        case .korean: return "Manhwa, mostly long-strip webtoons"
        case .chinese: return "Manhua"
        case .other: return "Everything else (English, French, …)"
        }
    }
    private var order: Int { Self.allCases.firstIndex(of: self)! }
    static func < (a: Self, b: Self) -> Bool { a.order < b.order }

    /// MangaDex's language codes for this group; empty for "other", which can't be listed.
    var mangaDexCodes: [String] {
        switch self {
        case .japanese: return ["ja"]
        case .korean: return ["ko"]
        case .chinese: return ["zh", "zh-hk"]
        case .other: return []
        }
    }

    static func from(code: String?) -> OriginalLanguage? {
        guard let c = code?.lowercased(), !c.isEmpty else { return nil }
        if c.hasPrefix("ja") { return .japanese }
        if c.hasPrefix("ko") { return .korean }
        if c.hasPrefix("zh") { return .chinese }
        return .other
    }

    /// MyAnimeList's type field.
    static func from(malType: String?) -> OriginalLanguage? {
        switch malType?.lowercased() {
        case "manga", "one-shot", "doujinshi": return .japanese
        case "manhwa": return .korean
        case "manhua": return .chinese
        case "oel": return .other
        default: return nil
        }
    }

    /// From genre tags, when a site tags the Korean and Chinese titles it carries.
    static func from(tagKeys keys: Set<String>) -> OriginalLanguage? {
        if keys.contains("manhwa") || keys.contains("korean") { return .korean }
        if keys.contains("manhua") || keys.contains("chinese") { return .chinese }
        return nil
    }
}

/// What a lookup learned about one title.
struct TitleFacts: Codable {
    /// Merged tag keys (TagMerger.key).
    var tags: [String] = []
    var language: OriginalLanguage?
    var level: ContentRating?
    /// false = looked up but found nowhere.
    var found: Bool
    var date: Date
    /// true when the facts came from MangaDex, so its content level is authoritative.
    var fromMangaDex: Bool?
}

/// Lookups for titles that came only from sites without tags. One request at a time, paced for
/// MangaDex (a few per second) and Jikan (shared limit with the score badges), cached for two weeks.
@MainActor @Observable
final class FactsStore {
    static let shared = FactsStore()

    private(set) var facts: [String: TitleFacts] = [:]
    private var pending: [(key: String, titles: [String])] = []
    private var inFlight: String?
    private var pumping = false
    private var saveScheduled = false

    private static let defaultsKey = "titleFacts.v1"
    private static let maxAge: TimeInterval = 14 * 86400
    private static let missAge: TimeInterval = 86400

    init() { load() }

    /// Facts for a manga known by any of these titles.
    func facts(for titles: [String]) -> TitleFacts? {
        for t in titles {
            let k = TitleMatcher.normalize(t)
            if let f = facts[k], fresh(f) { return f }
        }
        return nil
    }

    /// True while a lookup for these titles is queued or running.
    func isPending(_ titles: [String]) -> Bool {
        guard let k = titles.first.map(TitleMatcher.normalize) else { return false }
        return inFlight == k || pending.contains { $0.key == k }
    }

    func want(_ titles: [String]) {
        guard facts(for: titles) == nil, let first = titles.first else { return }
        let k = TitleMatcher.normalize(first)
        guard !k.isEmpty, inFlight != k, !pending.contains(where: { $0.key == k }) else { return }
        pending.append((k, titles))
        pump()
    }

    /// Drops queued lookups (a new browse started).
    func clearQueue() { pending.removeAll() }

    private func fresh(_ f: TitleFacts) -> Bool {
        Date().timeIntervalSince(f.date) < (f.found ? Self.maxAge : Self.missAge)
    }

    private func pump() {
        guard !pumping else { return }
        pumping = true
        Task {
            while !self.pending.isEmpty {
                let next = self.pending.removeFirst()
                if self.facts(for: next.titles) != nil { continue }
                self.inFlight = next.key
                var result = await FactsLookup.mangaDex(next.titles)
                if result == nil {
                    await JikanPacer.shared.slot()
                    result = await FactsLookup.myAnimeList(next.titles)
                }
                self.inFlight = nil
                switch result {
                case .some(.some(let f)): self.facts[next.key] = f
                case .some(.none): self.facts[next.key] = TitleFacts(found: false, date: Date())
                case .none: break  // network trouble: try again next time it's needed
                }
                self.scheduleSave()
                try? await Task.sleep(for: .milliseconds(250))
            }
            self.pumping = false
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let stored = try? JSONDecoder().decode([String: TitleFacts].self, from: data) else { return }
        facts = stored.filter { fresh($0.value) }
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(5))
            self.saveScheduled = false
            if let data = try? JSONEncoder().encode(self.facts) {
                UserDefaults.standard.set(data, forKey: Self.defaultsKey)
            }
        }
    }
}

/// The network side of FactsStore. Each returns nil on network trouble, .some(nil) when nothing matched.
enum FactsLookup {
    static func mangaDex(_ titles: [String]) async -> TitleFacts?? {
        guard let q = titles.first else { return .some(nil) }
        var items: [(String, String)] = [("title", q), ("limit", "10"), ("order[relevance]", "desc")]
        items += ["safe", "suggestive", "erotica", "pornographic"].map { ("contentRating[]", $0) }
        do {
            let list = try await withTimeout(12) {
                try await HTTP.json(MDFactsList.self, HTTP.url("https://api.mangadex.org/manga", items),
                                    headers: ["User-Agent": "MangaReader-iPad/0.1"])
            }
            for m in list.data {
                let a = m.attributes
                let names = Array(a.title.values.values) + (a.altTitles ?? []).flatMap { $0.values.values }
                guard TitleMatcher.matches(names, titles) else { continue }
                let tags = (a.tags ?? []).compactMap { $0.attributes.name.values["en"] }.map(TagMerger.key)
                return .some(TitleFacts(tags: tags, language: OriginalLanguage.from(code: a.originalLanguage),
                                        level: a.contentRating.flatMap(ContentRating.init(rawValue:)), found: true, date: Date(), fromMangaDex: true))
            }
            return .some(nil)
        } catch {
            return nil
        }
    }

    static func myAnimeList(_ titles: [String]) async -> TitleFacts?? {
        guard let q = titles.first else { return .some(nil) }
        do {
            let items = try await withTimeout(12) { try await MyAnimeList.search(q) }
            guard let m = MALLookup.best(items, titles) else { return .some(nil) }
            var tags = Set(m.genreNames.map(TagMerger.key))
            let lang = OriginalLanguage.from(malType: m.type)
            // MyAnimeList has no Long Strip tag; Korean and Chinese comics nearly always are.
            if lang == .korean || lang == .chinese { tags.insert("longstrip") }
            return .some(TitleFacts(tags: Array(tags), language: lang, level: m.contentRating, found: true, date: Date(), fromMangaDex: false))
        } catch {
            return nil
        }
    }

    private struct Lenient: Decodable {
        let values: [String: String]
        init(from decoder: Decoder) throws {
            values = (try? decoder.singleValueContainer().decode([String: String].self)) ?? [:]
        }
    }
    private struct MDFactsList: Decodable { let data: [MDFacts] }
    private struct MDFacts: Decodable {
        struct Tag: Decodable { struct A: Decodable { let name: Lenient }; let attributes: A }
        struct A: Decodable {
            let title: Lenient
            let altTitles: [Lenient]?
            let originalLanguage: String?
            let contentRating: String?
            let tags: [Tag]?
        }
        let attributes: A
    }
}

/// Keeps every Jikan (MyAnimeList) request inside its limits: 3 a second and about 60 a minute.
@MainActor
final class JikanPacer {
    static let shared = JikanPacer()
    private var sent: [Date] = []

    func slot() async {
        while true {
            let now = Date()
            sent.removeAll { now.timeIntervalSince($0) > 60 }
            let lastSecond = sent.filter { now.timeIntervalSince($0) < 1 }.count
            if sent.count < 55 && lastSecond < 3 { break }
            try? await Task.sleep(for: .milliseconds(sent.count >= 55 ? 1000 : 350))
        }
        sent.append(Date())
    }
}

// MARK: - Site load times

/// How long each site takes to answer, from its last 20 requests, for Settings › Sources.
@MainActor @Observable
final class SourceStats {
    static let shared = SourceStats()

    enum Outcome: String, Codable { case ok, failed, timedOut }
    struct Sample: Codable { var seconds: Double; var outcome: Outcome }

    private(set) var samples: [SourceID: [Sample]] = [:]
    private var saveScheduled = false
    private static let defaultsKey = "sourceStats.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let s = try? JSONDecoder().decode([SourceID: [Sample]].self, from: data) {
            samples = s
        }
    }

    func record(_ id: SourceID, seconds: Double, outcome: Outcome) {
        var list = samples[id] ?? []
        list.append(Sample(seconds: seconds, outcome: outcome))
        if list.count > 20 { list.removeFirst(list.count - 20) }
        samples[id] = list
        guard !saveScheduled else { return }
        saveScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(5))
            self.saveScheduled = false
            if let data = try? JSONEncoder().encode(self.samples) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
        }
    }

    /// Typical (median) time of the answers that came back.
    func typicalSeconds(_ id: SourceID) -> Double? {
        let ok = (samples[id] ?? []).filter { $0.outcome == .ok }.map(\.seconds).sorted()
        return ok.isEmpty ? nil : ok[ok.count / 2]
    }

    func timeouts(_ id: SourceID) -> Int { (samples[id] ?? []).filter { $0.outcome == .timedOut }.count }
    func count(_ id: SourceID) -> Int { samples[id]?.count ?? 0 }

    /// "0.8 s typical · 2 of 20 timed out"
    func summary(_ id: SourceID) -> String? {
        guard count(id) > 0 else { return nil }
        var parts: [String] = []
        if let t = typicalSeconds(id) { parts.append(String(format: "%.1f s typical", t)) }
        let to = timeouts(id)
        if to > 0 { parts.append("\(to) of \(count(id)) timed out") }
        let failed = (samples[id] ?? []).filter { $0.outcome == .failed }.count
        if failed > 0 { parts.append("\(failed) failed") }
        return parts.joined(separator: " · ")
    }

    /// Slow = typically over 5 s or timing out a quarter of the time.
    func isSlow(_ id: SourceID) -> Bool {
        (typicalSeconds(id) ?? 0) > 5 || (count(id) >= 4 && timeouts(id) * 4 >= count(id))
    }

    /// Times one request and records it.
    nonisolated static func timed<T>(_ id: SourceID, _ work: () async throws -> T) async throws -> T {
        let start = Date()
        do {
            let v = try await work()
            let s = Date().timeIntervalSince(start)
            await SourceStats.shared.record(id, seconds: s, outcome: .ok)
            return v
        } catch {
            let s = Date().timeIntervalSince(start)
            await SourceStats.shared.record(id, seconds: s, outcome: error is TimeoutError ? .timedOut : .failed)
            throw error
        }
    }
}

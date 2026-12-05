import Foundation
import Observation
import SwiftUI

/// MyAnimeList scores for title cards, looked up lazily and cached on the device.
/// Titles with a MyAnimeList id (MangaDex lists one for most series) are fetched by id; others are
/// found by a title search. Requests stay inside the same conservative limits Jikan used (3 a second, 60 a minute), newest
/// card first, so the cards on screen fill in before ones you've scrolled past.
@MainActor @Observable
final class MALRatings {
    static let shared = MALRatings()

    /// Score by title key; -1 means MyAnimeList has no score (or no match) for it.
    private(set) var scores: [String: Double] = [:]
    /// Content level by title key, from MyAnimeList's genres.
    private(set) var levels: [String: ContentRating] = [:]
    /// Why a lookup came back empty, shown on the manga page.
    private(set) var problems: [String: String] = [:]

    private var dates: [String: Date] = [:]
    private var pending: [Request] = []
    private var inFlight: String?
    private var pumping = false
    private var saveScheduled = false
    private var sent: [Date] = []

    private struct Request { var key: String; var titles: [String]; var malID: Int? }

    // v3 drops misses cached while the old Jikan API was failing.
    private static let defaultsKey = "malRatings.v3"
    private static let scoreMaxAge: TimeInterval = 14 * 86400
    private static let missMaxAge: TimeInterval = 86400

    init() { load() }

    nonisolated static func key(_ title: String) -> String { TitleMatcher.normalize(title) }

    /// The cached score, if there is one. nil = unknown or MyAnimeList has none.
    func score(for title: String) -> Double? {
        guard let s = scores[Self.key(title)], s >= 0 else { return nil }
        return s
    }

    func level(for title: String) -> ContentRating? { levels[Self.key(title)] }

    /// What happened to the lookup, when there's no score to show.
    func problem(for title: String) -> String? {
        let k = Self.key(title)
        if let p = problems[k] { return p }
        if let s = scores[k], s < 0 { return "No MyAnimeList score found for this title." }
        if pending.contains(where: { $0.key == k }) || inFlight == k { return "Looking up the MyAnimeList score…" }
        return nil
    }

    /// Asks for a score; it arrives through `scores`.
    func want(_ title: String, altTitles: [String] = [], malID: Int? = nil) {
        let k = Self.key(title)
        guard !k.isEmpty, !isFresh(k), inFlight != k else { return }
        pending.removeAll { $0.key == k }
        pending.append(Request(key: k, titles: [title] + altTitles, malID: malID))
        pump()
    }

    /// A card left the screen before its turn: don't spend a request on it.
    func cancel(_ title: String) {
        let k = Self.key(title)
        pending.removeAll { $0.key == k }
    }

    /// Scores already known from a MyAnimeList list (the Discover rating sort).
    func remember(_ items: [RatedManga]) {
        for m in items {
            let s = m.score ?? -1
            for t in [m.title] + (m.englishTitle.map { [$0] } ?? []) {
                let k = Self.key(t)
                guard !k.isEmpty else { continue }
                scores[k] = s
                levels[k] = m.contentRating
                dates[k] = Date()
            }
        }
        scheduleSave()
    }

    private func isFresh(_ k: String) -> Bool {
        guard let s = scores[k], let d = dates[k] else { return false }
        return Date().timeIntervalSince(d) < (s >= 0 ? Self.scoreMaxAge : Self.missMaxAge)
    }

    /// Waits until another request fits in Jikan's limits.
    private func waitForSlot() async {
        while true {
            let now = Date()
            sent.removeAll { now.timeIntervalSince($0) > 60 }
            let lastSecond = sent.filter { now.timeIntervalSince($0) < 1 }.count
            if sent.count < 55 && lastSecond < 3 { break }
            try? await Task.sleep(for: .milliseconds(sent.count >= 55 ? 1000 : 350))
        }
        sent.append(Date())
    }

    private func pump() {
        guard !pumping else { return }
        pumping = true
        Task {
            var failuresInARow = 0
            while let next = self.pending.popLast() {
                if self.isFresh(next.key) { continue }
                await self.waitForSlot()
                self.inFlight = next.key
                let result = await MALLookup.score(titles: next.titles, malID: next.malID)
                self.inFlight = nil
                switch result {
                case .found(let s, let level):
                    failuresInARow = 0
                    self.scores[next.key] = s ?? -1
                    self.levels[next.key] = level
                    self.dates[next.key] = Date()
                    self.problems[next.key] = nil
                    self.scheduleSave()
                case .busy:
                    // Rate limited: put it back and pause.
                    self.pending.insert(next, at: 0)
                    try? await Task.sleep(for: .seconds(4))
                case .failed(let why):
                    failuresInARow += 1
                    self.problems[next.key] = "Couldn't reach MyAnimeList: \(why)"
                    // Network trouble: back off instead of burning through the queue.
                    if failuresInARow >= 3 { try? await Task.sleep(for: .seconds(10)) }
                }
            }
            self.pumping = false
        }
    }

    // MARK: Disk cache

    private struct Stored: Codable { var s: Double; var d: Date; var r: String? }

    private func load() {
        UserDefaults.standard.removeObject(forKey: "malRatings.v1")
        UserDefaults.standard.removeObject(forKey: "malRatings.v2")
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let stored = try? JSONDecoder().decode([String: Stored].self, from: data) else { return }
        for (k, v) in stored {
            scores[k] = v.s
            dates[k] = v.d
            levels[k] = v.r.flatMap(ContentRating.init(rawValue:))
        }
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(5))
            self.saveScheduled = false
            var out: [String: Stored] = [:]
            for (k, s) in self.scores { if let d = self.dates[k] { out[k] = Stored(s: s, d: d, r: self.levels[k]?.rawValue) } }
            if let data = try? JSONEncoder().encode(out) {
                UserDefaults.standard.set(data, forKey: Self.defaultsKey)
            }
        }
    }
}

/// The network side: fetch by MyAnimeList id when known, else search by title and match.
enum MALLookup {
    enum Outcome { case found(Double?, ContentRating?), busy, failed(String) }

    static func score(titles: [String], malID: Int?) async -> Outcome {
        do {
            if let malID {
                let m = try await withTimeout(12) { try await MyAnimeList.manga(id: malID) }
                return .found(m.score, m.contentRating)
            }
            guard let query = titles.first, !query.isEmpty else { return .found(nil, nil) }
            let items = try await withTimeout(12) { try await MyAnimeList.search(query) }
            let m = best(items, titles)
            return .found(m?.score, m?.contentRating)
        } catch HTTPError.status(429, _) {
            return .busy
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// An exact title match (any of its names against any of ours), most popular first.
    /// Failing that, a close match: one name contains the other and they're nearly the same length,
    /// which covers "Solo Leveling" vs "Solo Leveling (Webtoon)" without grabbing spin-offs.
    static func best(_ items: [RatedManga], _ titles: [String]) -> RatedManga? {
        let comics = items.filter { !["Light Novel", "Novel"].contains($0.type ?? "") }
        if let exact = comics.first(where: { TitleMatcher.matches($0.allTitles, titles) }) { return exact }
        let ours = TitleMatcher.keys(titles).filter { $0.count >= 6 }
        return comics.first { m in
            TitleMatcher.keys(m.allTitles).contains { theirs in
                ours.contains { o in
                    let (short, long) = o.count <= theirs.count ? (o, theirs) : (theirs, o)
                    return long.contains(short) && Double(short.count) / Double(long.count) >= 0.75
                }
            }
        }
    }
}

struct MALScoreBadge: View {
    let title: String
    var altTitles: [String] = []
    /// MyAnimeList id when a site knows it (MangaDex does), for an exact lookup.
    var malID: Int?
    /// The level the sites gave, if any.
    var contentRating: ContentRating?
    @State private var ratings = MALRatings.shared

    var body: some View {
        HStack(spacing: 4) {
            // Always present, so onAppear fires even before there's anything to show.
            Color.clear.frame(width: 1, height: 1)
            if let s = ratings.score(for: title) {
                Label(String(format: "%.2f", s), systemImage: "star.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(Color.blue.opacity(0.9), in: Capsule())
                    .accessibilityLabel("MyAnimeList score \(String(format: "%.2f", s))")
            }
            if let level = contentRating ?? ratings.level(for: title) {
                ContentLevelBadge(level: level)
            }
        }
        .onAppear { ratings.want(title, altTitles: altTitles, malID: malID) }
        .onDisappear { ratings.cancel(title) }
    }
}

struct ContentLevelBadge: View {
    let level: ContentRating

    var body: some View {
        Text(level.badge)
            .font(.caption2.bold())
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(color.opacity(0.9), in: Capsule())
            .accessibilityLabel("Content: \(level.label). \(level.detail)")
    }

    private var color: Color {
        switch level {
        case .safe: return .green
        case .suggestive: return .orange
        case .erotica: return .pink
        case .pornographic: return .red
        }
    }
}

/// On the manga page: why there's no score, so a missing badge is never a mystery.
struct MALProblemLine: View {
    let title: String
    @State private var ratings = MALRatings.shared

    var body: some View {
        if ratings.score(for: title) == nil, let p = ratings.problem(for: title) {
            Text(p).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

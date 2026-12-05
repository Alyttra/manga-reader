import Foundation
import Observation
import SwiftUI

/// MyAnimeList scores for title cards, looked up lazily by title and cached on the device.
/// Lookups go one at a time (Jikan allows about one a second), newest card first, so the cards
/// you're looking at fill in before ones you've scrolled past.
@MainActor @Observable
final class MALRatings {
    static let shared = MALRatings()

    /// Score by title key; -1 means MyAnimeList has no score (or no match) for it.
    private(set) var scores: [String: Double] = [:]

    private var dates: [String: Date] = [:]
    private var pending: [(key: String, titles: [String])] = []
    private var inFlight: String?
    private var pumping = false
    private var saveScheduled = false

    private static let defaultsKey = "malRatings.v1"
    private static let scoreMaxAge: TimeInterval = 14 * 86400
    private static let missMaxAge: TimeInterval = 3 * 86400

    init() { load() }

    nonisolated static func key(_ title: String) -> String { TitleMatcher.normalize(title) }

    /// The cached score, if there is a fresh one. nil = unknown or MyAnimeList has none.
    func score(for title: String) -> Double? {
        guard let s = scores[Self.key(title)], s >= 0 else { return nil }
        return s
    }

    /// Asks for a score; it arrives through `scores`.
    func want(_ title: String, altTitles: [String] = []) {
        let k = Self.key(title)
        guard !k.isEmpty, !isFresh(k), inFlight != k else { return }
        pending.removeAll { $0.key == k }
        pending.append((k, [title] + altTitles))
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
                dates[k] = Date()
            }
        }
        scheduleSave()
    }

    private func isFresh(_ k: String) -> Bool {
        guard let s = scores[k], let d = dates[k] else { return false }
        return Date().timeIntervalSince(d) < (s >= 0 ? Self.scoreMaxAge : Self.missMaxAge)
    }

    private func pump() {
        guard !pumping else { return }
        pumping = true
        Task {
            while let next = self.pending.popLast() {
                if self.isFresh(next.key) { continue }
                self.inFlight = next.key
                let result = await MALLookup.score(titles: next.titles)
                self.inFlight = nil
                switch result {
                case .found(let s):
                    self.scores[next.key] = s ?? -1
                    self.dates[next.key] = Date()
                    self.scheduleSave()
                case .busy:
                    // Rate limited: put it back and wait longer.
                    self.pending.insert(next, at: 0)
                    try? await Task.sleep(for: .seconds(3))
                case .failed:
                    break
                }
                try? await Task.sleep(for: .milliseconds(1100))
            }
            self.pumping = false
        }
    }

    // MARK: Disk cache

    private struct Stored: Codable { var s: Double; var d: Date }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
              let stored = try? JSONDecoder().decode([String: Stored].self, from: data) else { return }
        for (k, v) in stored {
            scores[k] = v.s
            dates[k] = v.d
        }
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(5))
            self.saveScheduled = false
            var out: [String: Stored] = [:]
            for (k, s) in self.scores { if let d = self.dates[k] { out[k] = Stored(s: s, d: d) } }
            if let data = try? JSONEncoder().encode(out) {
                UserDefaults.standard.set(data, forKey: Self.defaultsKey)
            }
        }
    }
}

/// The network side: one Jikan title search, matched against every title we know for the manga.
enum MALLookup {
    enum Outcome { case found(Double?), busy, failed }

    static func score(titles: [String]) async -> Outcome {
        guard let query = titles.first, !query.isEmpty else { return .found(nil) }
        do {
            let items = try await withTimeout(12) { try await MyAnimeList.search(query) }
            let notNovel = items.filter { !["Light Novel", "Novel"].contains($0.type ?? "") }
            let match = notNovel.first { TitleMatcher.matches($0.allTitles, titles) }
            return .found(match?.score)
        } catch HTTPError.status(429, _) {
            return .busy
        } catch {
            return .failed
        }
    }
}

/// "★ 8.45" in the corner of a cover. Shows nothing until a score is known.
struct MALScoreBadge: View {
    let title: String
    var altTitles: [String] = []
    @State private var ratings = MALRatings.shared

    var body: some View {
        ZStack {
            // Always present, so onAppear fires even before there's a score to show.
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
        }
        .onAppear { ratings.want(title, altTitles: altTitles) }
        .onDisappear { ratings.cancel(title) }
    }
}

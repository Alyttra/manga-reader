import Foundation

/// Search across sources, linking the same manga on other sites, and merging chapter lists.
enum ChapterService {

    // MARK: Search

    struct SearchResult: Identifiable {
        var links: [SourceManga]
        var id: String { links[0].id }
        var title: String { links[0].title }
        var cover: SourceManga? { links.first { $0.coverURL != nil } }
    }

    /// Searches every enabled source at once and merges hits for the same title into one result.
    static func search(_ query: String, sources: [SourceID]) async -> (results: [SearchResult], failures: [SourceID: String]) {
        let fetched = await Parallel.map(sources) { id -> (SourceID, Result<[SourceManga], Error>)? in
            guard SourceRegistry.source(id) != nil else { return nil }
            return (id, await searchOne(id, query))
        }
        var perSource: [SourceID: Result<[SourceManga], Error>] = [:]
        for case let (id, r)? in fetched { perSource[id] = r }
        var results: [SearchResult] = []
        var failures: [SourceID: String] = [:]
        for id in sources {
            switch perSource[id] {
            case .success(let list):
                for m in list { add(m, to: &results) }
            case .failure(let e):
                failures[id] = e.localizedDescription
            case nil:
                break
            }
        }
        return (results, failures)
    }

    /// How long one site gets to answer a search before it's skipped.
    static let searchTimeout: Double = 12

    /// Searches one site, giving up after `searchTimeout` seconds.
    static func searchOne(_ id: SourceID, _ query: String) async -> Result<[SourceManga], Error> {
        guard let src = SourceRegistry.source(id) else { return .success([]) }
        do {
            return .success(try await SourceStats.timed(id) { try await withTimeout(searchTimeout) { try await src.search(query) } })
        } catch {
            return .failure(error)
        }
    }

    /// Adds one site's hit to the results, joining the result for the same title from another site if there is one.
    static func add(_ m: SourceManga, to results: inout [SearchResult]) {
        let titles = [m.title] + m.altTitles
        if results.contains(where: { r in r.links.contains { $0.source == m.source && $0.ref == m.ref } }) { return }
        if let i = results.firstIndex(where: { r in
            !r.links.contains { $0.source == m.source } &&
                TitleMatcher.matches(r.links.flatMap { [$0.title] + $0.altTitles }, titles)
        }) {
            results[i].links.append(m)
        } else {
            results.append(SearchResult(links: [m]))
        }
    }

    /// Looks for this manga on enabled sources it isn't linked to yet. Only exact title matches are linked.
    static func findOnOtherSources(_ s: Series, sources: [SourceID]) async -> [SourceManga] {
        let missing = sources.filter { s.link(for: $0) == nil }
        let titles = [s.title] + s.altTitles
        let found = await Parallel.map(missing) { id -> SourceManga? in
            guard case .success(let hits) = await searchOne(id, s.title) else { return nil }
            return hits.first { TitleMatcher.matches(titles, [$0.title] + $0.altTitles) }
        }
        return found.compactMap { $0 }
    }

    // MARK: Chapters

    static func fetchChapters(_ s: Series, sources: [SourceID]) async -> (lists: [SourceID: [SourceChapter]], failures: [SourceID: String]) {
        let links = s.links.filter { sources.contains($0.source) }
        let fetched = await Parallel.map(links) { link -> (SourceID, Result<[SourceChapter], Error>)? in
            guard let src = SourceRegistry.source(link.source) else { return nil }
            do { return (link.source, .success(try await src.chapters(for: link))) } catch { return (link.source, .failure(error)) }
        }
        var lists: [SourceID: [SourceChapter]] = [:]
        var failures: [SourceID: String] = [:]
        for case let (id, r)? in fetched {
            switch r {
            case .success(let c): lists[id] = c
            case .failure(let e): failures[id] = e.localizedDescription
            }
        }
        return (lists, failures)
    }

    /// One list, one entry per chapter, each filled from the best source that has it.
    static func merge(_ lists: [SourceID: [SourceChapter]], order: [SourceID], overrides: [String: SourceID]) -> [MergedChapter] {
        var groups: [String: [SourceChapter]] = [:]
        for (_, list) in lists {
            for c in list { groups[c.mergeKey, default: []].append(c) }
        }
        let merged = groups.map { key, options in
            MergedChapter(key: key, number: options.first { $0.number != nil }?.number,
                          options: rank(options, order: order, pinned: overrides[key]))
        }
        return merged.sorted { a, b in
            switch (a.number, b.number) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.key < b.key
            }
        }
    }

    static func rank(_ options: [SourceChapter], order: [SourceID], pinned: SourceID?) -> [SourceChapter] {
        func score(_ c: SourceChapter) -> Int {
            if c.source == pinned { return -1 }
            return order.firstIndex(of: c.source) ?? 1000
        }
        return options.enumerated().sorted { a, b in
            let sa = score(a.element), sb = score(b.element)
            return sa == sb ? a.offset < b.offset : sa < sb
        }.map { $0.element }
    }

    // MARK: Pages

    /// Loads a chapter's pages, falling back to the next source if the first one fails.
    static func pages(for chapter: MergedChapter) async throws -> (SourceChapter, [Page]) {
        var lastError: Error = SourceError.disabled
        for option in chapter.options {
            guard let src = SourceRegistry.source(option.source) else { continue }
            do {
                let pages = try await src.pages(for: option)
                if !pages.isEmpty { return (option, pages) }
                lastError = SourceError.noPages
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}

/// Runs work for each item at the same time and returns results in the original order.
/// Uses plain tasks instead of a task group (task groups crashed on device in iPadOS 27).
enum Parallel {
    /// `work` is @Sendable so it never silently inherits the caller's actor (a closure formed on the
    /// main actor and then run from a detached task was the likely cause of memory-corruption crashes).
    static func map<T, R>(_ items: [T], _ work: @escaping @Sendable (T) async -> R) async -> [R] {
        let tasks = items.map { item in Task.detached { await work(item) } }
        var out: [R] = []
        out.reserveCapacity(tasks.count)
        for t in tasks { out.append(await t.value) }
        return out
    }
}

struct TimeoutError: LocalizedError {
    let seconds: Double
    var errorDescription: String? { "Didn't answer within \(Int(seconds)) seconds." }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

/// Runs work but gives up after a deadline, so one slow site can't hold up the rest.
func withTimeout<T>(_ seconds: Double, _ work: @escaping () async throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
        let once = Once()
        let worker = Task.detached {
            do {
                let value = try await work()
                if once.claim() { cont.resume(returning: value) }
            } catch {
                if once.claim() { cont.resume(throwing: error) }
            }
        }
        Task.detached {
            try? await Task.sleep(for: .seconds(seconds))
            if once.claim() {
                worker.cancel()
                cont.resume(throwing: TimeoutError(seconds: seconds))
            }
        }
    }
}

import Foundation
import Observation

/// Saves chapters to disk for offline reading. Files live in the app's Documents folder,
/// so they also show up in the Files app.
@Observable @MainActor
final class DownloadManager {
    struct Job: Identifiable {
        let seriesID: String
        let seriesTitle: String
        let chapter: MergedChapter
        var done = 0
        var total = 0
        var error: String?
        var id: String { seriesID + "|" + chapter.key }
        var progress: Double { total == 0 ? 0 : Double(done) / Double(total) }
    }

    var queue: [Job] = []
    /// seriesID -> downloaded chapter keys
    var downloaded: [String: Set<String>] = [:]
    /// seriesID -> title, for the downloads screen
    var titles: [String: String] = [:]

    @ObservationIgnored private var running = false
    @ObservationIgnored let root: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    init() { scan() }

    private static func safe(_ s: String) -> String {
        s.replacingOccurrences(of: #"[^A-Za-z0-9._-]"#, with: "_", options: .regularExpression)
    }

    private func dir(_ seriesID: String, _ key: String) -> URL {
        root.appendingPathComponent(Self.safe(seriesID), isDirectory: true)
            .appendingPathComponent(Self.safe(key), isDirectory: true)
    }

    private func scan() {
        let fm = FileManager.default
        for seriesDir in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            guard let info = try? Data(contentsOf: seriesDir.appendingPathComponent("series.json")),
                  let meta = try? JSONDecoder().decode([String: String].self, from: info),
                  let id = meta["id"] else { continue }
            titles[id] = meta["title"] ?? id
            var keys = Set<String>()
            for chapterDir in (try? fm.contentsOfDirectory(at: seriesDir, includingPropertiesForKeys: nil)) ?? [] {
                if let key = try? String(contentsOf: chapterDir.appendingPathComponent(".complete"), encoding: .utf8) {
                    keys.insert(key)
                }
            }
            downloaded[id] = keys
        }
    }

    func isDownloaded(_ seriesID: String, _ key: String) -> Bool {
        downloaded[seriesID]?.contains(key) ?? false
    }

    func job(_ seriesID: String, _ key: String) -> Job? {
        queue.first { $0.seriesID == seriesID && $0.chapter.key == key }
    }

    func localPages(_ seriesID: String, _ key: String) -> [Page]? {
        guard isDownloaded(seriesID, key) else { return nil }
        let d = dir(seriesID, key)
        let files = ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.isEmpty ? nil : files.map { Page(url: $0) }
    }

    func enqueue(_ series: Series, _ chapters: [MergedChapter]) {
        for c in chapters where !isDownloaded(series.id, c.key) && job(series.id, c.key) == nil {
            queue.append(Job(seriesID: series.id, seriesTitle: series.title, chapter: c))
        }
        titles[series.id] = series.title
        runIfNeeded()
    }

    func retry(_ job: Job) {
        guard let i = queue.firstIndex(where: { $0.id == job.id }) else { return }
        queue[i].error = nil
        runIfNeeded()
    }

    func cancel(_ job: Job) {
        queue.removeAll { $0.id == job.id }
    }

    /// Jobs still queued or failed for one manga.
    func jobs(for seriesID: String) -> [Job] { queue.filter { $0.seriesID == seriesID } }

    func cancelAll(_ seriesID: String) {
        queue.removeAll { $0.seriesID == seriesID }
    }

    func retryAll(_ seriesID: String) {
        for i in queue.indices where queue[i].seriesID == seriesID { queue[i].error = nil }
        runIfNeeded()
    }

    func delete(_ seriesID: String, _ key: String) {
        try? FileManager.default.removeItem(at: dir(seriesID, key))
        downloaded[seriesID]?.remove(key)
    }

    func deleteAll(_ seriesID: String) {
        try? FileManager.default.removeItem(at: root.appendingPathComponent(Self.safe(seriesID)))
        downloaded[seriesID] = nil
        titles[seriesID] = nil
    }

    private func runIfNeeded() {
        guard !running else { return }
        running = true
        Task { await loop() }
    }

    private func loop() async {
        while let job = queue.first(where: { $0.error == nil }) {
            do {
                try await perform(job)
                queue.removeAll { $0.id == job.id }
            } catch {
                if let i = queue.firstIndex(where: { $0.id == job.id }) { queue[i].error = error.localizedDescription }
            }
        }
        running = false
    }

    private func perform(_ job: Job) async throws {
        let (_, pages) = try await ChapterService.pages(for: job.chapter)
        let target = dir(job.seriesID, job.chapter.key)
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let meta = ["id": job.seriesID, "title": job.seriesTitle]
        try? JSONEncoder().encode(meta).write(to: target.deletingLastPathComponent().appendingPathComponent("series.json"))
        update(job.id) { $0.total = pages.count }
        for (i, page) in pages.enumerated() {
            if !queue.contains(where: { $0.id == job.id }) { return } // cancelled
            var data: Data?
            var lastError: Error?
            for attempt in 0..<3 {
                do { data = try await HTTP.data(page.url, headers: page.headers); break } catch {
                    lastError = error
                    try? await Task.sleep(for: .seconds(attempt + 1))
                }
            }
            guard let data else { throw lastError ?? HTTPError.badImage }
            let ext = ["jpg", "jpeg", "png", "webp", "gif"].contains(page.url.pathExtension.lowercased()) ? page.url.pathExtension : "jpg"
            try data.write(to: target.appendingPathComponent(String(format: "%04d.%@", i + 1, ext)))
            update(job.id) { $0.done = i + 1 }
        }
        try job.chapter.key.write(to: target.appendingPathComponent(".complete"), atomically: true, encoding: .utf8)
        downloaded[job.seriesID, default: []].insert(job.chapter.key)
    }

    private func update(_ id: String, _ change: (inout Job) -> Void) {
        guard let i = queue.firstIndex(where: { $0.id == id }) else { return }
        change(&queue[i])
    }
}

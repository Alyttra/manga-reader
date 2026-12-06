import UIKit
import CryptoKit

/// Loads page and cover images with a memory cache, a disk cache, and de-duplicated in-flight requests,
/// so preloading the next pages is free when the reader reaches them.
actor ImageLoader {
    static let shared = ImageLoader()

    nonisolated(unsafe) private let memory = NSCache<NSURL, UIImage>()
    /// Pixel size of every page seen, kept after the image itself leaves memory, so a page scrolled
    /// back into view gets its real height at once instead of a placeholder that later resizes.
    nonisolated(unsafe) private let sizes = NSCache<NSURL, NSValue>()
    private var inflight: [URL: Task<UIImage, Error>] = [:]
    nonisolated let diskDir: URL

    init() {
        memory.totalCostLimit = 400 * 1024 * 1024
        sizes.countLimit = 5000
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        diskDir = caches.appendingPathComponent("Pages", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }

    nonisolated func cached(_ url: URL) -> UIImage? {
        memory.object(forKey: url as NSURL)
    }

    nonisolated func knownSize(_ url: URL) -> CGSize? {
        sizes.object(forKey: url as NSURL)?.cgSizeValue
    }

    func image(for page: Page) async throws -> UIImage {
        if let img = memory.object(forKey: page.url as NSURL) { return img }
        if let running = inflight[page.url] { return try await running.value }
        let file = diskDir.appendingPathComponent(Self.key(page.url))
        let task = Task<UIImage, Error>.detached(priority: .userInitiated) {
            let data: Data
            if page.url.isFileURL {
                data = try Data(contentsOf: page.url)
            } else if let d = try? Data(contentsOf: file) {
                data = d
            } else {
                var lastError: Error = HTTPError.badImage
                var fetched: Data?
                for attempt in 0..<3 {
                    do { fetched = try await HTTP.data(page.url, headers: page.headers); break } catch {
                        lastError = error
                        try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
                    }
                }
                guard let d = fetched else { throw lastError }
                try? d.write(to: file)
                data = d
            }
            guard let img = UIImage(data: data) else { throw HTTPError.badImage }
            return await img.byPreparingForDisplay() ?? img
        }
        inflight[page.url] = task
        defer { inflight[page.url] = nil }
        let img = try await task.value
        let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
        memory.setObject(img, forKey: page.url as NSURL, cost: cost)
        sizes.setObject(NSValue(cgSize: img.size), forKey: page.url as NSURL)
        return img
    }

    /// Starts loading pages in the background without waiting for them.
    nonisolated func prefetch(_ pages: some Sequence<Page>) {
        for p in pages {
            Task.detached(priority: .utility) { _ = try? await self.image(for: p) }
        }
    }

    nonisolated static func key(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated func diskUsage() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: diskDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: diskDir)
        try? FileManager.default.createDirectory(at: diskDir, withIntermediateDirectories: true)
    }

    /// Keeps the disk cache under a size limit by deleting the oldest files.
    nonisolated func trimDisk(limit: Int64 = 1_500_000_000) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard var files = try? FileManager.default.contentsOfDirectory(at: diskDir, includingPropertiesForKeys: keys) else { return }
        var total = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        guard total > limit else { return }
        files.sort {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a < b
        }
        for f in files where total > limit * 8 / 10 {
            let size = Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            try? FileManager.default.removeItem(at: f)
            total -= size
        }
    }
}

import Foundation
import Observation

/// All saved state: every manga the user has opened (library flag marks saved ones) plus settings.
@Observable @MainActor
final class LibraryStore {
    var series: [String: Series] = [:]
    var settings = AppSettings()

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }()

    private struct Snapshot: Codable {
        var series: [Series]
        var settings: AppSettings
    }

    init() {
        if let data = try? Data(contentsOf: fileURL) {
            let decoder = JSONDecoder()
            if let snap = try? decoder.decode(Snapshot.self, from: data) {
                series = Dictionary(snap.series.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                settings = snap.settings
            }
        }
        applySettings()
    }

    var library: [Series] { series.values.filter { $0.inLibrary } }

    func sorted(_ items: [Series]) -> [Series] {
        switch settings.librarySort {
        case .title:
            return items.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .dateAdded:
            return items.sorted { $0.dateAdded > $1.dateAdded }
        case .lastRead:
            return items.sorted { ($0.lastRead ?? $0.dateAdded) > ($1.lastRead ?? $1.dateAdded) }
        case .unread:
            return items.sorted { $0.unreadCount == $1.unreadCount ? $0.title < $1.title : $0.unreadCount > $1.unreadCount }
        }
    }

    func upsert(_ s: Series) {
        series[s.id] = s
        scheduleSave()
    }

    func mutate(_ id: String, _ change: (inout Series) -> Void) {
        guard var s = series[id] else { return }
        change(&s)
        series[id] = s
        scheduleSave()
    }

    /// Finds the saved series for a set of source entries, or creates one. Keeps each manga to a single entry.
    func resolve(_ links: [SourceManga]) -> Series {
        if var existing = series.values.first(where: { s in
            links.contains { l in s.link(for: l.source)?.ref == l.ref }
        }) {
            for l in links where existing.link(for: l.source) == nil { existing.setLink(l) }
            upsert(existing)
            return existing
        }
        let order = settings.enabledOrder
        let sortedLinks = links.sorted { (order.firstIndex(of: $0.source) ?? 99) < (order.firstIndex(of: $1.source) ?? 99) }
        var s = Series(from: sortedLinks[0])
        for l in sortedLinks.dropFirst() { s.setLink(l) }
        upsert(s)
        return s
    }

    /// Order of sources for one manga: its saved preference first, then the global order.
    func sourceOrder(for s: Series) -> [SourceID] {
        let global = settings.enabledOrder
        guard let pref = s.preferredSources else { return global }
        return pref.filter { global.contains($0) } + global.filter { !pref.contains($0) }
    }

    /// Used when the user picks a source for a chapter: pin that chapter and remember the choice for the manga.
    func prefer(_ source: SourceID, chapterKey: String?, in id: String) {
        mutate(id) { s in
            if let chapterKey { s.chapterOverrides[chapterKey] = source }
            let current = s.preferredSources ?? settings.enabledOrder
            s.preferredSources = [source] + current.filter { $0 != source }
        }
    }

    func settingsDidChange() {
        applySettings()
        scheduleSave()
    }

    private func applySettings() {
        SourceConfig.language = settings.language
        var ratings = ["safe"]
        if settings.showSuggestive { ratings.append("suggestive") }
        if settings.showErotica { ratings.append("erotica") }
        if settings.showPornographic { ratings.append("pornographic") }
        SourceConfig.contentRatings = ratings
        SourceConfig.dataSaver = settings.dataSaver
        SourceConfig.domainOverrides = settings.domainOverrides
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        let snap = Snapshot(series: Array(series.values), settings: settings)
        guard let data = try? JSONEncoder().encode(snap) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

import Foundation
import Observation

/// All saved state: every manga the user has opened (library flag marks saved ones) plus settings.
@Observable @MainActor
final class LibraryStore {
    var series: [String: Series] = [:]
    var settings = AppSettings()
    var folders: [LibraryFolder] = []
    /// New chapters for titles marked Reading, newest first.
    var updates: [ChapterUpdate] = []
    var lastUpdateCheck: Date?

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("library.json")
    }()

    // New fields are optional so libraries saved by older builds still load.
    private struct Snapshot: Codable {
        var series: [Series]
        var settings: AppSettings
        var folders: [LibraryFolder]?
        var updates: [ChapterUpdate]?
        var lastUpdateCheck: Date?
    }

    init() {
        if let data = try? Data(contentsOf: fileURL) {
            let decoder = JSONDecoder()
            if let snap = try? decoder.decode(Snapshot.self, from: data) {
                series = Dictionary(snap.series.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                settings = snap.settings
                folders = snap.folders ?? []
                updates = snap.updates ?? []
                lastUpdateCheck = snap.lastUpdateCheck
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

    // MARK: Status

    /// Setting any status also keeps the title in the library.
    func setStatus(_ status: ReadStatus?, for id: String) {
        mutate(id) { s in
            s.readStatus = status
            if status != nil, !s.inLibrary { s.inLibrary = true; s.dateAdded = Date() }
        }
        if status != .reading { markUpdatesSeen(for: id) }
    }

    func remove(_ id: String) {
        mutate(id) { $0.inLibrary = false; $0.readStatus = nil }
        for i in folders.indices { folders[i].seriesIDs.removeAll { $0 == id } }
        updates.removeAll { $0.seriesID == id }
        scheduleSave()
    }

    // MARK: Folders

    @discardableResult
    func createFolder(_ name: String) -> LibraryFolder? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        let f = LibraryFolder(name: n)
        folders.append(f)
        scheduleSave()
        return f
    }

    func renameFolder(_ id: String, to name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, let i = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[i].name = n
        scheduleSave()
    }

    func deleteFolder(_ id: String) {
        folders.removeAll { $0.id == id }
        scheduleSave()
    }

    func isIn(_ seriesID: String, folder id: String) -> Bool {
        folders.first { $0.id == id }?.seriesIDs.contains(seriesID) ?? false
    }

    /// Adding to a folder also saves the title to the library.
    func toggle(_ seriesID: String, inFolder id: String) {
        guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
        if folders[i].seriesIDs.contains(seriesID) {
            folders[i].seriesIDs.removeAll { $0 == seriesID }
        } else {
            folders[i].seriesIDs.append(seriesID)
            if series[seriesID]?.inLibrary == false { mutate(seriesID) { $0.inLibrary = true; $0.dateAdded = Date() } }
        }
        scheduleSave()
    }

    // MARK: Updates

    /// Records a fresh chapter list for a title. Chapters not seen before become updates when the title
    /// is marked Reading. The first list for a title is only a baseline, except chapters out in the last week.
    func ingest(_ chapters: [MergedChapter], for id: String, now: Date = Date()) {
        guard !chapters.isEmpty, var s = series[id] else { return }
        s.chapterCount = chapters.count
        s.latestChapter = chapters.last?.number
        let keys = Set(chapters.map(\.key))
        let fresh: [MergedChapter]
        if let known = s.knownChapters {
            fresh = chapters.filter { !known.contains($0.key) }
            s.knownChapters = known.union(keys)
        } else {
            let weekAgo = now.addingTimeInterval(-7 * 86400)
            fresh = chapters.filter { ($0.chosen.date ?? .distantPast) > weekAgo }
            s.knownChapters = keys
        }
        series[id] = s
        if s.readStatus == .reading {
            let existing = Set(updates.map(\.id))
            let new = fresh.filter { !s.readChapters.contains($0.key) }.map {
                ChapterUpdate(seriesID: id, chapterKey: $0.key, chapterTitle: $0.displayTitle, source: $0.chosen.source,
                              released: $0.chosen.date, found: now)
            }.filter { !existing.contains($0.id) }
            if !new.isEmpty {
                updates.insert(contentsOf: new.reversed(), at: 0)
                if updates.count > 500 { updates.removeLast(updates.count - 500) }
            }
        }
        scheduleSave()
    }

    /// Updates still worth showing on the tab badge: not opened and not read.
    var unseenUpdateCount: Int {
        updates.filter { u in !u.seen && !(series[u.seriesID]?.readChapters.contains(u.chapterKey) ?? true) }.count
    }

    func markSeen(_ update: ChapterUpdate) {
        guard let i = updates.firstIndex(where: { $0.id == update.id }), !updates[i].seen else { return }
        updates[i].seen = true
        scheduleSave()
    }

    func markUpdatesSeen(for seriesID: String? = nil) {
        var changed = false
        for i in updates.indices where !updates[i].seen && (seriesID == nil || updates[i].seriesID == seriesID) {
            updates[i].seen = true
            changed = true
        }
        if changed { scheduleSave() }
    }

    func clearUpdates() {
        updates.removeAll()
        scheduleSave()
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
        OrientationLock.set(settings.portraitLock)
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
        let snap = Snapshot(series: Array(series.values), settings: settings, folders: folders,
                            updates: updates, lastUpdateCheck: lastUpdateCheck)
        guard let data = try? JSONEncoder().encode(snap) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

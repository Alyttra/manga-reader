import SwiftUI

/// Which part of the library is showing: everything, one status, or one folder.
enum Shelf: Hashable {
    case all
    case status(ReadStatus)
    case folder(String)

    var storageKey: String {
        switch self {
        case .all: return "all"
        case .status(let s): return "status:" + s.rawValue
        case .folder(let id): return "folder:" + id
        }
    }

    init(storageKey: String) {
        if storageKey.hasPrefix("status:"), let s = ReadStatus(rawValue: String(storageKey.dropFirst(7))) {
            self = .status(s)
        } else if storageKey.hasPrefix("folder:") {
            self = .folder(String(storageKey.dropFirst(7)))
        } else {
            self = .all
        }
    }
}

struct LibraryView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(LibraryUpdater.self) private var updater
    @State private var filter = ""
    @AppStorage("libraryShelf") private var shelfKey = "all"
    @State private var path = NavigationPath()
    @State private var includeGenres: Set<String> = []
    @State private var excludeGenres: Set<String> = []
    @State private var showGenres = false
    @State private var folderPrompt: FolderPrompt?
    @State private var deletingFolder: LibraryFolder?
    @State private var folderName = ""

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18)]

    private var shelf: Shelf {
        let s = Shelf(storageKey: shelfKey)
        if case .folder(let id) = s, !store.folders.contains(where: { $0.id == id }) { return .all }
        return s
    }

    private func onShelf(_ s: Series, _ shelf: Shelf) -> Bool {
        switch shelf {
        case .all: return true
        case .status(let st): return s.readStatus == st
        case .folder(let id): return store.isIn(s.id, folder: id)
        }
    }

    private var items: [Series] {
        let shelf = self.shelf
        let base = store.library.filter { s in
            guard onShelf(s, shelf) else { return false }
            if !includeGenres.isEmpty || !excludeGenres.isEmpty {
                let keys = s.genreKeys
                if !includeGenres.isSubset(of: keys) || !excludeGenres.isDisjoint(with: keys) { return false }
            }
            return filter.isEmpty || s.title.localizedCaseInsensitiveContains(filter)
                || s.altTitles.contains { $0.localizedCaseInsensitiveContains(filter) }
                || s.authors.contains { $0.localizedCaseInsensitiveContains(filter) }
                || s.genres.contains { $0.localizedCaseInsensitiveContains(filter) }
        }
        return store.sorted(base)
    }

    var body: some View {
        @Bindable var store = store
        let items = self.items
        NavigationStack(path: $path) {
            ScrollView {
                shelfBar
                if !includeGenres.isEmpty || !excludeGenres.isEmpty { activeGenreBar }
                if updater.checking {
                    ProgressView(value: Double(updater.done), total: Double(max(updater.total, 1))) {
                        Text("Checking for new chapters: \(updater.done) of \(updater.total)").font(.caption)
                    }
                    .padding(.horizontal)
                }
                if items.isEmpty { emptyState }
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(items) { s in
                        NavigationLink(value: s.id) {
                            SeriesCard(title: s.title, coverURL: s.coverURL, coverSource: s.coverSource,
                                       badge: s.unreadCount, status: s.readStatus, altTitles: s.altTitles,
                                       contentRating: ContentRating.of(s.links),
                                       malID: s.links.lazy.compactMap(\.malID).first)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { cardMenu(s) }
                    }
                }
                .padding()
            }
            .navigationTitle(title)
            .navigationDestination(for: String.self) { SeriesDetailView(seriesID: $0) }
            .navigationDestination(for: ContinueRoute.self) { SeriesDetailView(seriesID: $0.seriesID, autoContinue: true) }
            .searchable(text: $filter, prompt: "Filter by title, author or genre")
            .refreshable { await updater.check() }
            .task { await updater.fillGenres() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showGenres = true } label: {
                        Label("Genres", systemImage: includeGenres.isEmpty && excludeGenres.isEmpty
                              ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort", selection: $store.settings.librarySort) {
                            ForEach(LibrarySort.allCases) { Text($0.label).tag($0) }
                        }
                    } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await updater.check() } } label: { Label("Check for updates", systemImage: "arrow.clockwise") }
                        .disabled(updater.checking)
                }
            }
            .sheet(isPresented: $showGenres) {
                GenreFilterSheet(include: $includeGenres, exclude: $excludeGenres)
            }
            .alert(folderPrompt?.title ?? "", isPresented: Binding(get: { folderPrompt != nil }, set: { if !$0 { folderPrompt = nil } })) {
                TextField("Folder name", text: $folderName)
                Button("Cancel", role: .cancel) { folderPrompt = nil }
                Button("Save") { saveFolder() }
            }
            .confirmationDialog("Delete folder \"\(deletingFolder?.name ?? "")\"?", isPresented: Binding(
                get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }), titleVisibility: .visible
            ) {
                Button("Delete folder", role: .destructive) {
                    if let f = deletingFolder { store.deleteFolder(f.id) }
                    deletingFolder = nil
                }
            } message: {
                Text("The titles stay in your library.")
            }
        }
    }

    private func ask(_ p: FolderPrompt) {
        folderName = p.initial
        folderPrompt = p
    }

    private func saveFolder() {
        guard let p = folderPrompt else { return }
        folderPrompt = nil
        if let id = p.renaming {
            store.renameFolder(id, to: folderName)
        } else if let f = store.createFolder(folderName) {
            if let sid = p.adding { store.toggle(sid, inFolder: f.id) } else { shelfKey = Shelf.folder(f.id).storageKey }
        }
    }

    private var title: String {
        switch shelf {
        case .all: return "Library"
        case .status(let s): return s.label
        case .folder(let id): return store.folders.first { $0.id == id }?.name ?? "Library"
        }
    }

    private var shelfBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", icon: "books.vertical", count: store.library.count, selected: shelf == .all) { shelfKey = "all" }
                ForEach(ReadStatus.allCases) { st in
                    chip(st.label, icon: st.icon, count: store.library.filter { $0.readStatus == st }.count,
                         selected: shelf == .status(st)) { shelfKey = Shelf.status(st).storageKey }
                }
                if !store.folders.isEmpty { Divider().frame(height: 24) }
                ForEach(store.folders) { f in
                    chip(f.name, icon: "folder", count: f.seriesIDs.filter { store.series[$0]?.inLibrary == true }.count,
                         selected: shelf == .folder(f.id)) { shelfKey = Shelf.folder(f.id).storageKey }
                        .contextMenu {
                            Button { ask(FolderPrompt(renaming: f.id, initial: f.name)) } label: { Label("Rename", systemImage: "pencil") }
                            Button(role: .destructive) { deletingFolder = f } label: { Label("Delete folder", systemImage: "trash") }
                        }
                }
                Button { ask(FolderPrompt()) } label: { Label("New folder", systemImage: "folder.badge.plus") }
                    .buttonStyle(.bordered)
                    .clipShape(Capsule())
            }
            .padding(.horizontal)
            .padding(.top, 4)
        }
    }

    private func chip(_ label: String, icon: String, count: Int, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                Text(label)
                Text("\(count)").foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(selected ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
            .foregroundStyle(selected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var activeGenreBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(includeGenres.sorted(), id: \.self) { k in
                    genreChip(GenreCatalog.name(k, in: store.library), included: true) { includeGenres.remove(k) }
                }
                ForEach(excludeGenres.sorted(), id: \.self) { k in
                    genreChip(GenreCatalog.name(k, in: store.library), included: false) { excludeGenres.remove(k) }
                }
                Button("Clear") { includeGenres = []; excludeGenres = [] }.font(.caption)
            }
            .padding(.horizontal)
        }
    }

    private func genreChip(_ name: String, included: Bool, remove: @escaping () -> Void) -> some View {
        Button(action: remove) {
            HStack(spacing: 4) {
                Image(systemName: included ? "plus" : "minus")
                Text(name)
                Image(systemName: "xmark").font(.caption2)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background((included ? Color.green : Color.red).opacity(0.18), in: Capsule())
            .foregroundStyle(included ? Color.green : Color.red)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var emptyState: some View {
        let filtered = !filter.isEmpty || !includeGenres.isEmpty || !excludeGenres.isEmpty
        switch (shelf, filtered) {
        case (_, true):
            ContentUnavailableView("No matches", systemImage: "books.vertical", description: Text("Try another title or fewer genres."))
                .padding(.top, 80)
        case (.all, false):
            ContentUnavailableView("Your library is empty", systemImage: "books.vertical",
                                   description: Text("Find a manga in Search and tap Add to Library."))
                .padding(.top, 80)
        case (.status(let st), false):
            ContentUnavailableView("Nothing marked \(st.label)", systemImage: st.icon,
                                   description: Text("Long-press a title, or open it, to set its status."))
                .padding(.top, 80)
        case (.folder, false):
            ContentUnavailableView("This folder is empty", systemImage: "folder",
                                   description: Text("Long-press a title and choose Folders to add it here."))
                .padding(.top, 80)
        }
    }

    @ViewBuilder
    private func cardMenu(_ s: Series) -> some View {
        if s.lastChapterKey != nil {
            Button { path.append(ContinueRoute(seriesID: s.id)) } label: { Label("Continue reading", systemImage: "book.fill") }
        }
        Menu {
            ForEach(ReadStatus.allCases) { st in
                Button { store.setStatus(s.readStatus == st ? nil : st, for: s.id) } label: {
                    if s.readStatus == st { Label(st.label, systemImage: "checkmark") } else { Text(st.label) }
                }
            }
            if s.readStatus != nil {
                Divider()
                Button("Clear status") { store.setStatus(nil, for: s.id) }
            }
        } label: { Label("Status: \(s.readStatus?.label ?? "None")", systemImage: s.readStatus?.icon ?? "circle.dashed") }
        Menu {
            ForEach(store.folders) { f in
                Button { store.toggle(s.id, inFolder: f.id) } label: {
                    if store.isIn(s.id, folder: f.id) { Label(f.name, systemImage: "checkmark") } else { Text(f.name) }
                }
            }
            Divider()
            Button { ask(FolderPrompt(adding: s.id)) } label: { Label("New folder…", systemImage: "folder.badge.plus") }
        } label: { Label("Folders", systemImage: "folder") }
        if case .folder(let id) = shelf {
            Button { store.toggle(s.id, inFolder: id) } label: { Label("Remove from this folder", systemImage: "folder.badge.minus") }
        }
        Button(role: .destructive) { store.remove(s.id) } label: { Label("Remove from Library", systemImage: "trash") }
    }
}

// MARK: - Folder naming

struct FolderPrompt: Equatable {
    /// Folder being renamed, or nil for a new folder.
    var renaming: String?
    /// Title to put in the new folder once it exists.
    var adding: String?
    var initial = ""
    var title: String { renaming == nil ? "New folder" : "Rename folder" }
}

// MARK: - Status and folder menus for the detail page

struct StatusMenu: View {
    let seriesID: String
    @Environment(LibraryStore.self) private var store

    var body: some View {
        let current = store.series[seriesID]?.readStatus
        Menu {
            ForEach(ReadStatus.allCases) { st in
                Button { store.setStatus(st, for: seriesID) } label: {
                    if current == st { Label(st.label, systemImage: "checkmark") } else { Label(st.label, systemImage: st.icon) }
                }
            }
            if current != nil {
                Divider()
                Button("Clear status") { store.setStatus(nil, for: seriesID) }
            }
        } label: {
            Label(current?.label ?? "Set status", systemImage: current?.icon ?? "circle.dashed")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .tint(current.map { StatusTag(status: $0).color } ?? .secondary)
    }
}

struct FolderMenu: View {
    let seriesID: String
    @Environment(LibraryStore.self) private var store
    @State private var asking = false
    @State private var name = ""

    var body: some View {
        let inCount = store.folders.filter { $0.seriesIDs.contains(seriesID) }.count
        Menu {
            ForEach(store.folders) { f in
                Button { store.toggle(seriesID, inFolder: f.id) } label: {
                    if store.isIn(seriesID, folder: f.id) { Label(f.name, systemImage: "checkmark") } else { Text(f.name) }
                }
            }
            Divider()
            Button { name = ""; asking = true } label: { Label("New folder…", systemImage: "folder.badge.plus") }
        } label: {
            Label(inCount == 0 ? "Folders" : "In \(inCount) folder\(inCount == 1 ? "" : "s")", systemImage: "folder")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .alert("New folder", isPresented: $asking) {
            TextField("Folder name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let f = store.createFolder(name) { store.toggle(seriesID, inFolder: f.id) } }
        }
    }
}

// MARK: - Genre filter

/// Genres present in saved titles, merged with Discover's rules so spellings from different sites match.
enum GenreCatalog {
    struct Entry: Identifiable {
        var key: String
        var name: String
        var count: Int
        var id: String { key }
    }

    static func entries(_ library: [Series]) -> [Entry] {
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        for s in library {
            var seen = Set<String>()
            for g in s.genres {
                let k = TagMerger.key(g)
                guard !k.isEmpty, seen.insert(k).inserted else { continue }
                if names[k] == nil { names[k] = g }
                counts[k, default: 0] += 1
            }
        }
        return names.map { Entry(key: $0.key, name: $0.value, count: counts[$0.key] ?? 0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func name(_ key: String, in library: [Series]) -> String {
        for s in library { if let g = s.genres.first(where: { TagMerger.key($0) == key }) { return g } }
        return key
    }
}

struct GenreFilterSheet: View {
    @Binding var include: Set<String>
    @Binding var exclude: Set<String>
    @Environment(LibraryStore.self) private var store
    @Environment(LibraryUpdater.self) private var updater
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 140), spacing: 8)]

    var body: some View {
        let entries = GenreCatalog.entries(store.library)
        let missing = store.library.filter { $0.genres.isEmpty }.count
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Tap once to show only titles with a genre, again to hide titles with it, and a third time to clear it.")
                        .font(.callout).foregroundStyle(.secondary)
                    if updater.fillingGenres {
                        HStack { ProgressView(); Text("Looking up genres for \(missing) saved titles…").font(.caption) }
                    } else if missing > 0 {
                        Text("\(missing) saved title\(missing == 1 ? " has" : "s have") no genres yet. They show only when no genre is included.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if entries.isEmpty, !updater.fillingGenres {
                        ContentUnavailableView("No genres yet", systemImage: "tag",
                                               description: Text("Genres appear here once your saved titles are looked up."))
                    }
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(entries) { e in
                            Button { cycle(e.key) } label: { label(e) }.buttonStyle(.plain)
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Filter by genre")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear") { include = []; exclude = [] }.disabled(include.isEmpty && exclude.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func label(_ e: GenreCatalog.Entry) -> some View {
        let inc = include.contains(e.key), exc = exclude.contains(e.key)
        let color: Color = inc ? .green : exc ? .red : .secondary
        return HStack(spacing: 4) {
            Image(systemName: inc ? "plus.circle.fill" : exc ? "minus.circle.fill" : "circle")
            Text(e.name).lineLimit(1)
            Spacer(minLength: 2)
            Text("\(e.count)").foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(color.opacity(inc || exc ? 0.18 : 0.08), in: RoundedRectangle(cornerRadius: 8))
        .foregroundStyle(inc || exc ? color : .primary)
    }

    private func cycle(_ key: String) {
        if include.contains(key) {
            include.remove(key)
            exclude.insert(key)
        } else if exclude.contains(key) {
            exclude.remove(key)
        } else {
            include.insert(key)
        }
    }
}

/// Opens a manga and jumps straight into the reader where you left off.
struct ContinueRoute: Hashable {
    let seriesID: String
}

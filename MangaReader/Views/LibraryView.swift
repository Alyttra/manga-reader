import SwiftUI

struct LibraryView: View {
    @Environment(LibraryStore.self) private var store
    @State private var filter = ""
    @State private var refreshing = false
    @State private var refreshDone = 0
    @State private var refreshTotal = 0

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18)]

    private var items: [Series] {
        let base = store.library.filter {
            filter.isEmpty || $0.title.localizedCaseInsensitiveContains(filter)
                || $0.altTitles.contains { $0.localizedCaseInsensitiveContains(filter) }
                || $0.authors.contains { $0.localizedCaseInsensitiveContains(filter) }
        }
        return store.sorted(base)
    }

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            ScrollView {
                if refreshing {
                    ProgressView(value: Double(refreshDone), total: Double(max(refreshTotal, 1))) {
                        Text("Checking for new chapters: \(refreshDone) of \(refreshTotal)").font(.caption)
                    }
                    .padding(.horizontal)
                }
                if items.isEmpty {
                    ContentUnavailableView(
                        filter.isEmpty ? "Your library is empty" : "No matches",
                        systemImage: "books.vertical",
                        description: Text(filter.isEmpty ? "Find a manga in Search and tap Add to Library." : "Try another title.")
                    )
                    .padding(.top, 80)
                }
                LazyVGrid(columns: columns, spacing: 22) {
                    ForEach(items) { s in
                        NavigationLink(value: s.id) {
                            SeriesCard(title: s.title, coverURL: s.coverURL, coverSource: s.coverSource, badge: s.unreadCount)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                store.mutate(s.id) { $0.inLibrary = false }
                            } label: { Label("Remove from Library", systemImage: "trash") }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Library")
            .navigationDestination(for: String.self) { SeriesDetailView(seriesID: $0) }
            .searchable(text: $filter, prompt: "Filter by title or author")
            .refreshable { await refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort", selection: $store.settings.librarySort) {
                            ForEach(LibrarySort.allCases) { Text($0.label).tag($0) }
                        }
                    } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await refresh() } } label: { Label("Check for updates", systemImage: "arrow.clockwise") }
                        .disabled(refreshing)
                }
            }
        }
    }

    /// Re-fetches chapter lists for every saved manga to update unread counts.
    private func refresh() async {
        guard !refreshing else { return }
        let targets = store.library
        refreshing = true
        refreshDone = 0
        refreshTotal = targets.count
        let order = store.settings.enabledOrder
        await withTaskGroup(of: (String, Int, Double?).self) { group in
            var next = 0
            while next < min(4, targets.count) {
                let s = targets[next]
                group.addTask { await Self.check(s, order: order) }
                next += 1
            }
            for await (id, count, latest) in group {
                if count > 0 { store.mutate(id) { $0.chapterCount = count; $0.latestChapter = latest } }
                refreshDone += 1
                if next < targets.count {
                    let s = targets[next]
                    group.addTask { await Self.check(s, order: order) }
                    next += 1
                }
            }
        }
        refreshing = false
    }

    private static func check(_ s: Series, order: [SourceID]) async -> (String, Int, Double?) {
        let (lists, _) = await ChapterService.fetchChapters(s, sources: order)
        let merged = ChapterService.merge(lists, order: order, overrides: [:])
        return (s.id, merged.count, merged.last?.number)
    }
}

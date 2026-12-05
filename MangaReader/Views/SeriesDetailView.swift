import SwiftUI

struct ReaderLaunch: Identifiable {
    let id = UUID()
    let index: Int
    let page: Int
}

struct SeriesDetailView: View {
    let seriesID: String
    /// Opens the reader at the last chapter and page as soon as chapters load (Library's Continue reading).
    var autoContinue = false
    @Environment(LibraryStore.self) private var store
    @Environment(DownloadManager.self) private var downloads
    @Environment(LibraryUpdater.self) private var updater

    @State private var lists: [SourceID: [SourceChapter]] = [:]
    @State private var failures: [SourceID: String] = [:]
    @State private var loading = false
    @State private var loadStep = ""
    @State private var newestFirst = true
    @State private var launch: ReaderLaunch?
    @State private var linkingSource: SourceID?
    @State private var showFullSummary = false
    @State private var autoContinued = false
    @State private var confirmMarkAll = false

    private var series: Series? { store.series[seriesID] }

    private var chapters: [MergedChapter] {
        guard let s = series else { return [] }
        return ChapterService.merge(lists, order: store.sourceOrder(for: s), overrides: s.chapterOverrides)
    }

    @State private var authorShown: String?

    var body: some View {
        if let s = series {
            content(s)
                .navigationDestination(item: $authorShown) { AuthorWorksView(name: $0) }
        } else {
            ContentUnavailableView("Manga not found", systemImage: "questionmark.folder")
        }
    }

    private func content(_ s: Series) -> some View {
        let chapters = self.chapters
        let shown = newestFirst ? Array(chapters.enumerated().reversed()) : Array(chapters.enumerated())
        return List {
            Section { header(s, chapters) }

            Section {
                ForEach(s.links, id: \.source) { link in
                    HStack {
                        SourceBadge(source: link.source)
                        Text(link.title).font(.subheadline).lineLimit(1)
                        Spacer()
                        if let n = lists[link.source]?.count { Text("\(n) ch.").font(.caption).foregroundStyle(.secondary) }
                        if failures[link.source] != nil { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
                    }
                    .swipeActions {
                        Button("Unlink", role: .destructive) {
                            store.mutate(seriesID) { $0.links.removeAll { $0.source == link.source } }
                            lists[link.source] = nil
                        }
                    }
                }
                Menu {
                    ForEach(store.settings.enabledOrder.filter { s.link(for: $0) == nil }, id: \.self) { id in
                        Button(SourceRegistry.name(id)) { linkingSource = id }
                    }
                } label: { Label("Find on another site", systemImage: "link.badge.plus") }
                Menu {
                    ForEach(s.links.map(\.source), id: \.self) { id in
                        Button {
                            store.prefer(id, chapterKey: nil, in: seriesID)
                        } label: {
                            if store.sourceOrder(for: s).first == id { Label(SourceRegistry.name(id), systemImage: "checkmark") }
                            else { Text(SourceRegistry.name(id)) }
                        }
                    }
                    Divider()
                    Button("Use global order") { store.mutate(seriesID) { $0.preferredSources = nil; $0.chapterOverrides = [:] } }
                } label: {
                    Label("Preferred source: \(SourceRegistry.name(store.sourceOrder(for: s).first { id in s.link(for: id) != nil } ?? "none"))",
                          systemImage: "star")
                }
            } header: {
                Text("Sources")
            } footer: {
                Text("Chapters missing on your preferred source are filled in from the next one. Long-press a chapter to pick its source.")
            }

            Section {
                if loading {
                    HStack { ProgressView(); Text(loadStep).foregroundStyle(.secondary) }
                }
                ForEach(shown, id: \.element.id) { item in
                    chapterRow(s, item.element, index: item.offset, all: chapters)
                }
            } header: {
                HStack {
                    Text("\(chapters.count) chapters")
                    Spacer()
                    Button(newestFirst ? "Newest first" : "Oldest first") { newestFirst.toggle() }.font(.caption)
                }
            }
        }
        .navigationTitle(s.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
            if autoContinue, !autoContinued, let s = series, let target = continueTarget(s, self.chapters) {
                autoContinued = true
                launch = target.launch
            }
        }
        .refreshable { await load() }
        .fullScreenCover(item: $launch) { l in
            ReaderView(seriesID: seriesID, chapters: chapters, startIndex: l.index, startPage: l.page)
        }
        .sheet(item: Binding(get: { linkingSource.map { LinkTarget(source: $0) } }, set: { linkingSource = $0?.source })) { t in
            LinkSourceSheet(source: t.source, query: s.title) { manga in
                store.mutate(seriesID) { $0.setLink(manga) }
                Task { await load(linkOthers: false) }
            }
        }
    }

    private func header(_ s: Series, _ chapters: [MergedChapter]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                CoverView(url: s.coverURL, source: s.coverSource).frame(width: 130)
                VStack(alignment: .leading, spacing: 6) {
                    Text(s.title).font(.title2.bold())
                    MALScoreBadge(title: s.title, altTitles: s.altTitles, malID: s.links.lazy.compactMap(\.malID).first,
                                  contentRating: ContentRating.of(s.links))
                    MALProblemLine(title: s.title)
                    AuthorLinks(authors: s.authors, chosen: $authorShown)
                    if let st = s.status { Text(st).font(.caption).foregroundStyle(.secondary) }
                    Spacer(minLength: 8)
                    Button {
                        if s.inLibrary {
                            store.remove(seriesID)
                        } else {
                            store.mutate(seriesID) { $0.inLibrary = true; $0.dateAdded = Date() }
                            Task { await updater.fillGenres(for: seriesID) }
                        }
                    } label: {
                        Label(s.inLibrary ? "In Library" : "Add to Library", systemImage: s.inLibrary ? "checkmark" : "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(s.inLibrary ? .green : .accentColor)
                    HStack {
                        StatusMenu(seriesID: seriesID)
                        FolderMenu(seriesID: seriesID)
                    }
                    if let target = continueTarget(s, chapters) {
                        Button { launch = target.launch } label: { Label(target.label, systemImage: "book.fill") }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            if !s.genres.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(s.genres, id: \.self) { g in
                            Text(g).font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                }
            }
            if let summary = s.summary, !summary.isEmpty {
                Text(summary).font(.callout).lineLimit(showFullSummary ? nil : 4)
                    .onTapGesture { showFullSummary.toggle() }
            }
            Picker("Reading mode", selection: Binding(
                get: { s.layout },
                set: { l in store.mutate(seriesID) { $0.readingLayout = l } })
            ) {
                ForEach(ReadingLayout.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 360)
            downloadAllRow(s, chapters)
            markAllRow(s, chapters)
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func markAllRow(_ s: Series, _ chapters: [MergedChapter]) -> some View {
        let unread = chapters.filter { !s.readChapters.contains($0.key) }.count
        if !chapters.isEmpty && unread > 0 {
            Button { confirmMarkAll = true } label: {
                Label("Mark all as read (\(unread) unread)", systemImage: "checkmark.circle")
            }
            .buttonStyle(.bordered)
            .confirmationDialog("Mark all \(chapters.count) chapters as read?", isPresented: $confirmMarkAll, titleVisibility: .visible) {
                Button("Mark all as read") { markRead(through: chapters.count - 1, in: chapters) }
            } message: {
                Text("Continue reading will pick up after the last chapter. To stop partway, long-press a chapter and choose Mark read up to here.")
            }
        }
    }

    /// Marks every chapter up to and including `index` as read and moves the resume point past it,
    /// so Continue reading and Updates pick up from the next chapter.
    private func markRead(through index: Int, in all: [MergedChapter]) {
        guard all.indices.contains(index) else { return }
        let keys = all.prefix(index + 1).map(\.key)
        let last = all[index].key
        store.mutate(seriesID) { s in
            s.readChapters.formUnion(keys)
            s.lastChapterKey = last
            s.lastPageIndex = 0
            s.lastPageCount = 1
        }
        if index == all.count - 1 { store.markUpdatesSeen(for: seriesID) }
    }

    /// Download every chapter not saved yet, oldest first, one chapter at a time, each from its chosen source.
    @ViewBuilder
    private func downloadAllRow(_ s: Series, _ chapters: [MergedChapter]) -> some View {
        let saved = chapters.filter { downloads.isDownloaded(seriesID, $0.key) }.count
        let jobs = downloads.jobs(for: seriesID)
        let failed = jobs.filter { $0.error != nil }.count
        if !chapters.isEmpty {
            if !jobs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    let active = jobs.first { $0.error == nil }
                    let partial = active?.progress ?? 0
                    ProgressView(value: min(Double(saved) + partial, Double(chapters.count)), total: Double(chapters.count))
                    HStack {
                        Text(failed == jobs.count
                             ? "Downloaded \(saved) of \(chapters.count) chapters · \(failed) failed"
                             : "Downloading \(saved) of \(chapters.count) chapters" + (failed > 0 ? " · \(failed) failed" : ""))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        if failed > 0 { Button("Retry failed") { downloads.retryAll(seriesID) }.font(.caption) }
                        Button("Cancel", role: .destructive) { downloads.cancelAll(seriesID) }.font(.caption)
                    }
                }
                .buttonStyle(.borderless)
            } else if saved == chapters.count {
                Label("All \(chapters.count) chapters downloaded", systemImage: "checkmark.circle.fill")
                    .font(.subheadline).foregroundStyle(.green)
            } else {
                Button { downloads.enqueue(s, chapters) } label: {
                    Label("Download all (\(chapters.count - saved) chapters)", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func chapterRow(_ s: Series, _ ch: MergedChapter, index: Int, all: [MergedChapter]) -> some View {
        let read = s.readChapters.contains(ch.key)
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(ch.displayTitle)
                    .fontWeight(read ? .regular : .medium)
                    .foregroundStyle(read ? .secondary : .primary)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    SourceBadge(source: ch.chosen.source)
                    if ch.sources.count > 1 { Text("+\(ch.sources.count - 1)").font(.caption2).foregroundStyle(.secondary) }
                    if let g = ch.chosen.group { Text(g).lineLimit(1) }
                    if let d = ch.chosen.date { Text(d, format: .dateTime.year().month().day()) }
                    if s.lastChapterKey == ch.key, s.lastPageIndex > 0 { Text("Page \(s.lastPageIndex + 1)").foregroundStyle(.tint) }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            downloadIndicator(s, ch)
        }
        .contentShape(Rectangle())
        .onTapGesture { launch = ReaderLaunch(index: index, page: s.lastChapterKey == ch.key ? s.lastPageIndex : 0) }
        .contextMenu {
            Section("Read from") {
                ForEach(ch.sources, id: \.self) { src in
                    Button {
                        store.prefer(src, chapterKey: ch.key, in: seriesID)
                    } label: {
                        if src == ch.chosen.source { Label(SourceRegistry.name(src), systemImage: "checkmark") }
                        else { Text(SourceRegistry.name(src)) }
                    }
                }
            }
            Button(read ? "Mark as unread" : "Mark as read") {
                store.mutate(seriesID) { if read { $0.readChapters.remove(ch.key) } else { $0.readChapters.insert(ch.key) } }
            }
            Button("Mark read up to here") { markRead(through: index, in: all) }
            if downloads.isDownloaded(seriesID, ch.key) {
                Button("Delete download", role: .destructive) { downloads.delete(seriesID, ch.key) }
            } else {
                Button("Download") { downloads.enqueue(s, [ch]) }
                Button("Download this and next 9") { downloads.enqueue(s, Array(all[index..<min(all.count, index + 10)])) }
            }
        }
        .swipeActions(edge: .leading) {
            Button(read ? "Unread" : "Read") {
                store.mutate(seriesID) { if read { $0.readChapters.remove(ch.key) } else { $0.readChapters.insert(ch.key) } }
            }.tint(.blue)
        }
    }

    @ViewBuilder
    private func downloadIndicator(_ s: Series, _ ch: MergedChapter) -> some View {
        if downloads.isDownloaded(seriesID, ch.key) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.green)
        } else if let job = downloads.job(seriesID, ch.key) {
            if job.error != nil {
                Button { downloads.retry(job) } label: { Image(systemName: "exclamationmark.arrow.circlepath").foregroundStyle(.red) }
                    .buttonStyle(.borderless)
            } else {
                ProgressView(value: job.progress).progressViewStyle(.circular).frame(width: 22)
            }
        } else {
            Button { downloads.enqueue(s, [ch]) } label: { Image(systemName: "arrow.down.circle").foregroundStyle(.secondary) }
                .buttonStyle(.borderless)
        }
    }

    /// Picks up exactly where you stopped: same chapter and page. Only moves on to the next chapter
    /// when you had reached the last page of the one you were reading.
    private func continueTarget(_ s: Series, _ chapters: [MergedChapter]) -> (label: String, launch: ReaderLaunch)? {
        guard !chapters.isEmpty else { return nil }
        if let key = s.lastChapterKey, let i = chapters.firstIndex(where: { $0.key == key }) {
            let finished = s.lastPageCount.map { s.lastPageIndex >= $0 - 1 } ?? s.readChapters.contains(key)
            if finished, i + 1 < chapters.count {
                return ("Continue reading: \(chapters[i + 1].displayTitle)", ReaderLaunch(index: i + 1, page: 0))
            }
            let page = s.lastPageIndex > 0 ? ", page \(s.lastPageIndex + 1)" : ""
            return ("Continue reading: \(chapters[i].displayTitle)\(page)", ReaderLaunch(index: i, page: s.lastPageIndex))
        }
        let first = chapters.firstIndex { !s.readChapters.contains($0.key) } ?? 0
        return ("Start reading", ReaderLaunch(index: first, page: 0))
    }

    private func load(linkOthers: Bool = true) async {
        guard let s = series, !loading else { return }
        loading = true
        let order = store.settings.enabledOrder
        if linkOthers {
            let missing = order.filter { s.link(for: $0) == nil }.count
            if missing > 0 {
                loadStep = "Looking for this manga on \(missing) other sites…"
                let found = await ChapterService.findOnOtherSources(s, sources: order)
                if !found.isEmpty { store.mutate(seriesID) { for m in found { $0.setLink(m) } } }
            }
        }
        guard let current = series else { loading = false; return }
        loadStep = "Loading chapters from \(current.links.count) site\(current.links.count == 1 ? "" : "s")…"
        let result = await ChapterService.fetchChapters(current, sources: order)
        lists = result.lists
        failures = result.failures
        let merged = chapters
        store.ingest(merged, for: seriesID)
        store.markUpdatesSeen(for: seriesID)
        loading = false
        if store.series[seriesID]?.inLibrary == true { await updater.fillGenres(for: seriesID) }
    }
}

private struct LinkTarget: Identifiable {
    let source: SourceID
    var id: String { source }
}

/// Lets the user pick the right match on a specific site when automatic linking missed it.
struct LinkSourceSheet: View {
    let source: SourceID
    @State var query: String
    let onPick: (SourceManga) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var results: [SourceManga] = []
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                if loading { ProgressView() }
                if let error { Text(error).foregroundStyle(.red) }
                ForEach(results) { m in
                    Button {
                        onPick(m)
                        dismiss()
                    } label: {
                        HStack {
                            CoverView(url: m.coverURL, source: m.source).frame(width: 50)
                            Text(m.title)
                        }
                    }
                }
            }
            .searchable(text: $query)
            .onSubmit(of: .search) { Task { await run() } }
            .navigationTitle("Find on \(SourceRegistry.name(source))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .task { await run() }
        }
    }

    private func run() async {
        guard let src = SourceRegistry.source(source) else { return }
        loading = true
        error = nil
        do { results = try await src.search(query) } catch { self.error = error.localizedDescription }
        loading = false
    }
}

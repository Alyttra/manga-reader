import SwiftUI

/// Fullscreen reader: paged (right-to-left or left-to-right) or vertical scroll, with page and chapter preloading.
struct ReaderView: View {
    let seriesID: String
    @State private var chapters: [MergedChapter]
    @State private var index: Int
    @State private var startPage: Int

    @Environment(LibraryStore.self) private var store
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.dismiss) private var dismiss

    private struct Resolved {
        let source: SourceID
        let pages: [Page]
    }

    @State private var pages: [Page] = []
    @State private var loadedFrom: SourceID?
    @State private var current = 0
    @State private var position: Int?
    @State private var showControls = false
    @State private var loading = true
    @State private var errorText: String?
    @State private var reloadToken = 0
    @State private var preloaded: [String: Resolved] = [:]
    @State private var preloading: Set<String> = []
    @State private var advancing = false
    @State private var forceOnline = false

    init(seriesID: String, chapters: [MergedChapter], startIndex: Int, startPage: Int) {
        self.seriesID = seriesID
        _chapters = State(initialValue: chapters)
        _index = State(initialValue: min(max(startIndex, 0), max(chapters.count - 1, 0)))
        _startPage = State(initialValue: startPage)
    }

    private var series: Series? { store.series[seriesID] }
    private var chapter: MergedChapter { chapters[index] }
    private var layout: ReadingLayout { series?.layout ?? .paged }
    private var mode: ReadingMode { ReadingMode(layout: layout, direction: store.settings.pageDirection) }
    private var fit: FitMode { store.settings.fitMode }
    private var stripWidth: Double {
        min(max(series?.stripWidth ?? store.settings.stripWidth, Series.stripWidthRange.lowerBound), Series.stripWidthRange.upperBound)
    }
    private var hasNext: Bool { index + 1 < chapters.count }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                Group {
                    if loading {
                        VStack(spacing: 12) {
                            ProgressView().tint(.white)
                            Text("Loading \(chapter.displayTitle)…").foregroundStyle(.white.opacity(0.7))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let errorText {
                        errorView(errorText)
                    } else if mode == .vertical {
                        verticalReader
                    } else {
                        pagedReader
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture().onEnded { v in handleTap(v.location, width: geo.size.width) })
            }
            .ignoresSafeArea()

            if showControls { controls.transition(.opacity) }
        }
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(.hidden)
        .task(id: "\(index)#\(reloadToken)") { await loadChapter() }
        .onChange(of: mode) { _, _ in
            let keep = current
            Task { try? await Task.sleep(for: .milliseconds(50)); position = keep }
        }
        .onDisappear { store.save() }
    }

    // MARK: - Readers

    private var pagedReader: some View {
        let order = mode == .pagedRTL ? Array((0...pages.count).reversed()) : Array(0...pages.count)
        return ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(order, id: \.self) { i in
                    Group {
                        if i < pages.count {
                            PagedPage(page: pages[i], fit: fit)
                        } else {
                            chapterEnd
                        }
                    }
                    .containerRelativeFrame([.horizontal, .vertical])
                    .id(i)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(mode == .pagedRTL ? .trailing : .leading)
        .onChange(of: position) { _, p in if let p { pageChanged(p) } }
    }

    private var verticalReader: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(0..<pages.count, id: \.self) { i in
                    StripPage(page: pages[i])
                        .containerRelativeFrame(.horizontal) { w, _ in w * stripWidth }
                        .id(i)
                }
                chapterEnd
                    .containerRelativeFrame(.vertical)
                    .id(pages.count)
            }
            .frame(maxWidth: .infinity)
            .scrollTargetLayout()
        }
        .scrollPosition(id: $position, anchor: .top)
        .scrollIndicators(.hidden)
        .onChange(of: position) { _, p in if let p { pageChanged(p) } }
    }

    private var chapterEnd: some View {
        VStack(spacing: 14) {
            if hasNext {
                Text("Finished \(chapter.displayTitle)").font(.headline)
                Text("Next: \(chapters[index + 1].displayTitle)").opacity(0.8)
                Button("Read next chapter") { advance() }.buttonStyle(.borderedProminent)
            } else {
                Image(systemName: "checkmark.circle").font(.largeTitle)
                Text("You're all caught up").font(.headline)
                Button("Close") { dismiss() }.buttonStyle(.bordered)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
            Text("Couldn't load \(chapter.displayTitle)").font(.headline)
            Text(message).font(.callout).multilineTextAlignment(.center).opacity(0.8)
            HStack {
                Button("Retry") { reloadToken += 1 }
                if hasNext { Button("Skip to next chapter") { advance() } }
                Button("Close") { dismiss() }
            }
            .buttonStyle(.bordered)
        }
        .foregroundStyle(.white)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Button { dismiss() } label: { Image(systemName: "xmark").font(.title3.weight(.semibold)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(series?.title ?? "").font(.headline).lineLimit(1)
                    Text(chapter.displayTitle + " · " + (loadedFrom.map(SourceRegistry.name) ?? "Downloaded"))
                        .font(.caption).opacity(0.8).lineLimit(1)
                }
                Spacer()
                if chapter.sources.count > 1 {
                    Menu {
                        Section("Read this chapter from") {
                            ForEach(chapter.sources, id: \.self) { src in
                                Button { switchSource(src) } label: {
                                    if src == loadedFrom { Label(SourceRegistry.name(src), systemImage: "checkmark") }
                                    else { Text(SourceRegistry.name(src)) }
                                }
                            }
                        }
                    } label: { Image(systemName: "square.stack.3d.up").font(.title3) }
                }
                Button { setLayout(layout == .vertical ? .paged : .vertical) } label: {
                    Image(systemName: layout == .vertical ? ReadingLayout.paged.icon : ReadingLayout.vertical.icon).font(.title3)
                }
                .accessibilityLabel(layout == .vertical ? "Switch to swipe pages" : "Switch to vertical scroll")
                if layout == .paged {
                    Button { store.settings.pageDirection = store.settings.pageDirection.flipped } label: {
                        Image(systemName: store.settings.pageDirection == .rtl ? "arrow.left.square" : "arrow.right.square").font(.title3)
                    }
                    .accessibilityLabel("Swipe direction: \(store.settings.pageDirection.label)")
                }
                Button { store.settings.portraitLock.toggle() } label: {
                    Image(systemName: store.settings.portraitLock ? "lock.rotation" : "lock.open.rotation").font(.title3)
                }
                .accessibilityLabel(store.settings.portraitLock ? "Vertical lock on" : "Vertical lock off")
                Menu {
                    Picker("This title", selection: Binding(get: { layout }, set: { setLayout($0) })) {
                        ForEach(ReadingLayout.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
                    }
                    Picker("Swipe direction (all titles)", selection: Binding(
                        get: { store.settings.pageDirection }, set: { store.settings.pageDirection = $0 })
                    ) {
                        ForEach(PageDirection.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
                    }
                    Toggle(isOn: Binding(get: { store.settings.portraitLock }, set: { store.settings.portraitLock = $0 })) {
                        Label("Vertical lock", systemImage: "lock.rotation")
                    }
                } label: { Image(systemName: "slider.horizontal.3").font(.title3) }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(Color.black.opacity(0.8).ignoresSafeArea(edges: .top))

            Spacer()

            VStack(spacing: 8) {
                if layout == .vertical {
                    HStack(spacing: 12) {
                        Image(systemName: "minus.magnifyingglass")
                        Slider(value: Binding(
                            get: { stripWidth },
                            set: { w in store.mutate(seriesID) { $0.stripWidth = (w * 20).rounded() / 20 } }
                        ), in: Series.stripWidthRange)
                        Image(systemName: "plus.magnifyingglass")
                        Text("\(Int((stripWidth * 100).rounded()))%").monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Page width for this title")
                }
                if pages.count > 1 {
                    Slider(value: Binding(
                        get: { Double(min(current, pages.count - 1)) },
                        set: { position = Int($0.rounded()) }
                    ), in: 0...Double(pages.count - 1), step: 1)
                    .environment(\.layoutDirection, mode == .pagedRTL ? .rightToLeft : .leftToRight)
                }
                HStack {
                    Button { previousChapter() } label: { Label("Previous", systemImage: "chevron.backward.2") }
                        .disabled(index == 0)
                    Spacer()
                    Text(pages.isEmpty ? "" : "\(min(current, pages.count - 1) + 1) / \(pages.count)").monospacedDigit()
                    Spacer()
                    Button { advance() } label: { Label("Next", systemImage: "chevron.forward.2") }
                        .disabled(!hasNext)
                }
                .labelStyle(.titleAndIcon)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(Color.black.opacity(0.8).ignoresSafeArea(edges: .bottom))
        }
        .foregroundStyle(.white)
        .tint(.white)
    }

    /// Remembered for this title only.
    private func setLayout(_ l: ReadingLayout) {
        store.mutate(seriesID) { $0.readingLayout = l }
    }

    private func handleTap(_ location: CGPoint, width: CGFloat) {
        guard width > 0, !loading, errorText == nil else { withAnimation { showControls.toggle() }; return }
        let x = location.x / width
        if mode == .vertical || (x > 0.3 && x < 0.7) {
            withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
            return
        }
        if showControls { withAnimation { showControls = false }; return }
        let leftSide = x <= 0.3
        let forward = mode == .pagedRTL ? leftSide : !leftSide
        let target = min(max(current + (forward ? 1 : -1), 0), pages.count)
        withAnimation(.easeOut(duration: 0.2)) { position = target }
    }

    // MARK: - Loading and progress

    private func loadChapter() async {
        let ch = chapter
        let start = startPage
        startPage = 0
        loading = true
        errorText = nil
        pages = []
        position = nil
        let useLocal = !forceOnline
        forceOnline = false
        if useLocal, let local = downloads.localPages(seriesID, ch.key) {
            pages = local
            loadedFrom = nil
        } else if let pre = preloaded[ch.key] {
            pages = pre.pages
            loadedFrom = pre.source
        } else {
            do {
                let (option, loaded) = try await ChapterService.pages(for: ch)
                pages = loaded
                loadedFrom = option.source
            } catch {
                errorText = error.localizedDescription
                loading = false
                advancing = false
                return
            }
        }
        preloaded[ch.key] = nil
        let first = min(max(start, 0), max(pages.count - 1, 0))
        current = first
        ImageLoader.shared.prefetch(pages[first..<min(pages.count, first + store.settings.preloadPages)])
        loading = false
        advancing = false
        try? await Task.sleep(for: .milliseconds(30))
        position = first
        pageChanged(first)
        downloadAhead()
    }

    private func pageChanged(_ p: Int) {
        guard !pages.isEmpty, !loading else { return }
        if p >= pages.count {
            markRead()
            if mode != .vertical || hasNext { advance() }
            return
        }
        current = p
        let ahead = store.settings.preloadPages
        ImageLoader.shared.prefetch(pages[(p + 1)..<min(pages.count, p + 1 + ahead)])
        if p > 0 { ImageLoader.shared.prefetch([pages[p - 1]]) }
        let key = chapter.key
        store.mutate(seriesID) {
            $0.lastChapterKey = key
            $0.lastPageIndex = p
            $0.lastRead = Date()
        }
        if p == pages.count - 1 { markRead() }
        if store.settings.preloadNextChapter && p >= max(0, pages.count - 1 - max(4, ahead / 2)) { preloadNext() }
    }

    private func markRead() {
        let key = chapter.key
        store.mutate(seriesID) { $0.readChapters.insert(key) }
    }

    private func advance() {
        guard hasNext, !advancing else {
            if !hasNext { withAnimation { showControls = true } }
            return
        }
        advancing = true
        startPage = 0
        index += 1
    }

    private func previousChapter() {
        guard index > 0 else { return }
        startPage = 0
        index -= 1
    }

    /// Fetches the next chapter's page list and first pages while you finish this one.
    private func preloadNext() {
        guard hasNext else { return }
        let next = chapters[index + 1]
        guard preloaded[next.key] == nil, !preloading.contains(next.key), !downloads.isDownloaded(seriesID, next.key) else { return }
        preloading.insert(next.key)
        let count = store.settings.preloadPages
        Task {
            if let r = try? await ChapterService.pages(for: next) {
                preloaded[next.key] = Resolved(source: r.0.source, pages: r.1)
                ImageLoader.shared.prefetch(r.1.prefix(count))
            }
            preloading.remove(next.key)
        }
    }

    /// Keeps the next few chapters of saved manga downloaded for offline reading.
    private func downloadAhead() {
        guard let s = series, s.inLibrary, store.settings.downloadAhead > 0 else { return }
        let upcoming = chapters.dropFirst(index + 1).prefix(store.settings.downloadAhead)
        if !upcoming.isEmpty { downloads.enqueue(s, Array(upcoming)) }
    }

    private func switchSource(_ src: SourceID) {
        store.prefer(src, chapterKey: chapter.key, in: seriesID)
        guard let s = series else { return }
        let order = store.sourceOrder(for: s)
        chapters = chapters.map {
            MergedChapter(key: $0.key, number: $0.number,
                          options: ChapterService.rank($0.options, order: order, pinned: s.chapterOverrides[$0.key]))
        }
        preloaded = [:]
        forceOnline = true
        startPage = current
        reloadToken += 1
    }
}

// MARK: - Page views

private struct PagedPage: View {
    let page: Page
    let fit: FitMode
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if let image {
                ZoomableImage(image: image, fit: fit)
            } else if failed {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                    Button("Retry page") { failed = false; attempt += 1 }.buttonStyle(.bordered)
                }
                .foregroundStyle(.white)
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: "\(page.url.absoluteString)#\(attempt)") {
            if let c = ImageLoader.shared.cached(page.url) { image = c; return }
            do { image = try await ImageLoader.shared.image(for: page) } catch { failed = true }
        }
    }
}

private struct StripPage: View {
    let page: Page
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(image.size, contentMode: .fit)
            } else {
                ZStack {
                    Color.white.opacity(0.04)
                    if failed {
                        Button("Retry page") { failed = false; attempt += 1 }.buttonStyle(.bordered).tint(.white)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .aspectRatio(0.7, contentMode: .fit)
            }
        }
        .task(id: "\(page.url.absoluteString)#\(attempt)") {
            if let c = ImageLoader.shared.cached(page.url) { image = c; return }
            do { image = try await ImageLoader.shared.image(for: page) } catch { failed = true }
        }
    }
}

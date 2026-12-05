import SwiftUI

/// Fullscreen reader. Chapters flow into each other: the next chapter is added after the current one
/// while you read, and the previous one sits before page 1, so swiping or scrolling crosses chapters
/// without a button. Every page has its own id (chapter and page), so loading a chapter never moves
/// the reader to a stale position.
struct ReaderView: View {
    let seriesID: String
    @State private var chapters: [MergedChapter]

    @Environment(LibraryStore.self) private var store
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.dismiss) private var dismiss

    private struct Loaded {
        let source: SourceID?
        let pages: [Page]
    }

    private struct Spot: Equatable {
        var chapter: Int
        var page: Int
        var id: String { "p:\(chapter):\(page)" }
        init(chapter: Int, page: Int) { self.chapter = chapter; self.page = page }
        init?(id: String) {
            let parts = id.split(separator: ":")
            guard parts.count == 3, parts[0] == "p", let c = Int(parts[1]), let p = Int(parts[2]) else { return nil }
            chapter = c; page = p
        }
    }

    private enum Item: Identifiable, Hashable {
        case head, page(Int, Int), foot
        var id: String {
            switch self {
            case .head: return "head"
            case let .page(c, p): return Spot(chapter: c, page: p).id
            case .foot: return "foot"
            }
        }
    }

    /// Loaded chapters by index. Only chapters in `strip` are kept here.
    @State private var loaded: [Int: Loaded] = [:]
    /// Chapter indices on screen, ascending and contiguous.
    @State private var strip: [Int] = []
    @State private var fetching: Set<Int> = []
    @State private var failures: [Int: String] = [:]
    @State private var position: String?
    @State private var spot: Spot
    @State private var openTarget: Spot
    @State private var openToken = 0
    @State private var opening = true
    @State private var openError: String?
    @State private var forceOnline = false
    @State private var pendingJump: Spot?
    @State private var showControls = false
    @State private var ignoreTapsUntil = Date.distantPast
    @State private var chapterToast: String?
    @State private var toastTask: Task<Void, Never>?

    init(seriesID: String, chapters: [MergedChapter], startIndex: Int, startPage: Int) {
        self.seriesID = seriesID
        _chapters = State(initialValue: chapters)
        let start = Spot(chapter: min(max(startIndex, 0), max(chapters.count - 1, 0)), page: max(startPage, 0))
        _spot = State(initialValue: start)
        _openTarget = State(initialValue: start)
    }

    private var series: Series? { store.series[seriesID] }
    private var layout: ReadingLayout { series?.layout ?? .paged }
    private var mode: ReadingMode { ReadingMode(layout: layout, direction: store.settings.pageDirection) }
    private var fit: FitMode { store.settings.fitMode }
    private var stripWidth: Double {
        min(max(series?.stripWidth ?? store.settings.stripWidth, Series.stripWidthRange.lowerBound), Series.stripWidthRange.upperBound)
    }
    private var chapter: MergedChapter? { chapters.indices.contains(spot.chapter) ? chapters[spot.chapter] : nil }
    private var pageCount: Int { loaded[spot.chapter]?.pages.count ?? 0 }

    private var items: [Item] {
        var out: [Item] = []
        if let first = strip.first, first > 0 { out.append(.head) }
        for c in strip {
            for p in 0..<(loaded[c]?.pages.count ?? 0) { out.append(.page(c, p)) }
        }
        out.append(.foot)
        return out
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                Group {
                    if strip.isEmpty {
                        if let openError { errorView(openError) } else { loadingView }
                    } else if mode == .vertical {
                        verticalReader
                    } else {
                        pagedReader
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture().onEnded { v in handleTap(v.location, size: geo.size) })
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.35, maximumDistance: 12).onEnded { _ in
                    ignoreTapsUntil = Date().addingTimeInterval(0.6)
                    withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
                })
            }
            .ignoresSafeArea()

            if let chapterToast, !showControls {
                VStack {
                    Text(chapterToast)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.75), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(.top, 24)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if showControls { controls.transition(.opacity) }
        }
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(.hidden)
        .task(id: openToken) { await open() }
        .onChange(of: mode) { _, _ in
            let keep = spot.id
            Task { try? await Task.sleep(for: .milliseconds(50)); position = keep }
        }
        .task {
            // The reader is its own full-screen presentation; make sure the vertical lock covers it too.
            try? await Task.sleep(for: .milliseconds(300))
            OrientationLock.reapply()
        }
        .onDisappear { store.save() }
    }

    // MARK: - Readers

    private var pagedReader: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items) { item in
                    Group {
                        switch item {
                        case let .page(c, p):
                            if let page = loaded[c]?.pages[p] { PagedPage(page: page, fit: fit) }
                        case .head: boundary(previous: true)
                        case .foot: boundary(previous: false)
                        }
                    }
                    .environment(\.layoutDirection, .leftToRight)
                    .containerRelativeFrame([.horizontal, .vertical])
                    .id(item.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $position)
        .scrollIndicators(.hidden)
        // Right-to-left lays pages out from the right edge, so adding chapters never shifts what you're reading.
        .environment(\.layoutDirection, mode == .pagedRTL ? .rightToLeft : .leftToRight)
        .onChange(of: position) { _, p in positionChanged(p) }
    }

    private var verticalReader: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    Group {
                        switch item {
                        case let .page(c, p):
                            if let page = loaded[c]?.pages[p] {
                                VStack(spacing: 0) {
                                    if p == 0 { chapterDivider(c) }
                                    StripPage(page: page)
                                        .containerRelativeFrame(.horizontal) { w, _ in w * stripWidth }
                                }
                            }
                        case .head:
                            boundary(previous: true).containerRelativeFrame(.vertical) { h, _ in h * 0.5 }
                        case .foot:
                            boundary(previous: false).containerRelativeFrame(.vertical)
                        }
                    }
                    .id(item.id)
                }
            }
            .frame(maxWidth: .infinity)
            .scrollTargetLayout()
        }
        .scrollPosition(id: $position, anchor: .top)
        .scrollIndicators(.hidden)
        .onChange(of: position) { _, p in positionChanged(p) }
    }

    private func chapterDivider(_ c: Int) -> some View {
        Text(chapters[c].displayTitle)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white.opacity(0.6))
            .frame(maxWidth: .infinity)
            .frame(height: 44)
    }

    private var loadingView: some View {
        VStack(spacing: 12) {
            ProgressView().tint(.white)
            Text("Loading \(chapters.indices.contains(openTarget.chapter) ? chapters[openTarget.chapter].displayTitle : "")…")
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// What sits before the first loaded chapter and after the last: a loading state, an error, or the end.
    private func boundary(previous: Bool) -> some View {
        let c = previous ? (strip.first ?? 0) - 1 : (strip.last ?? 0) + 1
        return VStack(spacing: 14) {
            if chapters.indices.contains(c) {
                if let err = failures[c] {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                    Text("Couldn't load \(chapters[c].displayTitle)").font(.headline)
                    Text(err).font(.callout).multilineTextAlignment(.center).opacity(0.8)
                    HStack {
                        Button("Retry") { failures[c] = nil; previous ? loadPrevious() : loadNext() }
                        if !previous { Button("Skip it") { reopen(at: Spot(chapter: c + 1, page: 0)) }.disabled(c + 1 >= chapters.count) }
                        Button("Close") { dismiss() }
                    }
                    .buttonStyle(.bordered)
                } else {
                    ProgressView().tint(.white)
                    Text("Loading \(chapters[c].displayTitle)…").opacity(0.8)
                }
            } else {
                Image(systemName: "checkmark.circle").font(.largeTitle)
                Text("You're all caught up").font(.headline)
                Button("Close") { dismiss() }.buttonStyle(.bordered)
            }
        }
        .foregroundStyle(.white)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle").font(.largeTitle)
            Text("Couldn't load \(chapters.indices.contains(openTarget.chapter) ? chapters[openTarget.chapter].displayTitle : "this chapter")").font(.headline)
            Text(message).font(.callout).multilineTextAlignment(.center).opacity(0.8)
            HStack {
                Button("Retry") { openToken += 1 }
                if openTarget.chapter + 1 < chapters.count {
                    Button("Skip to next chapter") { reopen(at: Spot(chapter: openTarget.chapter + 1, page: 0)) }
                }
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
                    Text((chapter?.displayTitle ?? "") + " · " + (loaded[spot.chapter]?.source.map(SourceRegistry.name) ?? "Downloaded"))
                        .font(.caption).opacity(0.8).lineLimit(1)
                }
                Spacer()
                if let chapter, chapter.sources.count > 1 {
                    Menu {
                        Section("Read this chapter from") {
                            ForEach(chapter.sources, id: \.self) { src in
                                Button { switchSource(src) } label: {
                                    if src == loaded[spot.chapter]?.source { Label(SourceRegistry.name(src), systemImage: "checkmark") }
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
                    Picker("Page fit", selection: Binding(get: { store.settings.fitMode }, set: { store.settings.fitMode = $0 })) {
                        ForEach(FitMode.allCases) { Text($0.label).tag($0) }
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
                if pageCount > 1 {
                    Slider(value: Binding(
                        get: { Double(min(spot.page, pageCount - 1)) },
                        set: { jump(to: Spot(chapter: spot.chapter, page: Int($0.rounded()))) }
                    ), in: 0...Double(pageCount - 1), step: 1)
                    .environment(\.layoutDirection, mode == .pagedRTL ? .rightToLeft : .leftToRight)
                }
                // Previous and Next sit on the side that matches the swipe direction.
                HStack {
                    if mode == .pagedRTL {
                        chapterButton("Next", icon: "chevron.left.2", iconFirst: true, enabled: spot.chapter + 1 < chapters.count) { goNext() }
                    } else {
                        chapterButton("Previous", icon: "chevron.left.2", iconFirst: true, enabled: spot.chapter > 0) { goPrevious() }
                    }
                    Spacer()
                    Text(pageCount == 0 ? "" : "\(min(spot.page, pageCount - 1) + 1) / \(pageCount)").monospacedDigit()
                    Spacer()
                    if mode == .pagedRTL {
                        chapterButton("Previous", icon: "chevron.right.2", iconFirst: false, enabled: spot.chapter > 0) { goPrevious() }
                    } else {
                        chapterButton("Next", icon: "chevron.right.2", iconFirst: false, enabled: spot.chapter + 1 < chapters.count) { goNext() }
                    }
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(Color.black.opacity(0.8).ignoresSafeArea(edges: .bottom))
        }
        .foregroundStyle(.white)
        .tint(.white)
    }

    private func chapterButton(_ title: String, icon: String, iconFirst: Bool, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if iconFirst { Image(systemName: icon) }
                Text(title)
                if !iconFirst { Image(systemName: icon) }
            }
        }
        .disabled(!enabled)
    }

    /// Remembered for this title only.
    private func setLayout(_ l: ReadingLayout) {
        store.mutate(seriesID) { $0.readingLayout = l }
    }

    /// Controls open only with a press-and-hold, so scrolling and stopping a fling never pops them up.
    /// A quick tap hides them again; in swipe mode, taps near the left or right edge turn the page.
    private func handleTap(_ location: CGPoint, size: CGSize) {
        guard Date() >= ignoreTapsUntil else { return }
        if showControls { withAnimation(.easeInOut(duration: 0.2)) { showControls = false }; return }
        guard mode != .vertical, size.width > 0, !strip.isEmpty else { return }
        let x = location.x / size.width
        guard x < 0.22 || x > 0.78 else { return }
        let leftSide = x < 0.22
        let forward = mode == .pagedRTL ? leftSide : !leftSide
        let ids = items.map(\.id)
        guard let cur = ids.firstIndex(of: position ?? spot.id) ?? ids.firstIndex(of: spot.id) else { return }
        let target = min(max(cur + (forward ? 1 : -1), 0), ids.count - 1)
        withAnimation(.easeOut(duration: 0.2)) { position = ids[target] }
    }

    // MARK: - Loading

    private func reopen(at s: Spot) {
        openTarget = s
        openToken += 1
    }

    private func open() async {
        let target = openTarget
        let online = forceOnline
        forceOnline = false
        opening = true
        openError = nil
        loaded = [:]
        strip = []
        fetching = []
        failures = [:]
        pendingJump = nil
        position = nil
        guard chapters.indices.contains(target.chapter) else { openError = "This chapter isn't available."; return }
        do {
            let l = try await fetch(target.chapter, online: online)
            let page = min(max(target.page, 0), l.pages.count - 1)
            ImageLoader.shared.prefetch(l.pages[page..<min(l.pages.count, page + store.settings.preloadPages)])
            loaded[target.chapter] = l
            strip = [target.chapter]
            spot = Spot(chapter: target.chapter, page: page)
            try? await Task.sleep(for: .milliseconds(40))
            position = spot.id
            try? await Task.sleep(for: .milliseconds(40))
            opening = false
            arrived(at: spot, from: nil)
            downloadAhead()
            loadPrevious()
        } catch {
            if !Task.isCancelled { openError = error.localizedDescription }
        }
    }

    private func fetch(_ c: Int, online: Bool = false) async throws -> Loaded {
        let ch = chapters[c]
        if !online, let local = downloads.localPages(seriesID, ch.key), !local.isEmpty {
            return Loaded(source: nil, pages: local)
        }
        let (option, pages) = try await ChapterService.pages(for: ch)
        return Loaded(source: option.source, pages: pages)
    }

    private func loadNext() {
        guard let last = strip.last, last + 1 < chapters.count else { return }
        load(last + 1, after: true)
    }

    private func loadPrevious() {
        guard let first = strip.first, first > 0 else { return }
        load(first - 1, after: false)
    }

    private func load(_ c: Int, after: Bool) {
        guard loaded[c] == nil, !fetching.contains(c), chapters.indices.contains(c) else { return }
        fetching.insert(c)
        failures[c] = nil
        let token = openToken
        let count = store.settings.preloadPages
        Task {
            do {
                let l = try await fetch(c)
                guard token == openToken else { return }
                fetching.remove(c)
                if after {
                    guard strip.last == c - 1 else { return }
                    loaded[c] = l
                    strip.append(c)
                    ImageLoader.shared.prefetch(l.pages.prefix(count))
                } else {
                    guard strip.first == c + 1 else { return }
                    let onHead = position == Item.head.id
                    let anchor = position
                    loaded[c] = l
                    strip.insert(c, at: 0)
                    // Keep the page you're on in place; if you were waiting before page 1, land on the previous chapter's last page.
                    position = onHead ? Spot(chapter: c, page: l.pages.count - 1).id : anchor
                    ImageLoader.shared.prefetch(l.pages.suffix(2))
                }
                if let j = pendingJump, j.chapter == c {
                    pendingJump = nil
                    jump(to: j)
                }
            } catch {
                guard token == openToken else { return }
                fetching.remove(c)
                failures[c] = error.localizedDescription
                if pendingJump?.chapter == c { pendingJump = nil }
            }
        }
    }

    // MARK: - Moving and progress

    private func jump(to s: Spot) {
        guard let count = loaded[s.chapter]?.pages.count, count > 0 else { return }
        position = Spot(chapter: s.chapter, page: min(max(s.page, 0), count - 1)).id
    }

    private func goNext() {
        let c = spot.chapter + 1
        guard c < chapters.count else { return }
        if loaded[c] != nil {
            jump(to: Spot(chapter: c, page: 0))
        } else {
            pendingJump = Spot(chapter: c, page: 0)
            loadNext()
        }
    }

    /// Goes back to the previous chapter's last page, as if you had swiped back into it.
    private func goPrevious() {
        let c = spot.chapter - 1
        guard c >= 0 else { return }
        if loaded[c] != nil {
            jump(to: Spot(chapter: c, page: Int.max))
        } else {
            pendingJump = Spot(chapter: c, page: Int.max)
            loadPrevious()
        }
    }

    private func positionChanged(_ id: String?) {
        guard !opening, let id else { return }
        if id == Item.head.id { loadPrevious(); return }
        if id == Item.foot.id {
            if let last = strip.last {
                if last + 1 < chapters.count { loadNext() } else { markRead(last) }
            }
            return
        }
        guard let s = Spot(id: id), let pages = loaded[s.chapter]?.pages, s.page < pages.count else { return }
        arrived(at: s, from: spot)
    }

    private func arrived(at s: Spot, from previous: Spot?) {
        spot = s
        guard let pages = loaded[s.chapter]?.pages else { return }
        if let previous, previous.chapter != s.chapter {
            if s.chapter > previous.chapter { markRead(previous.chapter) }
            showToast(chapters[s.chapter].displayTitle)
            downloadAhead()
        }
        ImageLoader.shared.prefetch(upcoming(from: s, count: store.settings.preloadPages))
        let key = chapters[s.chapter].key
        let count = pages.count
        store.mutate(seriesID) {
            $0.lastChapterKey = key
            $0.lastPageIndex = s.page
            $0.lastPageCount = count
            $0.lastRead = Date()
        }
        if s.page == count - 1 { markRead(s.chapter) }
        // Fetch the next chapter early so it is ready when you get there.
        let lead = store.settings.preloadNextChapter ? max(4, store.settings.preloadPages / 2) : 1
        if s.chapter == strip.last, s.page >= count - 1 - lead { loadNext() }
        if s.chapter == strip.first, s.page <= 2 { loadPrevious() }
    }

    /// The next pages in reading order, crossing into the next loaded chapter, plus the page before.
    private func upcoming(from s: Spot, count: Int) -> [Page] {
        var out: [Page] = []
        var c = s.chapter
        var p = s.page + 1
        while out.count < count, let pages = loaded[c]?.pages {
            if p < pages.count { out.append(pages[p]); p += 1 } else { c += 1; p = 0 }
        }
        if s.page > 0, let pages = loaded[s.chapter]?.pages, s.page - 1 < pages.count { out.append(pages[s.page - 1]) }
        return out
    }

    private func showToast(_ text: String) {
        toastTask?.cancel()
        withAnimation { chapterToast = text }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { withAnimation { chapterToast = nil } }
        }
    }

    private func markRead(_ c: Int) {
        guard chapters.indices.contains(c) else { return }
        let key = chapters[c].key
        store.mutate(seriesID) { $0.readChapters.insert(key) }
    }

    /// Keeps the next few chapters of saved manga downloaded for offline reading.
    private func downloadAhead() {
        guard let s = series, s.inLibrary, store.settings.downloadAhead > 0 else { return }
        let upcoming = chapters.dropFirst(spot.chapter + 1).prefix(store.settings.downloadAhead)
        if !upcoming.isEmpty { downloads.enqueue(s, Array(upcoming)) }
    }

    private func switchSource(_ src: SourceID) {
        guard let current = chapter else { return }
        store.prefer(src, chapterKey: current.key, in: seriesID)
        guard let s = series else { return }
        let order = store.sourceOrder(for: s)
        chapters = chapters.map {
            MergedChapter(key: $0.key, number: $0.number,
                          options: ChapterService.rank($0.options, order: order, pinned: s.chapterOverrides[$0.key]))
        }
        forceOnline = true
        reopen(at: spot)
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

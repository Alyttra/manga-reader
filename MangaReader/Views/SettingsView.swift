import SwiftUI

struct SettingsView: View {
    @Environment(LibraryStore.self) private var store
    @State private var cacheBytes: Int64 = 0
    private let languages: [(String, String)] = [
        ("en", "English"), ("es-la", "Spanish (LatAm)"), ("es", "Spanish"), ("pt-br", "Portuguese (BR)"),
        ("fr", "French"), ("de", "German"), ("it", "Italian"), ("ru", "Russian"), ("id", "Indonesian"), ("vi", "Vietnamese"),
    ]

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        SourcesSettingsView()
                    } label: {
                        LabeledContent("Sources", value: "\(store.settings.enabledOrder.count) of \(SourceRegistry.all.count) on")
                    }
                } footer: {
                    Text("Turn sites on or off, set which one wins, and test which ones work.")
                }

                Section("Language and content") {
                    Picker("Chapter language (MangaDex)", selection: $store.settings.language) {
                        ForEach(languages, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    Toggle("Show ecchi titles", isOn: $store.settings.showSuggestive)
                    Toggle("Show mature titles", isOn: $store.settings.showErotica)
                    Toggle("Show R18 titles", isOn: $store.settings.showPornographic)
                    Toggle("Data saver (smaller MangaDex images)", isOn: $store.settings.dataSaver)
                }

                Section {
                    Picker("Swipe direction (all swiped titles)", selection: $store.settings.pageDirection) {
                        ForEach(PageDirection.allCases) { Text($0.label).tag($0) }
                    }
                    VStack(alignment: .leading) {
                        Text("Vertical scroll page width: \(Int((store.settings.stripWidth * 100).rounded()))%")
                        Slider(value: $store.settings.stripWidth, in: Series.stripWidthRange, step: 0.05)
                    }
                    Picker("Page fit", selection: $store.settings.fitMode) {
                        ForEach(FitMode.allCases) { Text($0.label).tag($0) }
                    }
                    Stepper("Preload \(store.settings.preloadPages) pages ahead", value: $store.settings.preloadPages, in: 2...30)
                    Toggle("Preload the next chapter", isOn: $store.settings.preloadNextChapter)
                    Stepper(store.settings.downloadAhead == 0 ? "Download ahead: off" : "Download \(store.settings.downloadAhead) chapters ahead",
                            value: $store.settings.downloadAhead, in: 0...10)
                } header: {
                    Text("Reading")
                } footer: {
                    Text("Each title remembers scroll or swipe on its own. Manhwa, manhua and webtoons start in vertical scroll; manga start in swipe. Page width is the default for vertical scroll; change it for one title with the slider in the reader.")
                }

                Section {
                    LabeledContent("Page cache", value: ByteCountFormatter.string(fromByteCount: cacheBytes, countStyle: .file))
                    Button("Clear page cache", role: .destructive) {
                        Task {
                            await ImageLoader.shared.clear()
                            cacheBytes = ImageLoader.shared.diskUsage()
                        }
                    }
                } header: {
                    Text("Storage")
                } footer: {
                    Text("Downloaded chapters are separate and are kept until you delete them in Downloads.")
                }

                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")
                    LabeledContent("Saved manga", value: "\(store.library.count)")
                }
            }
            .navigationTitle("Settings")
            .task { cacheBytes = ImageLoader.shared.diskUsage() }
        }
    }
}

struct SourcesSettingsView: View {
    @Environment(LibraryStore.self) private var store
    @State private var health: [SourceID: Health] = [:]
    @State private var checking = false
    @State private var checked = 0
    @State private var browsing: BrowseTarget?
    @State private var editingAddress: SourceID?
    @State private var addressText = ""
    @State private var shareFile: ShareFile?
    @State private var capturing: SourceID?

    struct ShareFile: Identifiable {
        let url: URL
        var id: String { url.absoluteString }
    }

    enum Health { case ok(Int), failed(String) }

    struct BrowseTarget: Identifiable {
        let source: SourceID
        let url: URL
        var id: String { source }
    }

    var body: some View {
        List {
            Section {
                Button {
                    Task { await checkSources() }
                } label: {
                    if checking {
                        ProgressView(value: Double(checked), total: Double(max(store.settings.enabledOrder.count, 1))) {
                            Text("Testing sources: \(checked) of \(store.settings.enabledOrder.count)")
                        }
                    } else {
                        Label("Test all enabled sources", systemImage: "stethoscope")
                    }
                }
                .disabled(checking)
            } footer: {
                Text("HTTP 403 means the site wants a browser check: tap ··· then Unlock. \"Not found\" means the site moved: tap ··· then Change address.")
            }

            Section {
                ForEach(store.settings.fullOrder, id: \.self) { id in
                    sourceRow(id)
                }
                .onMove { from, to in
                    var order = store.settings.fullOrder
                    order.move(fromOffsets: from, toOffset: to)
                    store.settings.sourceOrder = order
                }
            } header: {
                Text("Sources (drag to set priority)")
            } footer: {
                Text("Higher sources win when several have the same chapter. MangaDex uses its official API; the other sites are read from their web pages and can break when a site changes.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Sources")
        .sheet(item: $browsing) { t in
            SiteBrowserView(source: t.source, url: t.url)
        }
        .sheet(item: $shareFile) { f in
            ActivityView(items: [f.url])
        }
        .alert("Site address", isPresented: Binding(get: { editingAddress != nil }, set: { if !$0 { editingAddress = nil } })) {
            TextField("https://example.com", text: $addressText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Save") {
                if let id = editingAddress { saveAddress(id, addressText) }
                editingAddress = nil
            }
            Button("Cancel", role: .cancel) { editingAddress = nil }
        } message: {
            Text("Enter the site's current address. Leave empty to use the built-in one.")
        }
    }

    private func sourceRow(_ id: SourceID) -> some View {
        let enabled = !store.settings.disabledSources.contains(id)
        let src = SourceRegistry.source(id)
        return HStack {
            Toggle(isOn: Binding(
                get: { enabled },
                set: { on in
                    if on { store.settings.disabledSources.remove(id) } else { store.settings.disabledSources.insert(id) }
                })
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(SourceRegistry.name(id))
                        if src?.isAdult == true {
                            Text("18+").font(.caption2.bold()).foregroundStyle(.red)
                        }
                    }
                    if let host = src.flatMap({ URL(string: $0.baseURL)?.host }) {
                        Text(host + (store.settings.domainOverrides[id] != nil ? " (custom)" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let speed = SourceStats.shared.summary(id) {
                        Text((SourceStats.shared.isSlow(id) ? "🐢 Slow · " : "") + speed)
                            .font(.caption)
                            .foregroundStyle(SourceStats.shared.isSlow(id) ? .orange : .secondary)
                    }
                    if capturing == id {
                        Text("Fetching a test page…").font(.caption).foregroundStyle(.secondary)
                    }
                    switch health[id] {
                    case .ok(let n): Text("Working (\(n) results)").font(.caption).foregroundStyle(.green)
                    case .failed(let e): Text(e).font(.caption).foregroundStyle(.red).lineLimit(3)
                    case nil: EmptyView()
                    }
                }
            }
            if let src, !src.isAPI {
                Menu {
                    Button {
                        if let u = URL(string: src.baseURL) { browsing = BrowseTarget(source: id, url: u) }
                    } label: { Label("Unlock (open site)", systemImage: "lock.open") }
                    Button {
                        addressText = src.baseURL
                        editingAddress = id
                    } label: { Label("Change address", systemImage: "link") }
                    if store.settings.domainOverrides[id] != nil {
                        Button("Use built-in address") { store.settings.domainOverrides[id] = nil }
                    }
                    Button {
                        Task { await captureDebugPage(id) }
                    } label: { Label("Save test page for Claude", systemImage: "ladybug") }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .buttonStyle(.borderless)
            }
        }
    }

    /// Runs a search and saves the raw page the site sent back, so it can be shared for debugging.
    private func captureDebugPage(_ id: SourceID) async {
        guard let src = SourceRegistry.source(id), let host = URL(string: src.baseURL)?.host else { return }
        capturing = id
        defer { capturing = nil }
        var note = ""
        do {
            let r = try await src.search("one piece")
            note = "results: \(r.count)"
        } catch {
            note = "error: \(error.localizedDescription)"
        }
        let page = await HTTP.lastPage(host: host)
        let body = page?.1 ?? "(no page was received)"
        let header = "<!-- source: \(id)\n url: \(page?.0.absoluteString ?? src.baseURL)\n \(note) -->\n"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(id)-test-page.html")
        try? (header + body).write(to: file, atomically: true, encoding: .utf8)
        shareFile = ShareFile(url: file)
    }

    private func saveAddress(_ id: SourceID, _ text: String) {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("/") { t.removeLast() }
        if !t.isEmpty && !t.hasPrefix("http") { t = "https://" + t }
        if t.isEmpty || t == SourceRegistry.source(id)?.defaultBaseURL {
            store.settings.domainOverrides[id] = nil
        } else {
            store.settings.domainOverrides[id] = t
        }
        health[id] = nil
    }

    /// Runs a test search on each enabled source so broken sites are easy to spot and switch off.
    /// Small group sites may not carry popular titles, so a broad second query is tried before failing.
    private func checkSources() async {
        checking = true
        checked = 0
        health = [:]
        store.settingsDidChange()
        let ids = store.settings.enabledOrder
        let tasks = ids.compactMap { id -> (SourceID, Task<Health, Never>)? in
            guard let src = SourceRegistry.source(id) else { return nil }
            return (id, Task.detached {
                do {
                    var r = try await src.search("one piece")
                    if r.isEmpty { r = try await src.search("the") }
                    if r.isEmpty { r = try await src.search("a") }
                    return r.isEmpty ? Health.failed("Site answered, but no titles could be read. Its layout may have changed.") : Health.ok(r.count)
                } catch {
                    return Health.failed(error.localizedDescription)
                }
            })
        }
        for (id, task) in tasks {
            health[id] = await task.value
            checked += 1
        }
        checking = false
    }
}

struct DownloadsView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(DownloadManager.self) private var downloads

    var body: some View {
        NavigationStack {
            List {
                if !downloads.queue.isEmpty {
                    Section("Downloading (\(downloads.queue.count) in queue)") {
                        ForEach(downloads.queue) { job in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("\(job.seriesTitle) · \(job.chapter.displayTitle)").lineLimit(1)
                                    Spacer()
                                    if job.total > 0 { Text("\(job.done) of \(job.total) pages").font(.caption).foregroundStyle(.secondary) }
                                }
                                if let e = job.error {
                                    HStack {
                                        Text(e).font(.caption).foregroundStyle(.red)
                                        Spacer()
                                        Button("Retry") { downloads.retry(job) }.buttonStyle(.borderless)
                                    }
                                } else {
                                    ProgressView(value: job.progress)
                                }
                            }
                            .swipeActions { Button("Cancel", role: .destructive) { downloads.cancel(job) } }
                        }
                    }
                }
                let ids = downloads.downloaded.filter { !$0.value.isEmpty }.keys.sorted {
                    (downloads.titles[$0] ?? $0) < (downloads.titles[$1] ?? $1)
                }
                if ids.isEmpty && downloads.queue.isEmpty {
                    ContentUnavailableView("No downloads", systemImage: "arrow.down.circle",
                                           description: Text("Tap the download icon next to a chapter, or turn on Download Ahead in Settings."))
                }
                ForEach(ids, id: \.self) { id in
                    Section {
                        let keys = (downloads.downloaded[id] ?? []).sorted { (Double($0) ?? .infinity) < (Double($1) ?? .infinity) }
                        ForEach(keys, id: \.self) { key in
                            Text(Double(key) != nil ? "Chapter \(key)" : key)
                                .swipeActions { Button("Delete", role: .destructive) { downloads.delete(id, key) } }
                        }
                    } header: {
                        HStack {
                            Text(store.series[id]?.title ?? downloads.titles[id] ?? id)
                            Spacer()
                            Button("Delete all", role: .destructive) { downloads.deleteAll(id) }.font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("Downloads")
        }
    }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

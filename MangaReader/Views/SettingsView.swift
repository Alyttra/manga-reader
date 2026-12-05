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
                    Toggle("Show suggestive titles", isOn: $store.settings.showSuggestive)
                    Toggle("Show erotica", isOn: $store.settings.showErotica)
                    Toggle("Show adult titles", isOn: $store.settings.showPornographic)
                    Toggle("Data saver (smaller MangaDex images)", isOn: $store.settings.dataSaver)
                }

                Section("Reading") {
                    Picker("Default mode", selection: $store.settings.defaultReadingMode) {
                        ForEach(ReadingMode.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Page fit", selection: $store.settings.fitMode) {
                        ForEach(FitMode.allCases) { Text($0.label).tag($0) }
                    }
                    Stepper("Preload \(store.settings.preloadPages) pages ahead", value: $store.settings.preloadPages, in: 2...30)
                    Toggle("Preload the next chapter", isOn: $store.settings.preloadNextChapter)
                    Stepper(store.settings.downloadAhead == 0 ? "Download ahead: off" : "Download \(store.settings.downloadAhead) chapters ahead",
                            value: $store.settings.downloadAhead, in: 0...10)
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

    enum Health { case ok(Int), failed(String) }

    var body: some View {
        List {
            Section {
                    ForEach(store.settings.fullOrder, id: \.self) { id in
                        sourceRow(id)
                    }
                    .onMove { from, to in
                        var order = store.settings.fullOrder
                        order.move(fromOffsets: from, toOffset: to)
                        store.settings.sourceOrder = order
                    }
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
                } header: {
                    Text("Sources (drag to set priority)")
                } footer: {
                    Text("Higher sources win when several have the same chapter. MangaDex uses its official API; the other sites are read from their web pages and can break when a site changes its layout.")
                }

        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Sources")
    }

    private func sourceRow(_ id: SourceID) -> some View {
        let enabled = !store.settings.disabledSources.contains(id)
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
                        if SourceRegistry.source(id)?.isAdult == true {
                            Text("18+").font(.caption2.bold()).foregroundStyle(.red)
                        }
                    }
                    if let host = SourceRegistry.source(id).flatMap({ URL(string: $0.baseURL)?.host }) {
                        Text(host).font(.caption).foregroundStyle(.secondary)
                    }
                    switch health[id] {
                    case .ok(let n): Text("Working (\(n) results)").font(.caption).foregroundStyle(.green)
                    case .failed(let e): Text(e).font(.caption).foregroundStyle(.red).lineLimit(2)
                    case nil: EmptyView()
                    }
                }
            }
        }
    }

    /// Runs a test search on each enabled source so broken sites are easy to spot and switch off.
    private func checkSources() async {
        checking = true
        checked = 0
        health = [:]
        let ids = store.settings.enabledOrder
        await withTaskGroup(of: (SourceID, Health).self) { group in
            for id in ids {
                guard let src = SourceRegistry.source(id) else { continue }
                group.addTask {
                    do {
                        let r = try await src.search("one piece")
                        return (id, r.isEmpty ? .failed("Answered, but found nothing") : .ok(r.count))
                    } catch {
                        return (id, .failed(error.localizedDescription))
                    }
                }
            }
            for await (id, h) in group {
                health[id] = h
                checked += 1
            }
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

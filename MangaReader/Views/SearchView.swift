import SwiftUI

struct SearchView: View {
    @Environment(LibraryStore.self) private var store
    @State private var query = ""
    @State private var results: [ChapterService.SearchResult] = []
    @State private var failures: [SourceID: String] = [:]
    @State private var searching = false
    @State private var searched = 0
    @State private var answered = 0
    @State private var total = 0
    @State private var generation = 0
    @State private var path: [String] = []
    @State private var mode: Mode = .title
    @State private var discover = DiscoverModel()

    enum Mode: String, CaseIterable { case title = "By title", discover = "Discover" }

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18)]

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if mode == .title {
                    titleSearch
                } else {
                    DiscoverView(model: discover, path: $path)
                }
            }
            .navigationTitle(mode == .title ? "Search" : "Discover")
            .navigationDestination(for: String.self) { SeriesDetailView(seriesID: $0) }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Mode", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 260)
                }
            }
        }
    }

    private var titleSearch: some View {
        ScrollView {
            if searching {
                ProgressView(value: Double(answered), total: Double(max(total, 1))) {
                    Text("\(answered) of \(total) sites answered").font(.caption)
                }
                .padding(.horizontal)
                .padding(.top, 8)
            }
            if results.isEmpty && !searching {
                ContentUnavailableView(
                    searched == 0 ? "Search every source at once" : "Nothing found",
                    systemImage: "magnifyingglass",
                    description: Text(searched == 0 ? "Each manga shows up once, with badges for the sites that have it." : "Try a different spelling or the Japanese title.")
                )
                .padding(.top, 80)
            }
            if !failures.isEmpty {
                DisclosureGroup("\(failures.count) source\(failures.count == 1 ? "" : "s") didn't answer") {
                    ForEach(failures.keys.sorted(), id: \.self) { id in
                        HStack(alignment: .top) {
                            SourceBadge(source: id)
                            Text(failures[id] ?? "").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                }
                .font(.footnote)
                .padding(.horizontal)
            }
            LazyVGrid(columns: columns, spacing: 22) {
                ForEach(results) { r in
                    Button {
                        let s = store.resolve(r.links)
                        path.append(s.id)
                    } label: {
                        SeriesCard(title: r.title, coverURL: r.cover?.coverURL, coverSource: r.cover?.source,
                                   sources: r.links.map(\.source),
                               altTitles: r.links.flatMap { [$0.title] + $0.altTitles },
                               contentRating: ContentRating.of(r.links),
                               malID: r.links.lazy.compactMap(\.malID).first)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
        }
        .searchable(text: $query, prompt: "Title")
        .onSubmit(of: .search) { Task { await run() } }
    }

    /// Starts every site's search at once and shows each site's hits as soon as they arrive.
    private func run() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        generation += 1
        let gen = generation
        let sources = store.settings.enabledOrder
        results = []
        failures = [:]
        answered = 0
        total = sources.count
        searching = true
        for id in sources {
            Task {
                let r = await ChapterService.searchOne(id, q)
                guard gen == generation else { return }
                switch r {
                case .success(let list): for m in list { ChapterService.add(m, to: &results) }
                case .failure(let e): failures[id] = e.localizedDescription
                }
                answered += 1
                if answered >= total {
                    searching = false
                    searched += 1
                }
            }
        }
        if sources.isEmpty { searching = false; searched += 1 }
    }
}

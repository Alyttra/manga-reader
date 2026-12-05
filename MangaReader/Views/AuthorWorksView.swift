import SwiftUI
import Observation

/// Sites that can list everything by one author or artist.
protocol AuthorSearchable: MangaSource {
    func works(byAuthor name: String) async throws -> [SourceManga]
}

/// Everything by one author: works from the enabled sites (merged per title like search), plus
/// MyAnimeList's list for that person, so works your sites don't carry still show up.
@MainActor @Observable
final class AuthorWorksModel {
    let name: String
    private(set) var results: [ChapterService.SearchResult] = []
    private(set) var malOnly: [RatedManga] = []
    private(set) var failures: [SourceID: String] = [:]
    private(set) var loading = false
    private var malWorks: [RatedManga] = []

    init(name: String) { self.name = name }

    func load(sources: [SourceID]) async {
        guard !loading else { return }
        loading = true
        results = []
        failures = [:]
        let ids = sources.filter { SourceRegistry.source($0) is any AuthorSearchable }
        let name = self.name
        var jobs: [Task<Void, Never>] = ids.map { id in
            Task {
                let r = await AuthorFetch.works(id, name)
                switch r {
                case .success(let list): for m in list { ChapterService.add(m, to: &self.results) }
                case .failure(let e): self.failures[id] = e.localizedDescription
                }
                self.updateMalOnly()
            }
        }
        jobs.append(Task {
            if let works = try? await AuthorFetch.malWorks(name) {
                self.malWorks = works
                self.updateMalOnly()
            }
        })
        for j in jobs { await j.value }
        loading = false
    }

    /// MyAnimeList works that none of the site results match.
    private func updateMalOnly() {
        malOnly = malWorks.filter { m in
            !results.contains { r in TitleMatcher.matches(r.links.flatMap { [$0.title] + $0.altTitles }, m.allTitles) }
        }
    }
}

/// The network side, kept off the main actor.
enum AuthorFetch {
    static func works(_ id: SourceID, _ name: String) async -> Result<[SourceManga], Error> {
        guard let src = SourceRegistry.source(id) as? any AuthorSearchable else { return .success([]) }
        do {
            return .success(try await withTimeout(15) { try await src.works(byAuthor: name) })
        } catch {
            return .failure(error)
        }
    }

    static func malWorks(_ name: String) async throws -> [RatedManga] {
        try await withTimeout(15) { try await MyAnimeList.works(byPerson: name) }
    }
}

struct AuthorWorksView: View {
    @Environment(LibraryStore.self) private var store
    @State private var model: AuthorWorksModel
    @State private var openID: String?
    @State private var finding: RatedManga?
    @State private var notFound: RatedManga?

    init(name: String) { _model = State(initialValue: AuthorWorksModel(name: name)) }

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if model.loading && model.results.isEmpty && model.malOnly.isEmpty {
                    HStack { Spacer(); ProgressView("Finding works by \(model.name)…"); Spacer() }.padding(.top, 40)
                } else if !model.loading && model.results.isEmpty && model.malOnly.isEmpty {
                    ContentUnavailableView("No works found", systemImage: "person.crop.square",
                                           description: Text("None of your sites or MyAnimeList list anything by \(model.name)."))
                }
                if !model.results.isEmpty {
                    LazyVGrid(columns: columns, spacing: 22) {
                        ForEach(model.results) { r in
                            Button {
                                openID = store.resolve(r.links).id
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
                }
                if !model.malOnly.isEmpty {
                    Text("Also on MyAnimeList").font(.headline).padding(.top, 8)
                    Text("Not found on your sites yet. Tap one to look for it.").font(.caption).foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 22) {
                        ForEach(model.malOnly) { m in
                            Button {
                                Task { await open(m) }
                            } label: {
                                SeriesCard(title: m.englishTitle ?? m.title, coverURL: m.coverURL, coverSource: nil,
                                           altTitles: m.allTitles, contentRating: m.contentRating, malID: m.malID)
                            }
                            .buttonStyle(.plain)
                            .disabled(finding != nil)
                        }
                    }
                }
                if !model.failures.isEmpty {
                    DisclosureGroup("\(model.failures.count) site\(model.failures.count == 1 ? "" : "s") didn't answer") {
                        ForEach(model.failures.keys.sorted(), id: \.self) { id in
                            HStack(alignment: .top) {
                                SourceBadge(source: id)
                                Text(model.failures[id] ?? "").font(.caption).foregroundStyle(.secondary)
                                Spacer()
                            }
                        }
                    }
                    .font(.footnote)
                }
                if model.loading && !(model.results.isEmpty && model.malOnly.isEmpty) {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
            }
            .padding()
        }
        .navigationTitle(model.name)
        .navigationDestination(item: $openID) { SeriesDetailView(seriesID: $0) }
        .task { await model.load(sources: store.settings.enabledOrder) }
        .overlay {
            if let finding {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Finding \(finding.englishTitle ?? finding.title) on your sites…").font(.callout)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .alert("Not on your sites", isPresented: Binding(get: { notFound != nil }, set: { if !$0 { notFound = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("None of your enabled sites has \(notFound?.englishTitle ?? notFound?.title ?? "this manga").")
        }
    }

    private func open(_ m: RatedManga) async {
        finding = m
        var queries = [m.title]
        if let en = m.englishTitle, en != m.title { queries.append(en) }
        var hit: [SourceManga]?
        for q in queries where hit == nil {
            var found: [ChapterService.SearchResult] = []
            let jobs = store.settings.enabledOrder.map { id in Task { await ChapterService.searchOne(id, q) } }
            for j in jobs {
                if case .success(let list) = await j.value { for x in list { ChapterService.add(x, to: &found) } }
            }
            hit = found.first { TitleMatcher.matches($0.links.flatMap { [$0.title] + $0.altTitles }, m.allTitles) }?.links
        }
        finding = nil
        if let hit, !hit.isEmpty { openID = store.resolve(hit).id } else { notFound = m }
    }
}

/// Author and artist names on the manga page, each one tappable.
struct AuthorLinks: View {
    let authors: [String]
    /// Set to the tapped name; the page opens AuthorWorksView for it.
    @Binding var chosen: String?

    var body: some View {
        if !authors.isEmpty {
            HStack(spacing: 0) {
                ForEach(Array(authors.enumerated()), id: \.offset) { i, name in
                    Button(name) { chosen = name }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    if i < authors.count - 1 { Text(", ").foregroundStyle(.secondary) }
                }
            }
        }
    }
}

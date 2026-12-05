import Foundation

/// MangaDex through its public JSON API (api.mangadex.org).
struct MangaDexSource: MangaSource {
    let id: SourceID = "mangadex"
    let name = "MangaDex"
    let defaultBaseURL = "https://mangadex.org"
    let isAPI = true
    private let api = "https://api.mangadex.org"

    /// MangaDex asks API clients to identify themselves rather than pose as a browser.
    private var headers: [String: String] { ["User-Agent": "MangaReader-iPad/0.1"] }
    var imageHeaders: [String: String] { headers }

    func search(_ query: String) async throws -> [SourceManga] {
        var q: [(String, String)] = [
            ("title", query), ("limit", "24"), ("includes[]", "cover_art"), ("includes[]", "author"),
            ("order[relevance]", "desc"),
        ]
        q += SourceConfig.contentRatings.map { ("contentRating[]", $0) }
        let list = try await HTTP.json(MDList<MDManga>.self, HTTP.url(api + "/manga", q), headers: headers)
        return list.data.map(toManga)
    }

    func chapters(for manga: SourceManga) async throws -> [SourceChapter] {
        var all: [SourceChapter] = []
        var offset = 0
        while true {
            var q: [(String, String)] = [
                ("translatedLanguage[]", SourceConfig.language), ("order[chapter]", "asc"), ("limit", "500"),
                ("offset", String(offset)), ("includes[]", "scanlation_group"),
            ]
            q += ["safe", "suggestive", "erotica", "pornographic"].map { ("contentRating[]", $0) }
            let page = try await HTTP.json(MDList<MDChapter>.self, HTTP.url("\(api)/manga/\(manga.ref)/feed", q), headers: headers)
            for c in page.data where c.attributes.externalUrl == nil && (c.attributes.pages ?? 0) > 0 {
                let group = c.relationships.first { $0.type == "scanlation_group" }?.attributes?.name
                all.append(SourceChapter(
                    source: id, ref: c.id,
                    number: c.attributes.chapter.flatMap { Double($0) },
                    volume: c.attributes.volume,
                    title: (c.attributes.title?.isEmpty ?? true) ? nil : c.attributes.title,
                    group: group,
                    date: c.attributes.publishAt.flatMap { ISO8601DateFormatter().date(from: $0) }
                ))
            }
            offset += page.data.count
            if page.data.isEmpty || offset >= (page.total ?? 0) || offset >= 10_000 { break }
        }
        return all
    }

    func pages(for chapter: SourceChapter) async throws -> [Page] {
        let home = try await HTTP.json(MDAtHome.self, URL(string: "\(api)/at-home/server/\(chapter.ref)")!, headers: headers)
        let saver = SourceConfig.dataSaver
        let files = saver ? home.chapter.dataSaver : home.chapter.data
        let folder = saver ? "data-saver" : "data"
        return files.compactMap { URL(string: "\(home.baseUrl)/\(folder)/\(home.chapter.hash)/\($0)") }
            .map { Page(url: $0, headers: headers) }
    }

    private func toManga(_ m: MDManga) -> SourceManga {
        let a = m.attributes
        let alts = (a.altTitles ?? []).flatMap { $0.values.values }
        let title = a.title.values["en"]
            ?? (a.altTitles ?? []).lazy.compactMap { $0.values["en"] }.first
            ?? a.title.values["ja-ro"] ?? a.title.values.values.first ?? "Untitled"
        let cover = m.relationships.first { $0.type == "cover_art" }?.attributes?.fileName
            .flatMap { URL(string: "https://uploads.mangadex.org/covers/\(m.id)/\($0).512.jpg") }
        let authors = m.relationships.filter { $0.type == "author" }.compactMap { $0.attributes?.name }
        return SourceManga(
            source: id, ref: m.id, title: title,
            altTitles: Array(Set(alts + a.title.values.values)).filter { $0 != title },
            coverURL: cover,
            summary: a.description?.values["en"] ?? a.description?.values.values.first,
            authors: Array(NSOrderedSet(array: authors)) as? [String] ?? authors,
            status: a.status?.capitalized,
            originalLanguage: a.originalLanguage,
            contentRating: a.contentRating,
            malID: a.links?.values["mal"].flatMap { Int($0) }
        )
    }
}

// MARK: - API shapes

private struct MDList<T: Decodable>: Decodable {
    let data: [T]
    let total: Int?
}

/// MangaDex sends empty localized strings as `[]` instead of `{}`, so decode leniently.
private struct Localized: Decodable {
    let values: [String: String]
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        values = (try? c.decode([String: String].self)) ?? [:]
    }
}

private struct MDRelationship: Decodable {
    struct Attributes: Decodable {
        let fileName: String?
        let name: String?
    }
    let id: String
    let type: String
    let attributes: Attributes?
}

private struct MDManga: Decodable {
    struct Attributes: Decodable {
        let title: Localized
        let altTitles: [Localized]?
        let description: Localized?
        let status: String?
        let originalLanguage: String?
        let contentRating: String?
        let links: Localized?
        let tags: [MDTag]?
    }
    let id: String
    let attributes: Attributes
    let relationships: [MDRelationship]
}

private struct MDChapter: Decodable {
    struct Attributes: Decodable {
        let volume: String?
        let chapter: String?
        let title: String?
        let externalUrl: String?
        let pages: Int?
        let publishAt: String?
    }
    let id: String
    let attributes: Attributes
    let relationships: [MDRelationship]
}

private struct MDAtHome: Decodable {
    struct Chapter: Decodable {
        let hash: String
        let data: [String]
        let dataSaver: [String]
    }
    let baseUrl: String
    let chapter: Chapter
}

// MARK: - Tag browsing

extension MangaDexSource: TagBrowsable {
    var tagCapabilities: TagCapabilities { .init(include: .multiple, exclude: true, resultsListTags: true, serverRatings: true) }

    func fetchTags() async throws -> [SourceTag] {
        let list = try await HTTP.json(MDList<MDTag>.self, URL(string: api + "/manga/tag")!, headers: headers)
        return list.data.compactMap { t in
            guard let name = t.attributes.name.values["en"] ?? t.attributes.name.values.values.first else { return nil }
            return SourceTag(source: id, value: t.id, name: name, group: t.attributes.group)
        }
    }

    func browse(include: [SourceTag], exclude: [SourceTag], sort: BrowseSort, page: Int, ratings: [String], languages: [String]) async throws -> [BrowseHit] {
        let limit = 32
        var q: [(String, String)] = [
            ("limit", String(limit)), ("offset", String((page - 1) * limit)),
            ("includes[]", "cover_art"), ("includes[]", "author"),
            ("includedTagsMode", "AND"), ("excludedTagsMode", "OR"),
            ("availableTranslatedLanguage[]", SourceConfig.language), ("hasAvailableChapters", "true"),
        ]
        switch sort {
        case .latest: q.append(("order[latestUploadedChapter]", "desc"))
        case .newest: q.append(("order[createdAt]", "desc"))
        case .popular, .rating: q.append(("order[followedCount]", "desc"))
        }
        q += include.map { ("includedTags[]", $0.value) }
        q += exclude.map { ("excludedTags[]", $0.value) }
        q += (ratings.isEmpty ? SourceConfig.contentRatings : ratings).map { ("contentRating[]", $0) }
        q += languages.map { ("originalLanguage[]", $0) }
        guard (page - 1) * limit < 10_000 else { return [] }
        let list = try await HTTP.json(MDList<MDManga>.self, HTTP.url(api + "/manga", q), headers: headers)
        return list.data.map { m in
            BrowseHit(manga: toManga(m), tagNames: m.attributes.tags?.compactMap { $0.attributes.name.values["en"] })
        }
    }
}

private struct MDTag: Decodable {
    struct Attributes: Decodable {
        let name: Localized
        let group: String?
    }
    let id: String
    let attributes: Attributes
}

// MARK: - Works by author

extension MangaDexSource: AuthorSearchable {
    func works(byAuthor name: String) async throws -> [SourceManga] {
        let found = try await HTTP.json(MDList<MDAuthor>.self, HTTP.url(api + "/author", [("name", name), ("limit", "10")]),
                                        headers: headers)
        let want = TitleMatcher.normalize(name)
        var ids = found.data.filter { TitleMatcher.normalize($0.attributes.name) == want }.map(\.id)
        if ids.isEmpty, let first = found.data.first { ids = [first.id] }
        var out: [SourceManga] = []
        for authorID in ids.prefix(3) {
            var q: [(String, String)] = [
                ("authorOrArtist", authorID), ("limit", "100"), ("includes[]", "cover_art"), ("includes[]", "author"),
                ("order[followedCount]", "desc"),
            ]
            q += SourceConfig.contentRatings.map { ("contentRating[]", $0) }
            let list = try await HTTP.json(MDList<MDManga>.self, HTTP.url(api + "/manga", q), headers: headers)
            for m in list.data where !out.contains(where: { $0.ref == m.id }) { out.append(toManga(m)) }
        }
        return out
    }
}

private struct MDAuthor: Decodable {
    struct Attributes: Decodable { let name: String }
    let id: String
    let attributes: Attributes
}

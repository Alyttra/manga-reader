import Foundation
import SwiftSoup

/// weebcentral.com (successor to MangaSee). HTML endpoints used by its own htmx frontend.
struct WeebCentralSource: MangaSource {
    let id: SourceID = "weebcentral"
    let name = "WeebCentral"
    let defaultBaseURL = "https://weebcentral.com"

    @SoupActor func search(_ query: String) async throws -> [SourceManga] {
        let url = HTTP.url(baseURL + "/search/data", [
            ("author", ""), ("text", query), ("sort", "Best Match"), ("order", "Ascending"),
            ("official", "Any"), ("anime", "Any"), ("adult", "Any"), ("display_mode", "Full Display"),
        ])
        let doc = try await HTTP.document(url, headers: ["Referer": baseURL + "/search", "HX-Request": "true"])
        var order: [String] = []
        var found: [String: SourceManga] = [:]
        for a in try doc.select("a[href*=/series/]").array() {
            guard let href = try? a.attr("abs:href"), let ref = seriesRef(href) else { continue }
            var m = found[ref] ?? SourceManga(source: id, ref: ref, title: "")
            if found[ref] == nil { order.append(ref) }
            let text = (try? a.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if m.title.isEmpty, !text.isEmpty, text.count < 200 { m.title = text }
            if m.coverURL == nil, let img = try? a.select("img").first() {
                m.coverURL = Soup.imageURL(img)
                if m.title.isEmpty, let alt = try? img.attr("alt"), !alt.isEmpty {
                    m.title = alt.replacingOccurrences(of: " cover", with: "")
                }
            }
            found[ref] = m
        }
        return order.compactMap { found[$0] }.filter { !$0.title.isEmpty }
    }

    @SoupActor func chapters(for manga: SourceManga) async throws -> [SourceChapter] {
        let doc = try await HTTP.document(URL(string: "\(baseURL)/series/\(manga.ref)/full-chapter-list")!,
                                          headers: ["Referer": "\(baseURL)/series/\(manga.ref)", "HX-Request": "true"])
        var result: [SourceChapter] = []
        for a in try doc.select("a[href*=/chapters/]").array() {
            guard let href = try? a.attr("abs:href"), let ref = href.components(separatedBy: "/chapters/").last?
                .split(separator: "/").first.map(String.init) else { continue }
            let spans = (try? a.select("span").array().compactMap { try? $0.ownText() }) ?? []
            let label = spans.first { ChapterKey.parse($0) != nil && $0.rangeOfCharacter(from: .letters) != nil }
                ?? ((try? a.text()) ?? "")
            let date = (try? a.select("time").first()?.attr("datetime")).flatMap { Soup.parseDate($0) }
            result.append(SourceChapter(source: id, ref: ref, number: ChapterKey.parse(label), title: label, date: date))
        }
        return result
    }

    @SoupActor func pages(for chapter: SourceChapter) async throws -> [Page] {
        let url = HTTP.url("\(baseURL)/chapters/\(chapter.ref)/images", [
            ("is_prev", "False"), ("current_page", "1"), ("reading_style", "long_strip"),
        ])
        let doc = try await HTTP.document(url, headers: ["Referer": "\(baseURL)/chapters/\(chapter.ref)", "HX-Request": "true"])
        let urls = try doc.select("img").array().compactMap(Soup.imageURL)
            .filter { !$0.absoluteString.contains("/static/") && !$0.absoluteString.hasSuffix(".svg") }
        if urls.isEmpty { throw SourceError.noPages }
        return urls.map { Page(url: $0, headers: imageHeaders) }
    }

    private func seriesRef(_ href: String) -> String? {
        guard let tail = href.components(separatedBy: "/series/").last, href.contains("/series/") else { return nil }
        let id = tail.split(separator: "/").first.map(String.init) ?? ""
        return id.isEmpty ? nil : id
    }
}

// MARK: - Tag browsing

extension WeebCentralSource: TagBrowsable {
    // /search/data takes repeated included_tag / excluded_tag parameters.
    var tagCapabilities: TagCapabilities { .init(include: .multiple, exclude: true, resultsListTags: false) }

    private static let knownTags = [
        "Action", "Adult", "Adventure", "Comedy", "Doujinshi", "Drama", "Ecchi", "Fantasy", "Gender Bender", "Harem",
        "Hentai", "Historical", "Horror", "Isekai", "Josei", "Lolicon", "Martial Arts", "Mature", "Mecha", "Mystery",
        "Psychological", "Romance", "School Life", "Sci-fi", "Seinen", "Shotacon", "Shoujo", "Shoujo Ai", "Shounen",
        "Shounen Ai", "Slice of Life", "Smut", "Sports", "Supernatural", "Tragedy", "Yaoi", "Yuri",
    ]

    @SoupActor func fetchTags() async throws -> [SourceTag] {
        var names: [String] = []
        if let doc = try? await HTTP.document(URL(string: baseURL + "/search")!) {
            for input in (try? doc.select("input[name=included_tag]").array()) ?? [] {
                if let v = try? input.attr("value"), !v.isEmpty { names.append(v) }
            }
        }
        if names.isEmpty { names = Self.knownTags }
        return TagParse.dedupe(names.map { SourceTag(source: id, value: $0, name: $0) })
    }

    @SoupActor func browse(include: [SourceTag], exclude: [SourceTag], sort: BrowseSort, page: Int, ratings: [String], languages: [String]) async throws -> [BrowseHit] {
        let limit = 32
        let sortName: String
        switch sort {
        case .latest: sortName = "Latest Updates"
        case .newest: sortName = "Recently Added"
        default: sortName = "Popularity"
        }
        var q: [(String, String)] = [
            ("limit", String(limit)), ("offset", String((page - 1) * limit)),
            ("author", ""), ("text", ""), ("sort", sortName), ("order", "Descending"),
            ("official", "Any"), ("anime", "Any"), ("adult", "Any"), ("display_mode", "Full Display"),
        ]
        q += include.map { ("included_tag", $0.value) }
        q += exclude.map { ("excluded_tag", $0.value) }
        return try await searchData(q).map { BrowseHit(manga: $0) }
    }

    /// Runs the site's /search/data endpoint and reads the series cards.
    @SoupActor fileprivate func searchData(_ q: [(String, String)]) async throws -> [SourceManga] {
        let doc = try await HTTP.document(HTTP.url(baseURL + "/search/data", q),
                                          headers: ["Referer": baseURL + "/search", "HX-Request": "true"])
        var order: [String] = []
        var found: [String: SourceManga] = [:]
        for a in try doc.select("a[href*=/series/]").array() {
            guard let href = try? a.attr("abs:href"), let ref = seriesRef(href) else { continue }
            var m = found[ref] ?? SourceManga(source: id, ref: ref, title: "")
            if found[ref] == nil { order.append(ref) }
            let text = (try? a.text())?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if m.title.isEmpty, !text.isEmpty, text.count < 200 { m.title = text }
            if m.coverURL == nil, let img = try? a.select("img").first() {
                m.coverURL = Soup.imageURL(img)
                if m.title.isEmpty, let alt = try? img.attr("alt"), !alt.isEmpty {
                    m.title = alt.replacingOccurrences(of: " cover", with: "")
                }
            }
            found[ref] = m
        }
        return order.compactMap { found[$0] }.filter { !$0.title.isEmpty }
    }
}

extension WeebCentralSource: AuthorSearchable {
    @SoupActor func works(byAuthor name: String) async throws -> [SourceManga] {
        let q: [(String, String)] = [
            ("limit", "64"), ("offset", "0"), ("author", name), ("text", ""), ("sort", "Popularity"), ("order", "Descending"),
            ("official", "Any"), ("anime", "Any"), ("adult", "Any"), ("display_mode", "Full Display"),
        ]
        return try await searchData(q)
    }
}

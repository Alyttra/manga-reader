import Foundation
import SwiftSoup

// Many manga sites run on the same few site engines. Each engine below is written once;
// adding another site on that engine is one line in SourceRegistry.

private func path(of href: String, base: String) -> String {
    if let u = URL(string: href, relativeTo: URL(string: base)), let comps = URLComponents(url: u.absoluteURL, resolvingAgainstBaseURL: true) {
        return comps.path + (comps.query.map { "?" + $0 } ?? "")
    }
    return href
}

private func absolute(_ ref: String, base: String) -> URL {
    if ref.hasPrefix("http"), let u = URL(string: ref) { return u }
    return URL(string: base + (ref.hasPrefix("/") ? ref : "/" + ref))!
}

private func pagesFromScripts(_ doc: Document) -> [URL] {
    // Some engines load images from a JSON blob in a <script> instead of <img> tags.
    guard let scripts = try? doc.select("script").array() else { return [] }
    for s in scripts {
        let js = s.data()
        guard js.contains("\"images\"") || js.contains("chapter_preloaded_images") else { continue }
        for pattern in [#""images"\s*:\s*(\[[^\]]*\])"#, #"chapter_preloaded_images\s*=\s*(\[[^\]]*\])"#] {
            guard let range = js.range(of: pattern, options: .regularExpression) else { continue }
            let chunk = String(js[range])
            guard let start = chunk.firstIndex(of: "[") else { continue }
            let json = String(chunk[start...])
            if let data = json.data(using: .utf8), let arr = try? JSONDecoder().decode([String].self, from: data) {
                let urls = arr.compactMap { URL(string: $0) }
                if !urls.isEmpty { return urls }
            }
        }
    }
    return []
}

// MARK: - Madara (WordPress "wp-manga" theme): hundreds of sites.

struct MadaraSource: MangaSource {
    let id: SourceID
    let name: String
    let defaultBaseURL: String
    var mangaPath = "manga"
    var isAdult = false

    @SoupActor func search(_ query: String) async throws -> [SourceManga] {
        let doc = try await HTTP.document(HTTP.url(baseURL + "/", [("s", query), ("post_type", "wp-manga")]))
        var items = try doc.select("div.c-tabs-item__content, div.page-item-detail, .manga__item").array()
        if items.isEmpty { items = try doc.select("div.post-title").array().compactMap { $0.parent() } }
        var out: [SourceManga] = []
        for item in items {
            guard let a = try item.select(".post-title a, h3 a, h4 a, a[href*=/\(mangaPath)/]").first() else { continue }
            let ref = path(of: try a.attr("abs:href"), base: baseURL)
            guard !ref.isEmpty, !out.contains(where: { $0.ref == ref }) else { continue }
            let title = (try? a.text()).flatMap { $0.isEmpty ? nil : $0 } ?? (try? a.attr("title")) ?? ref
            out.append(SourceManga(source: id, ref: ref, title: title,
                                   coverURL: try item.select("img").first().flatMap(Soup.imageURL)))
        }
        return out
    }

    @SoupActor func chapters(for manga: SourceManga) async throws -> [SourceChapter] {
        let mangaURL = absolute(manga.ref.hasSuffix("/") ? manga.ref : manga.ref + "/", base: baseURL)
        let headers = ["Referer": mangaURL.absoluteString, "X-Requested-With": "XMLHttpRequest"]
        var items: [Element] = []
        // 1. Newer Madara: POST {manga}/ajax/chapters/
        if let doc = try? await HTTP.document(mangaURL.appendingPathComponent("ajax/chapters/"), method: "POST", headers: headers) {
            items = (try? doc.select("li.wp-manga-chapter").array()) ?? []
        }
        if items.isEmpty {
            // 2. Chapters already in the page, or 3. old admin-ajax endpoint keyed by post id.
            let page = try await HTTP.document(mangaURL)
            items = try page.select("li.wp-manga-chapter").array()
            if items.isEmpty, let postID = try page.select("#manga-chapters-holder[data-id], [data-post-id]").first()
                .map({ (try? $0.attr("data-id")).flatMap { $0.isEmpty ? nil : $0 } ?? ((try? $0.attr("data-post-id")) ?? "") }),
               !postID.isEmpty {
                let body = "action=manga_get_chapters&manga=\(postID)".data(using: .utf8)
                let doc = try await HTTP.document(URL(string: baseURL + "/wp-admin/admin-ajax.php")!, method: "POST", body: body,
                                                  headers: headers.merging(["Content-Type": "application/x-www-form-urlencoded"]) { a, _ in a })
                items = try doc.select("li.wp-manga-chapter").array()
            }
        }
        return items.compactMap { li in
            guard let a = try? li.select("a").first(), let href = try? a.attr("abs:href"), !href.isEmpty else { return nil }
            let label = ((try? a.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let date = Soup.text(li, "span.chapter-release-date i") ?? Soup.text(li, "span.chapter-release-date")
                ?? (try? li.select("span.chapter-release-date a").first()?.attr("title"))
            return SourceChapter(source: id, ref: path(of: href, base: baseURL),
                                 number: ChapterKey.parse(label) ?? ChapterKey.parse(href),
                                 title: label, date: Soup.parseDate(date))
        }
    }

    @SoupActor func pages(for chapter: SourceChapter) async throws -> [Page] {
        var url = absolute(chapter.ref, base: baseURL)
        if !chapter.ref.contains("style=") {
            url = HTTP.url(url.absoluteString, [("style", "list")])
        }
        let doc = try await HTTP.document(url, headers: ["Referer": baseURL + "/"])
        var urls = try doc.select("div.page-break img, .reading-content img, #chapter-video-frame img").array().compactMap(Soup.imageURL)
        if urls.isEmpty { urls = pagesFromScripts(doc) }
        if urls.isEmpty { throw SourceError.noPages }
        return urls.map { Page(url: $0, headers: imageHeaders) }
    }
}

// MARK: - MangaThemesia (WordPress theme used by many scanlation groups)

struct ThemesiaSource: MangaSource {
    let id: SourceID
    let name: String
    let defaultBaseURL: String
    var mangaPath = "manga"
    var isAdult = false

    @SoupActor func search(_ query: String) async throws -> [SourceManga] {
        let doc = try await HTTP.document(HTTP.url(baseURL + "/", [("s", query)]))
        var out: [SourceManga] = []
        for a in try doc.select("div.bsx a, div.bs a, .listupd a[href*=/\(mangaPath)/]").array() {
            let ref = path(of: try a.attr("abs:href"), base: baseURL)
            guard !ref.isEmpty, !out.contains(where: { $0.ref == ref }) else { continue }
            let title = Soup.text(a, ".tt") ?? (try? a.attr("title")).flatMap { $0.isEmpty ? nil : $0 } ?? ((try? a.text()) ?? ref)
            out.append(SourceManga(source: id, ref: ref, title: title,
                                   coverURL: try a.select("img").first().flatMap(Soup.imageURL)))
        }
        return out
    }

    @SoupActor func chapters(for manga: SourceManga) async throws -> [SourceChapter] {
        let doc = try await HTTP.document(absolute(manga.ref, base: baseURL))
        var items = try doc.select("#chapterlist li, .eplister li").array()
        if items.isEmpty { items = try doc.select("li:has(a[href*=chapter])").array() }
        return items.compactMap { li in
            guard let a = try? li.select("a").first(), let href = try? a.attr("abs:href"), !href.isEmpty else { return nil }
            let label = Soup.text(li, ".chapternum") ?? Soup.text(li, ".epl-num") ?? ((try? a.text()) ?? "")
            let date = Soup.text(li, ".chapterdate") ?? Soup.text(li, ".epl-date")
            let num = (try? li.attr("data-num")).flatMap { Double($0) } ?? ChapterKey.parse(label) ?? ChapterKey.parse(href)
            return SourceChapter(source: id, ref: path(of: href, base: baseURL), number: num, title: label, date: Soup.parseDate(date))
        }
    }

    @SoupActor func pages(for chapter: SourceChapter) async throws -> [Page] {
        let doc = try await HTTP.document(absolute(chapter.ref, base: baseURL), headers: ["Referer": baseURL + "/"])
        var urls = pagesFromScripts(doc)
        if urls.isEmpty { urls = try doc.select("#readerarea img").array().compactMap(Soup.imageURL) }
        if urls.isEmpty { throw SourceError.noPages }
        return urls.map { Page(url: $0, headers: imageHeaders) }
    }
}

// MARK: - Manganato family (Natomanga, MangaKakalot, Nelomanga)

struct NatoSource: MangaSource {
    let id: SourceID
    let name: String
    let defaultBaseURL: String

    @SoupActor func search(_ query: String) async throws -> [SourceManga] {
        let q = query.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        let doc = try await HTTP.document(URL(string: "\(baseURL)/search/story/\(q)")!)
        var out: [SourceManga] = []
        for item in try doc.select(".story_item, .search-story-item, .list-story-item").array() {
            guard let a = try item.select("h3 a, .story_name a, a.item-title, a[href*=/manga/]").first() else { continue }
            let ref = path(of: try a.attr("abs:href"), base: baseURL)
            guard !ref.isEmpty, !out.contains(where: { $0.ref == ref }) else { continue }
            let title = (try? a.text()).flatMap { $0.isEmpty ? nil : $0 } ?? (try? a.attr("title")) ?? ref
            out.append(SourceManga(source: id, ref: ref, title: title,
                                   coverURL: try item.select("img").first().flatMap(Soup.imageURL)))
        }
        return out
    }

    @SoupActor func chapters(for manga: SourceManga) async throws -> [SourceChapter] {
        let doc = try await HTTP.document(absolute(manga.ref, base: baseURL))
        var rows = try doc.select(".chapter-list .row, ul.row-content-chapter li").array()
        if rows.isEmpty { rows = try doc.select("li:has(a[href*=chapter])").array() }
        return rows.compactMap { row in
            guard let a = try? row.select("a").first(), let href = try? a.attr("abs:href"), !href.isEmpty else { return nil }
            let label = ((try? a.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let date = (try? row.select("span[title]").last()?.attr("title")) ?? Soup.text(row, ".chapter-time")
            return SourceChapter(source: id, ref: path(of: href, base: baseURL),
                                 number: ChapterKey.parse(href) ?? ChapterKey.parse(label), title: label,
                                 date: Soup.parseDate(date))
        }
    }

    @SoupActor func pages(for chapter: SourceChapter) async throws -> [Page] {
        let doc = try await HTTP.document(absolute(chapter.ref, base: baseURL), headers: ["Referer": baseURL + "/"])
        var urls = try doc.select(".container-chapter-reader img").array().compactMap(Soup.imageURL)
        if urls.isEmpty { urls = pagesFromScripts(doc) }
        if urls.isEmpty { throw SourceError.noPages }
        return urls.map { Page(url: $0, headers: imageHeaders) }
    }
}

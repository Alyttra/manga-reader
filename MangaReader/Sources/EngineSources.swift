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

/// Last-resort page finder: chapter images usually share one folder, so pick the folder
/// that holds the most images on the page (at least 3).
private func pagesByDirectory(_ doc: Document) -> [URL] {
    guard let imgs = try? doc.select("img").array() else { return [] }
    var groups: [String: [URL]] = [:]
    var order: [String] = []
    for img in imgs {
        guard let u = Soup.imageURL(img) else { continue }
        let ext = u.pathExtension.lowercased()
        guard ["jpg", "jpeg", "png", "webp", "gif", "avif"].contains(ext) else { continue }
        let dir = u.deletingLastPathComponent().absoluteString
        if groups[dir] == nil { order.append(dir) }
        if !(groups[dir]?.contains(u) ?? false) { groups[dir, default: []].append(u) }
    }
    guard let best = order.max(by: { (groups[$0]?.count ?? 0) < (groups[$1]?.count ?? 0) }),
          let urls = groups[best], urls.count >= 3 else { return [] }
    return urls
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
        if urls.isEmpty { urls = pagesByDirectory(doc) }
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
        if urls.isEmpty { urls = pagesByDirectory(doc) }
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
        // Newer Manganato-family sites load chapters from a JSON API instead of the page.
        let slug = manga.ref.split(separator: "/").last.map(String.init) ?? manga.ref
        if let fromAPI = try? await chaptersFromAPI(slug: slug), !fromAPI.isEmpty { return fromAPI }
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
        if urls.isEmpty { urls = pagesByDirectory(doc) }
        if urls.isEmpty { throw SourceError.noPages }
        return urls.map { Page(url: $0, headers: imageHeaders) }
    }

    /// GET {base}/api/manga/{slug}/chapters. The exact JSON shape isn't documented, so this reads
    /// any list of objects that carry a chapter slug and name.
    private func chaptersFromAPI(slug: String) async throws -> [SourceChapter] {
        let url = HTTP.url("\(baseURL)/api/manga/\(slug)/chapters", [("limit", "-1"), ("offset", "0")])
        let data = try await HTTP.data(url, headers: ["Referer": "\(baseURL)/manga/\(slug)", "Accept": "application/json",
                                                       "X-Requested-With": "XMLHttpRequest"])
        let json = try JSONSerialization.jsonObject(with: data)
        var rows: [[String: Any]] = []
        func walk(_ v: Any) {
            if let arr = v as? [[String: Any]], arr.contains(where: { $0["chapter_slug"] != nil || $0["slug"] != nil }) {
                rows.append(contentsOf: arr)
            } else if let dict = v as? [String: Any] {
                dict.values.forEach(walk)
            } else if let arr = v as? [Any] {
                arr.forEach(walk)
            }
        }
        walk(json)
        return rows.compactMap { r in
            guard let chSlug = (r["chapter_slug"] ?? r["slug"]) as? String else { return nil }
            let name = (r["chapter_name"] ?? r["name"] ?? r["title"]) as? String ?? chSlug
            let num = (r["chapter_num"] as? Double) ?? (r["chapter_num"] as? String).flatMap { Double($0) }
                ?? ChapterKey.parse(chSlug) ?? ChapterKey.parse(name)
            let date = ((r["updated_at"] ?? r["created_at"]) as? String).flatMap { Soup.parseDate($0) }
            return SourceChapter(source: id, ref: "/manga/\(slug)/\(chSlug)", number: num, title: name, date: date)
        }
    }
}

// MARK: - Manga18fx (its own layout: /search?q=, Themesia-like cards)

struct Manga18fxSource: MangaSource {
    let id: SourceID = "manga18fx"
    let name = "Manga18fx"
    let defaultBaseURL = "https://manga18fx.com"
    let isAdult = true

    @SoupActor func search(_ query: String) async throws -> [SourceManga] {
        let doc = try await HTTP.document(HTTP.url(baseURL + "/search", [("q", query)]))
        var out: [SourceManga] = []
        for item in try doc.select(".bsx-item, .page-item").array() {
            guard let a = try item.select("h3 a, .tt a, a[href*=/manga/]").first() else { continue }
            let ref = path(of: try a.attr("abs:href"), base: baseURL)
            guard ref.contains("/manga/"), !ref.contains("/chapter"), !out.contains(where: { $0.ref == ref }) else { continue }
            let title = (try? a.attr("title")).flatMap { $0.isEmpty ? nil : $0 } ?? ((try? a.text()) ?? ref)
            out.append(SourceManga(source: id, ref: ref, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                                   coverURL: try item.select("img").first().flatMap(Soup.imageURL)))
        }
        return out
    }

    @SoupActor func chapters(for manga: SourceManga) async throws -> [SourceChapter] {
        let doc = try await HTTP.document(absolute(manga.ref, base: baseURL))
        var seen = Set<String>()
        var out: [SourceChapter] = []
        for a in try doc.select("a[href*=\(manga.ref)/chapter]").array() {
            let href = path(of: try a.attr("abs:href"), base: baseURL)
            guard seen.insert(href).inserted else { continue }
            let label = ((try? a.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let row = a.parent()
            let date = Soup.text(row, ".chapter-time") ?? Soup.text(row, "span.chapter-release-date") ?? Soup.text(row, "span")
            out.append(SourceChapter(source: id, ref: href, number: ChapterKey.parse(href) ?? ChapterKey.parse(label),
                                     title: label.isEmpty ? nil : label, date: Soup.parseDate(date)))
        }
        return out
    }

    @SoupActor func pages(for chapter: SourceChapter) async throws -> [Page] {
        let doc = try await HTTP.document(absolute(chapter.ref, base: baseURL), headers: ["Referer": baseURL + "/"])
        var urls = try doc.select(".read-content img, .page-break img, .reading-content img, #chapter-images img").array()
            .compactMap(Soup.imageURL)
        if urls.isEmpty { urls = pagesFromScripts(doc) }
        if urls.isEmpty { urls = pagesByDirectory(doc) }
        if urls.isEmpty { throw SourceError.noPages }
        return urls.map { Page(url: $0, headers: imageHeaders) }
    }
}

// MARK: - Tag browsing

extension MadaraSource: TagBrowsable {
    // Madara's advanced search ANDs several genres (op=1) and lists genres on each result.
    var tagCapabilities: TagCapabilities { .init(include: .multiple, exclude: false, resultsListTags: true) }

    @SoupActor func fetchTags() async throws -> [SourceTag] {
        let doc = try await HTTP.document(HTTP.url(baseURL + "/", [("s", ""), ("post_type", "wp-manga")]))
        var tags: [SourceTag] = []
        for box in try doc.select("div.checkbox-group div.checkbox, .genres-filter .checkbox").array() {
            guard let input = try box.select("input").first(), let value = try? input.attr("value"), !value.isEmpty else { continue }
            let name = TagParse.cleanName(Soup.text(box, "label") ?? value)
            tags.append(SourceTag(source: id, value: value, name: name))
        }
        if tags.isEmpty {
            // Fall back to the genre menu that every Madara page links to.
            let home = try await HTTP.document(URL(string: baseURL + "/")!)
            for a in try home.select("a[href*=/manga-genre/]").array() {
                guard let slug = TagParse.slug(after: "/manga-genre/", in: try a.attr("href")) else { continue }
                tags.append(SourceTag(source: id, value: slug, name: TagParse.cleanName((try? a.text()) ?? slug)))
            }
        }
        return TagParse.dedupe(tags)
    }

    @SoupActor func browse(include: [SourceTag], exclude: [SourceTag], sort: BrowseSort, page: Int, ratings: [String], languages: [String]) async throws -> [BrowseHit] {
        let order: String
        switch sort {
        case .latest: order = "latest"
        case .newest: order = "new-manga"
        default: order = "views"
        }
        var q: [(String, String)] = [("s", ""), ("post_type", "wp-manga"), ("op", "1"), ("m_orderby", order)]
        q += include.map { ("genre[]", $0.value) }
        let base = baseURL + (page > 1 ? "/page/\(page)/" : "/")
        let doc = try await HTTP.document(HTTP.url(base, q))
        var out: [BrowseHit] = []
        for item in try doc.select("div.c-tabs-item__content, div.page-item-detail, .manga__item").array() {
            guard let a = try item.select(".post-title a, h3 a, h4 a, a[href*=/\(mangaPath)/]").first() else { continue }
            let ref = path(of: try a.attr("abs:href"), base: baseURL)
            guard !ref.isEmpty, !out.contains(where: { $0.manga.ref == ref }) else { continue }
            let title = (try? a.text()).flatMap { $0.isEmpty ? nil : $0 } ?? (try? a.attr("title")) ?? ref
            var genres = try item.select(".mg_genres a, .genres a, a[href*=/manga-genre/]").array().compactMap { try? $0.text() }
            if genres.isEmpty, let line = Soup.text(item, ".mg_genres .summary-content") {
                genres = line.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            }
            var manga = SourceManga(source: id, ref: ref, title: title,
                                    coverURL: try item.select("img").first().flatMap(Soup.imageURL))
            if !genres.isEmpty { manga.contentRating = ContentRating.from(tagKeys: Set(genres.map(TagMerger.key))).rawValue }
            out.append(BrowseHit(manga: manga, tagNames: genres.isEmpty ? nil : genres))
        }
        return out
    }
}

extension ThemesiaSource: TagBrowsable {
    // The /manga/ filter page takes genre[]=id to include and genre[]=-id to exclude.
    var tagCapabilities: TagCapabilities { .init(include: .multiple, exclude: true, resultsListTags: false) }

    @SoupActor func fetchTags() async throws -> [SourceTag] {
        let doc = try await HTTP.document(URL(string: "\(baseURL)/\(mangaPath)/")!)
        var tags: [SourceTag] = []
        for li in try doc.select("ul.genrez li, .dropdown-menu.c4 li").array() {
            guard let input = try li.select("input").first(), let value = try? input.attr("value"), !value.isEmpty else { continue }
            tags.append(SourceTag(source: id, value: value, name: TagParse.cleanName(Soup.text(li, "label") ?? value)))
        }
        if tags.isEmpty {
            for a in try doc.select("a[href*=/genres/]").array() {
                guard let slug = TagParse.slug(after: "/genres/", in: try a.attr("href")) else { continue }
                tags.append(SourceTag(source: id, value: slug, name: TagParse.cleanName((try? a.text()) ?? slug)))
            }
        }
        return TagParse.dedupe(tags)
    }

    @SoupActor func browse(include: [SourceTag], exclude: [SourceTag], sort: BrowseSort, page: Int, ratings: [String], languages: [String]) async throws -> [BrowseHit] {
        let order: String
        switch sort {
        case .latest: order = "update"
        case .newest: order = "latest"
        default: order = "popular"
        }
        var q: [(String, String)] = [("page", String(page)), ("order", order), ("status", ""), ("type", "")]
        q += include.map { ("genre[]", $0.value) }
        q += exclude.map { ("genre[]", "-" + $0.value) }
        let doc = try await HTTP.document(HTTP.url("\(baseURL)/\(mangaPath)/", q))
        var out: [BrowseHit] = []
        for a in try doc.select("div.bsx a, div.bs a, .listupd a[href*=/\(mangaPath)/]").array() {
            let ref = path(of: try a.attr("abs:href"), base: baseURL)
            guard !ref.isEmpty, !out.contains(where: { $0.manga.ref == ref }) else { continue }
            let title = Soup.text(a, ".tt") ?? (try? a.attr("title")).flatMap { $0.isEmpty ? nil : $0 } ?? ((try? a.text()) ?? ref)
            out.append(BrowseHit(manga: SourceManga(source: id, ref: ref, title: title,
                                                    coverURL: try a.select("img").first().flatMap(Soup.imageURL))))
        }
        return out
    }
}

extension NatoSource: TagBrowsable {
    // One genre per listing page, no exclusions, no genres on the cards.
    var tagCapabilities: TagCapabilities { .init(include: .single, exclude: false, resultsListTags: false) }

    @SoupActor func fetchTags() async throws -> [SourceTag] {
        let doc = try await HTTP.document(URL(string: baseURL + "/")!)
        var tags: [SourceTag] = []
        for a in try doc.select("a[href*=/genre/], a[href*=/genre-]").array() {
            let href = try a.attr("href")
            let slug = TagParse.slug(after: "/genre/", in: href)
                ?? href.range(of: #"/genre-[^/?#]+"#, options: .regularExpression).map { String(href[$0].dropFirst()) }
            guard let slug, slug != "all" else { continue }
            let name = TagParse.cleanName((try? a.text()) ?? slug)
            guard !name.isEmpty, name.lowercased() != "all" else { continue }
            tags.append(SourceTag(source: id, value: slug, name: name))
        }
        return TagParse.dedupe(tags)
    }

    @SoupActor func browse(include: [SourceTag], exclude: [SourceTag], sort: BrowseSort, page: Int, ratings: [String], languages: [String]) async throws -> [BrowseHit] {
        let type: String
        switch sort {
        case .latest: type = "latest"
        case .newest: type = "newest"
        default: type = "topview"
        }
        let url: URL
        if let tag = include.first {
            let p = tag.value.hasPrefix("genre-") ? "/\(tag.value)" : "/genre/\(tag.value)"
            url = HTTP.url(baseURL + p, [("type", type), ("page", String(page))])
        } else {
            url = HTTP.url(baseURL + "/genre/all", [("type", type), ("page", String(page))])
        }
        let doc = try await HTTP.document(url)
        var out: [BrowseHit] = []
        for item in try doc.select(".list-truyen-item-wrap, .content-genres-item, .list-comic-item-wrap, .story_item, .list-story-item").array() {
            guard let a = try item.select("h3 a, a.genres-item-name, a.list-story-item, a[href*=/manga/]").first() else { continue }
            let ref = path(of: try a.attr("abs:href"), base: baseURL)
            guard !ref.isEmpty, !out.contains(where: { $0.manga.ref == ref }) else { continue }
            let title = (try? a.attr("title")).flatMap { $0.isEmpty ? nil : $0 } ?? (try? a.text()) ?? ref
            out.append(BrowseHit(manga: SourceManga(source: id, ref: ref, title: title,
                                                    coverURL: try item.select("img").first().flatMap(Soup.imageURL))))
        }
        return out
    }
}

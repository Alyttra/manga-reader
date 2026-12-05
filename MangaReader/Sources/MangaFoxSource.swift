import Foundation
import SwiftSoup

/// fanfox.net (MangaFox). Pages come from the mobile site's scrolling reader, which lists every image.
struct MangaFoxSource: MangaSource {
    let id: SourceID = "mangafox"
    let name = "MangaFox"
    let defaultBaseURL = "https://fanfox.net"
    private let mobile = "https://m.fanfox.net"
    private let cookie = ["Cookie": "isAdult=1"]

    var imageHeaders: [String: String] { ["Referer": mobile + "/"] }

    @SoupActor func search(_ query: String) async throws -> [SourceManga] {
        let doc = try await HTTP.document(HTTP.url(baseURL + "/search", [("title", query), ("page", "1")]), headers: cookie)
        var items = try doc.select("ul.manga-list-4-list > li").array()
        if items.isEmpty { items = try doc.select("li:has(a[href*=/manga/])").array() }
        var out: [SourceManga] = []
        for li in items {
            guard let a = try li.select("a[href*=/manga/]").first(),
                  let ref = slug(try a.attr("href")) else { continue }
            let title = Soup.text(li, ".manga-list-4-item-title a")
                ?? (try? a.attr("title")).flatMap { $0.isEmpty ? nil : $0 }
                ?? Soup.text(li, "p a") ?? ref
            let cover = try li.select("img").first().flatMap(Soup.imageURL)
            if out.contains(where: { $0.ref == ref }) { continue }
            out.append(SourceManga(source: id, ref: ref, title: title, coverURL: cover,
                                   summary: Soup.text(li, ".manga-list-4-item-tip:last-child")))
        }
        return out
    }

    @SoupActor func chapters(for manga: SourceManga) async throws -> [SourceChapter] {
        let doc = try await HTTP.document(URL(string: "\(baseURL)/manga/\(manga.ref)/")!, headers: cookie)
        var links = try doc.select("ul.detail-main-list li a").array()
        if links.isEmpty { links = try doc.select("a[href*=/manga/\(manga.ref)/][href$=.html]").array() }
        var out: [SourceChapter] = []
        var seen = Set<String>()
        for a in links {
            let href = try a.attr("href")
            guard href.contains("/manga/"), let range = href.range(of: "/manga/") else { continue }
            let path = String(href[range.lowerBound...])
            if !seen.insert(path).inserted { continue }
            let label = Soup.text(a, ".title3") ?? (try? a.attr("title")) ?? (try? a.text()) ?? ""
            let number = path.range(of: #"/c[0-9]+(\.[0-9]+)?/"#, options: .regularExpression)
                .flatMap { Double(path[$0].trimmingCharacters(in: CharacterSet(charactersIn: "/c"))) }
                ?? ChapterKey.parse(label)
            let volume = path.range(of: #"/v([0-9A-Za-z.]+)/"#, options: .regularExpression)
                .map { String(path[$0]).trimmingCharacters(in: CharacterSet(charactersIn: "/v")) }
            out.append(SourceChapter(source: id, ref: path, number: number, volume: volume, title: label,
                                     date: Soup.parseDate(Soup.text(a, ".title2"))))
        }
        return out
    }

    @SoupActor func pages(for chapter: SourceChapter) async throws -> [Page] {
        // /manga/<slug>/v01/c001/1.html -> m.fanfox.net/roll_manga/<slug>/v01/c001/1.html
        let rollPath = chapter.ref.replacingOccurrences(of: "/manga/", with: "/roll_manga/")
        let doc = try await HTTP.document(URL(string: mobile + rollPath)!, headers: cookie.merging(["Referer": mobile + "/"]) { a, _ in a })
        var imgs = try doc.select("#viewer img").array()
        if imgs.isEmpty { imgs = try doc.select("img[data-original]").array() }
        let urls = imgs.compactMap(Soup.imageURL).filter { !$0.absoluteString.contains("/media/") && !$0.absoluteString.contains("loading") }
        if urls.isEmpty { throw SourceError.parse("MangaFox reader") }
        return urls.map { Page(url: $0, headers: imageHeaders) }
    }

    private func slug(_ href: String) -> String? {
        guard let r = href.range(of: "/manga/") else { return nil }
        let s = href[r.upperBound...].split(separator: "/").first.map(String.init)
        return (s?.isEmpty ?? true) ? nil : s
    }
}

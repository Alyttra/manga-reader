import Foundation
import SwiftSoup

/// Everything a site needs to provide. Add a site by writing one of these (or configuring an engine below).
protocol MangaSource {
    var id: SourceID { get }
    var name: String { get }
    /// The site's built-in address. Users can override it in Settings when a site moves.
    var defaultBaseURL: String { get }
    /// True for sources with a fixed API, where changing the address makes no sense.
    var isAPI: Bool { get }
    /// True for sites that mostly host adult content; they start disabled.
    var isAdult: Bool { get }
    var imageHeaders: [String: String] { get }

    func search(_ query: String) async throws -> [SourceManga]
    func chapters(for manga: SourceManga) async throws -> [SourceChapter]
    func pages(for chapter: SourceChapter) async throws -> [Page]
}

extension MangaSource {
    var isAdult: Bool { false }
    var isAPI: Bool { false }
    var baseURL: String {
        if let o = SourceConfig.domainOverrides[id], !o.isEmpty { return o }
        return defaultBaseURL
    }
    var imageHeaders: [String: String] { ["Referer": baseURL + "/"] }
}

/// SwiftSoup is not safe to use from several threads at once, so all HTML parsing and reading
/// runs on this one serial actor. Network waits still overlap, so sources load in parallel.
@globalActor actor SoupActor {
    static let shared = SoupActor()
}

/// Global options sources read (set from settings by the store).
enum SourceConfig {
    static var language = "en"
    static var contentRatings = ["safe", "suggestive"]
    static var dataSaver = false
    static var domainOverrides: [SourceID: String] = [:]
}

enum SourceError: LocalizedError {
    case noPages
    case parse(String)
    case disabled

    var errorDescription: String? {
        switch self {
        case .noPages: return "This chapter has no readable pages on this source."
        case .parse(let what): return "The site's layout changed (\(what))."
        case .disabled: return "No source could load this chapter."
        }
    }
}

enum HTTPError: LocalizedError {
    case status(Int, String)
    case hostNotFound(String)
    case badImage

    var errorDescription: String? {
        switch self {
        case .status(let code, let host):
            if code == 403 || code == 503 {
                return "\(host) blocked the app (HTTP \(code)). Try Unlock in Settings › Sources."
            }
            return "\(host) answered HTTP \(code)."
        case .hostNotFound(let host): return "\(host) no longer exists. The site probably moved: use Change address in Settings › Sources."
        case .badImage: return "An image could not be read."
        }
    }
}

enum HTTP {
    static let safariUA = "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.httpCookieAcceptPolicy = .always
        c.httpShouldSetCookies = true
        c.httpMaximumConnectionsPerHost = 6
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    static func data(_ url: URL, method: String = "GET", body: Data? = nil, headers: [String: String] = [:]) async throws -> Data {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.httpBody = body
        req.setValue(safariUA, forHTTPHeaderField: "User-Agent")
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: req)
        } catch let e as URLError where e.code == .cannotFindHost || e.code == .dnsLookupFailed {
            throw HTTPError.hostNotFound(url.host ?? "site")
        }
        let (data, response) = result
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw HTTPError.status(http.statusCode, url.host ?? "server")
        }
        return data
    }

    static func string(_ url: URL, method: String = "GET", body: Data? = nil, headers: [String: String] = [:]) async throws -> String {
        let d = try await data(url, method: method, body: body, headers: headers)
        return String(decoding: d, as: UTF8.self)
    }

    @SoupActor static func document(_ url: URL, method: String = "GET", body: Data? = nil, headers: [String: String] = [:]) async throws -> Document {
        let html: String
        do {
            html = try await string(url, method: method, body: body, headers: headers)
        } catch HTTPError.status(let code, _) where (code == 403 || code == 503 || code == 429) && method == "GET" {
            // The site wants a real browser: load the page in a hidden web view instead.
            html = try await WebFetcher.shared.html(url)
        }
        return try SwiftSoup.parse(html, url.absoluteString)
    }

    static func json<T: Decodable>(_ type: T.Type, _ url: URL, headers: [String: String] = [:]) async throws -> T {
        let d = try await data(url, headers: headers)
        return try JSONDecoder().decode(T.self, from: d)
    }

    static func url(_ base: String, _ query: [(String, String)] = []) -> URL {
        var c = URLComponents(string: base)!
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        return c.url!
    }
}

/// Small SwiftSoup helpers shared by the HTML sources.
enum Soup {
    /// Best image URL of an <img>, handling the lazy-load attributes sites use.
    static func imageURL(_ img: Element) -> URL? {
        for attr in ["data-src", "data-lazy-src", "data-original", "data-cfsrc", "data-url", "src"] {
            if let v = try? img.attr("abs:" + attr).trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty,
               !v.hasPrefix("data:"), let u = URL(string: v.replacingOccurrences(of: " ", with: "%20")) {
                return u
            }
            if let raw = try? img.attr(attr).trimmingCharacters(in: .whitespacesAndNewlines), raw.hasPrefix("//"),
               let u = URL(string: "https:" + raw) {
                return u
            }
        }
        if let srcset = try? img.attr("srcset"), let first = srcset.split(separator: " ").first, let u = URL(string: String(first)) {
            return u
        }
        return nil
    }

    static func text(_ e: Element?, _ selector: String) -> String? {
        guard let e, let found = try? e.select(selector).first() else { return nil }
        let t = (try? found.text())?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty ?? true) ? nil : t
    }

    static func parseDate(_ text: String?) -> Date? {
        guard var t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: t) { return d }
        let lower = t.lowercased()
        // Relative dates: "3 days ago", "an hour ago", "Today".
        if lower.contains("today") || lower.contains("just now") { return Date() }
        if lower.contains("yesterday") { return Date().addingTimeInterval(-86400) }
        if lower.contains("ago") {
            let n = Double(lower.split(separator: " ").first.flatMap { Double($0) } ?? 1)
            let unit: Double
            if lower.contains("min") { unit = 60 } else if lower.contains("hour") { unit = 3600 }
            else if lower.contains("day") { unit = 86400 } else if lower.contains("week") { unit = 604800 }
            else if lower.contains("month") { unit = 2_592_000 } else if lower.contains("year") { unit = 31_536_000 }
            else { unit = 1 }
            return Date().addingTimeInterval(-n * unit)
        }
        t = t.replacingOccurrences(of: ",", with: "")
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["MMMM d yyyy", "MMM d yyyy", "MMM dd yyyy", "dd/MM/yyyy", "MM/dd/yyyy", "yyyy-MM-dd", "MMM dd yy", "d MMMM yyyy"] {
            f.dateFormat = fmt
            if let d = f.date(from: t) { return d }
        }
        return nil
    }
}

enum SourceRegistry {
    /// Every site the app knows. Order here is the default preference order.
    static let all: [any MangaSource] = [
        MangaDexSource(),
        WeebCentralSource(),
        MangaFoxSource(),
        NatoSource(id: "natomanga", name: "Natomanga", defaultBaseURL: "https://www.manganami.com"),
        NatoSource(id: "mangakakalot", name: "MangaKakalot", defaultBaseURL: "https://www.kakamanga.com"),
        NatoSource(id: "nelomanga", name: "Manganato", defaultBaseURL: "https://www.manganato.gg"),
        MadaraSource(id: "mangaread", name: "MangaRead", defaultBaseURL: "https://www.mangaread.org"),
        MadaraSource(id: "toonily", name: "Toonily", defaultBaseURL: "https://toonily.com", mangaPath: "webtoon", isAdult: true),
        MadaraSource(id: "manhuaus", name: "Manhuaus", defaultBaseURL: "https://manhuaus.com"),
        MadaraSource(id: "manhuaplus", name: "ManhuaPlus", defaultBaseURL: "https://manhuaplus.org"),
        MadaraSource(id: "kunmanga", name: "KunManga", defaultBaseURL: "https://kunmanga.com"),
        MadaraSource(id: "mangatx", name: "MangaTX", defaultBaseURL: "https://mangatx.cc"),
        MadaraSource(id: "manhwaclan", name: "ManhwaClan", defaultBaseURL: "https://manhwaclan.com"),
        MadaraSource(id: "mangaclash", name: "MangaClash", defaultBaseURL: "https://mangaclash.com"),
        MadaraSource(id: "hiperdex", name: "Hiperdex", defaultBaseURL: "https://hiperdex.com", isAdult: true),
        MadaraSource(id: "manga18fx", name: "Manga18fx", defaultBaseURL: "https://manga18fx.com", isAdult: true),
        ThemesiaSource(id: "mangagalaxy", name: "Manga Galaxy", defaultBaseURL: "https://mangagalaxy.org"),
        ThemesiaSource(id: "drakecomic", name: "Drake Comic", defaultBaseURL: "https://drakecomic.org"),
        ThemesiaSource(id: "rizzcomic", name: "Rizz Fables", defaultBaseURL: "https://rizzfables.com", mangaPath: "series"),
        ThemesiaSource(id: "kingofshojo", name: "King of Shojo", defaultBaseURL: "https://kingofshojo.com"),
        ThemesiaSource(id: "nightscans", name: "Night Scans", defaultBaseURL: "https://nightsup.net", mangaPath: "series"),
    ]

    private static let byID: [SourceID: any MangaSource] = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    static func source(_ id: SourceID) -> (any MangaSource)? { byID[id] }
    static func name(_ id: SourceID) -> String { byID[id]?.name ?? id }
    static var defaultOrder: [SourceID] { all.map { $0.id } }
    static var defaultDisabled: Set<SourceID> { Set(all.filter { $0.isAdult }.map { $0.id }) }
}

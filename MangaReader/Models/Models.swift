import Foundation

/// Identifier of a source, e.g. "mangadex" or "toonily". Plain strings so new sites are cheap to add.
typealias SourceID = String

/// A manga as one source knows it.
struct SourceManga: Codable, Hashable, Identifiable {
    var source: SourceID
    /// Source-specific reference (an id, slug or path).
    var ref: String
    var title: String
    var altTitles: [String] = []
    var coverURL: URL?
    var summary: String?
    var authors: [String] = []
    var status: String?
    var originalLanguage: String?
    /// "safe", "suggestive", "erotica" or "pornographic" when the site says (MangaDex) or its genres show it.
    var contentRating: String?
    /// The MyAnimeList id, when the site links to it (MangaDex does).
    var malID: Int?

    var id: String { source + ":" + ref }
}

/// A chapter as one source knows it.
struct SourceChapter: Codable, Hashable, Identifiable {
    var source: SourceID
    var ref: String
    var number: Double?
    var volume: String?
    var title: String?
    var group: String?
    var date: Date?

    var id: String { source + ":" + ref }

    /// Key used to line up the same chapter across sources.
    var mergeKey: String {
        if let number { return ChapterKey.format(number) }
        let t = TitleMatcher.normalize(title ?? "")
        return t.isEmpty ? "oneshot" : "t:" + t
    }
}

enum ChapterKey {
    static func format(_ n: Double) -> String {
        if n.rounded() == n, abs(n) < 1e9 { return String(Int(n)) }
        var s = String(format: "%.3f", n)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    /// Pulls a chapter number out of text like "Chapter 12.5", "Ch.012", "Episode 3".
    static func parse(_ text: String) -> Double? {
        let patterns = [
            #"(?i)(?:chapter|chap|ch|episode|ep)\.?\s*([0-9]+(?:\.[0-9]+)?)"#,
            #"(?i)/c([0-9]+(?:\.[0-9]+)?)/"#,
            #"(?i)chapter-([0-9]+(?:[-.][0-9]+)?)"#,
            #"([0-9]+(?:\.[0-9]+)?)"#,
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            if let m = re.firstMatch(in: text, range: range), m.numberOfRanges > 1,
               let r = Range(m.range(at: 1), in: text) {
                let s = text[r].replacingOccurrences(of: "-", with: ".")
                if let d = Double(s) { return d }
            }
        }
        return nil
    }
}

/// One image of a chapter, plus the headers its host requires.
struct Page: Hashable {
    var url: URL
    var headers: [String: String] = [:]
}

/// The mode the reader actually shows: a title's layout combined with the shared swipe direction.
enum ReadingMode: String, Codable, CaseIterable, Identifiable {
    case pagedRTL, pagedLTR, vertical
    var id: String { rawValue }

    init(layout: ReadingLayout, direction: PageDirection) {
        switch layout {
        case .vertical: self = .vertical
        case .paged: self = direction == .rtl ? .pagedRTL : .pagedLTR
        }
    }
}

/// Saved per title: vertical scroll or page swipe.
enum ReadingLayout: String, Codable, CaseIterable, Identifiable {
    case paged, vertical
    var id: String { rawValue }
    var label: String {
        switch self {
        case .paged: return "Swipe pages"
        case .vertical: return "Vertical scroll"
        }
    }
    var icon: String {
        switch self {
        case .paged: return "book.pages"
        case .vertical: return "arrow.up.and.down.text.horizontal"
        }
    }
}

/// One setting shared by every swiped title.
enum PageDirection: String, Codable, CaseIterable, Identifiable {
    case rtl, ltr
    var id: String { rawValue }
    var label: String {
        switch self {
        case .rtl: return "Right to left"
        case .ltr: return "Left to right"
        }
    }
    var icon: String {
        switch self {
        case .rtl: return "arrow.left"
        case .ltr: return "arrow.right"
        }
    }
    var flipped: PageDirection { self == .rtl ? .ltr : .rtl }
}

enum FitMode: String, Codable, CaseIterable, Identifiable {
    case screen, width, height, original
    var id: String { rawValue }
    var label: String {
        switch self {
        case .screen: return "Fit screen"
        case .width: return "Fit width"
        case .height: return "Fit height"
        case .original: return "Original size"
        }
    }
}

enum LibrarySort: String, Codable, CaseIterable, Identifiable {
    case lastRead, dateAdded, title, unread
    var id: String { rawValue }
    var label: String {
        switch self {
        case .lastRead: return "Recently read"
        case .dateAdded: return "Recently added"
        case .title: return "Title"
        case .unread: return "Most unread"
        }
    }
}

/// A manga in the app: one entry, linked to any number of sources.
struct Series: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var altTitles: [String] = []
    var coverURL: URL?
    var coverSource: SourceID?
    var summary: String?
    var authors: [String] = []
    var status: String?
    var originalLanguage: String?
    var links: [SourceManga] = []
    /// Per-manga source order, saved automatically when the user swaps a chapter's source.
    var preferredSources: [SourceID]?
    /// Per-chapter source pins, keyed by chapter merge key.
    var chapterOverrides: [String: SourceID] = [:]
    var inLibrary = false
    var dateAdded = Date()
    var lastRead: Date?
    var readChapters: Set<String> = []
    var lastChapterKey: String?
    var lastPageIndex = 0
    /// Page count of the last chapter read, so Continue knows whether it was finished.
    var lastPageCount: Int?
    /// Scroll or swipe, once the user picks one for this title. Nil means use `autoLayout`.
    var readingLayout: ReadingLayout?
    /// Vertical-scroll page width for this title, as a share of the screen. Nil means the global default.
    var stripWidth: Double?
    var chapterCount = 0
    var latestChapter: Double?
    /// Reading, read or dropped. Nil when the user hasn't set one.
    var readStatus: ReadStatus?
    /// Genre and tag names as the sources list them. Compare through `genreKeys`.
    var genres: [String] = []
    /// When genres were last looked up, so failed lookups aren't retried on every refresh.
    var genresChecked: Date?
    /// Every chapter key seen so far. Nil until the first check, which only records a baseline.
    var knownChapters: Set<String>?

    init(from manga: SourceManga) {
        id = manga.id
        title = manga.title
        altTitles = manga.altTitles
        coverURL = manga.coverURL
        coverSource = manga.source
        summary = manga.summary
        authors = manga.authors
        status = manga.status
        originalLanguage = manga.originalLanguage
        links = [manga]
    }

    func link(for source: SourceID) -> SourceManga? { links.first { $0.source == source } }

    mutating func setLink(_ manga: SourceManga) {
        links.removeAll { $0.source == manga.source }
        links.append(manga)
        for t in [manga.title] + manga.altTitles where !altTitles.contains(t) && t != title { altTitles.append(t) }
        if summary?.isEmpty ?? true { summary = manga.summary }
        if authors.isEmpty { authors = manga.authors }
        if coverURL == nil { coverURL = manga.coverURL; coverSource = manga.source }
        if originalLanguage == nil { originalLanguage = manga.originalLanguage }
    }

    var unreadCount: Int { max(0, chapterCount - readChapters.count) }

    /// Manhwa, manhua and webtoons start in vertical scroll; everything else starts in swipe.
    var autoLayout: ReadingLayout {
        if let lang = originalLanguage?.lowercased(), lang.hasPrefix("ko") || lang.hasPrefix("zh") { return .vertical }
        let stripTags: Set<String> = ["longstrip", "manhwa", "manhua", "webtoon", "webtoons"]
        if !genreKeys.isDisjoint(with: stripTags) { return .vertical }
        return .paged
    }

    var layout: ReadingLayout { readingLayout ?? autoLayout }

    static let stripWidthRange = 0.4...1.0

    // Tolerant decoding so new fields never wipe a saved library.
    enum CodingKeys: String, CodingKey {
        case id, title, altTitles, coverURL, coverSource, summary, authors, status, originalLanguage, links,
             preferredSources, chapterOverrides, inLibrary, dateAdded, lastRead, readChapters, lastChapterKey,
             lastPageIndex, lastPageCount, readingLayout, stripWidth, chapterCount, latestChapter, readStatus, genres, genresChecked, knownChapters
    }

    private enum LegacyKeys: String, CodingKey { case readingMode }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        altTitles = try c.decodeIfPresent([String].self, forKey: .altTitles) ?? []
        coverURL = try c.decodeIfPresent(URL.self, forKey: .coverURL)
        coverSource = try c.decodeIfPresent(String.self, forKey: .coverSource)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        authors = try c.decodeIfPresent([String].self, forKey: .authors) ?? []
        status = try c.decodeIfPresent(String.self, forKey: .status)
        originalLanguage = try c.decodeIfPresent(String.self, forKey: .originalLanguage)
        links = try c.decodeIfPresent([SourceManga].self, forKey: .links) ?? []
        preferredSources = try c.decodeIfPresent([SourceID].self, forKey: .preferredSources)
        chapterOverrides = try c.decodeIfPresent([String: SourceID].self, forKey: .chapterOverrides) ?? [:]
        inLibrary = try c.decodeIfPresent(Bool.self, forKey: .inLibrary) ?? false
        dateAdded = try c.decodeIfPresent(Date.self, forKey: .dateAdded) ?? Date()
        lastRead = try c.decodeIfPresent(Date.self, forKey: .lastRead)
        readChapters = try c.decodeIfPresent(Set<String>.self, forKey: .readChapters) ?? []
        lastChapterKey = try c.decodeIfPresent(String.self, forKey: .lastChapterKey)
        lastPageIndex = try c.decodeIfPresent(Int.self, forKey: .lastPageIndex) ?? 0
        lastPageCount = try? c.decodeIfPresent(Int.self, forKey: .lastPageCount)
        if let saved = try? c.decodeIfPresent(ReadingLayout.self, forKey: .readingLayout) {
            readingLayout = saved
        } else if let legacy = try? decoder.container(keyedBy: LegacyKeys.self),
                  let old = try? legacy.decodeIfPresent(ReadingMode.self, forKey: .readingMode) {
            // Builds before per-title layouts stored the direction too; only the layout is kept.
            readingLayout = old == .vertical ? .vertical : .paged
        }
        stripWidth = try? c.decodeIfPresent(Double.self, forKey: .stripWidth)
        chapterCount = try c.decodeIfPresent(Int.self, forKey: .chapterCount) ?? 0
        latestChapter = try c.decodeIfPresent(Double.self, forKey: .latestChapter)
        readStatus = try? c.decodeIfPresent(ReadStatus.self, forKey: .readStatus)
        genres = (try? c.decodeIfPresent([String].self, forKey: .genres)) ?? []
        genresChecked = try? c.decodeIfPresent(Date.self, forKey: .genresChecked)
        knownChapters = try? c.decodeIfPresent(Set<String>.self, forKey: .knownChapters)
    }

    /// Genres folded to the same keys Discover uses, so "Sci-Fi" and "Science Fiction" match.
    var genreKeys: Set<String> { Set(genres.map(TagMerger.key).filter { !$0.isEmpty }) }
}

enum ReadStatus: String, Codable, CaseIterable, Identifiable {
    case reading, read, dropped
    var id: String { rawValue }
    var label: String {
        switch self {
        case .reading: return "Reading"
        case .read: return "Read"
        case .dropped: return "Dropped"
        }
    }
    var icon: String {
        switch self {
        case .reading: return "book"
        case .read: return "checkmark.circle"
        case .dropped: return "xmark.circle"
        }
    }
}

/// A folder the user made. A title can sit in any number of folders.
struct LibraryFolder: Codable, Hashable, Identifiable {
    var id = UUID().uuidString
    var name: String
    var seriesIDs: [String] = []
}

/// A new chapter found for a title marked Reading.
struct ChapterUpdate: Codable, Hashable, Identifiable {
    var seriesID: String
    var chapterKey: String
    var chapterTitle: String
    var source: SourceID
    var released: Date?
    var found: Date
    var seen = false
    var id: String { seriesID + "#" + chapterKey }
}

/// Chapter shown in the app: the same chapter from every source that has it.
struct MergedChapter: Identifiable, Hashable {
    var key: String
    var number: Double?
    /// All versions, best first. The first one is what the reader opens.
    var options: [SourceChapter]
    var id: String { key }
    var chosen: SourceChapter { options[0] }

    var displayTitle: String {
        var s: String
        if let number { s = "Chapter " + ChapterKey.format(number) } else { s = chosen.title ?? "Oneshot" }
        if number != nil, let t = options.lazy.compactMap({ $0.title }).first(where: { !$0.isEmpty }),
           ChapterKey.parse(t).map(ChapterKey.format) != ChapterKey.format(number!) || !t.lowercased().contains("chapter") {
            s += ": " + t
        }
        return s
    }

    var sources: [SourceID] {
        var seen: [SourceID] = []
        for o in options where !seen.contains(o.source) { seen.append(o.source) }
        return seen
    }
}

struct AppSettings: Codable, Equatable {
    var sourceOrder: [SourceID] = SourceRegistry.defaultOrder
    var disabledSources: Set<SourceID> = SourceRegistry.defaultDisabled
    var language = "en"
    var showSuggestive = true
    var showErotica = false
    var showPornographic = false
    var dataSaver = false
    /// Swipe direction for every paged title. Shared, not per title, because it gets changed often.
    var pageDirection: PageDirection = .rtl
    /// Keeps the whole app in portrait, whatever the device's own rotation lock says.
    var portraitLock = false
    /// Default vertical-scroll page width, as a share of the screen (titles can override it).
    var stripWidth = 1.0
    var fitMode: FitMode = .screen
    var preloadPages = 6
    var preloadNextChapter = true
    var downloadAhead = 2
    var librarySort: LibrarySort = .lastRead
    var domainOverrides: [SourceID: String] = [:]

    init() {}

    /// Enabled sources in the user's order. Sources added in app updates are appended.
    var enabledOrder: [SourceID] {
        let known = sourceOrder + SourceRegistry.all.map { $0.id }.filter { !sourceOrder.contains($0) }
        return known.filter { !disabledSources.contains($0) && SourceRegistry.source($0) != nil }
    }

    var fullOrder: [SourceID] {
        (sourceOrder + SourceRegistry.all.map { $0.id }.filter { !sourceOrder.contains($0) })
            .filter { SourceRegistry.source($0) != nil }
    }

    enum CodingKeys: String, CodingKey {
        case sourceOrder, disabledSources, language, showSuggestive, showErotica, showPornographic, dataSaver,
             pageDirection, portraitLock, stripWidth, fitMode, preloadPages, preloadNextChapter, downloadAhead, librarySort, domainOverrides
    }

    private enum LegacyKeys: String, CodingKey { case defaultReadingMode }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        sourceOrder = (try? c.decodeIfPresent([SourceID].self, forKey: .sourceOrder)) ?? d.sourceOrder
        disabledSources = (try? c.decodeIfPresent(Set<SourceID>.self, forKey: .disabledSources)) ?? d.disabledSources
        language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? d.language
        showSuggestive = (try? c.decodeIfPresent(Bool.self, forKey: .showSuggestive)) ?? d.showSuggestive
        showErotica = (try? c.decodeIfPresent(Bool.self, forKey: .showErotica)) ?? d.showErotica
        showPornographic = (try? c.decodeIfPresent(Bool.self, forKey: .showPornographic)) ?? d.showPornographic
        dataSaver = (try? c.decodeIfPresent(Bool.self, forKey: .dataSaver)) ?? d.dataSaver
        if let dir = try? c.decodeIfPresent(PageDirection.self, forKey: .pageDirection) {
            pageDirection = dir
        } else if let legacy = try? decoder.container(keyedBy: LegacyKeys.self),
                  (try? legacy.decodeIfPresent(ReadingMode.self, forKey: .defaultReadingMode)) == .pagedLTR {
            pageDirection = .ltr
        }
        portraitLock = (try? c.decodeIfPresent(Bool.self, forKey: .portraitLock)) ?? d.portraitLock
        stripWidth = (try? c.decodeIfPresent(Double.self, forKey: .stripWidth)) ?? d.stripWidth
        fitMode = (try? c.decodeIfPresent(FitMode.self, forKey: .fitMode)) ?? d.fitMode
        preloadPages = (try? c.decodeIfPresent(Int.self, forKey: .preloadPages)) ?? d.preloadPages
        preloadNextChapter = (try? c.decodeIfPresent(Bool.self, forKey: .preloadNextChapter)) ?? d.preloadNextChapter
        downloadAhead = (try? c.decodeIfPresent(Int.self, forKey: .downloadAhead)) ?? d.downloadAhead
        librarySort = (try? c.decodeIfPresent(LibrarySort.self, forKey: .librarySort)) ?? d.librarySort
        domainOverrides = (try? c.decodeIfPresent([SourceID: String].self, forKey: .domainOverrides)) ?? [:]
    }
}

enum TitleMatcher {
    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        var out = String.UnicodeScalarView()
        for u in folded.unicodeScalars where CharacterSet.alphanumerics.contains(u) { out.append(u) }
        return String(out)
    }

    static func keys(_ titles: [String]) -> Set<String> {
        Set(titles.map(normalize).filter { $0.count >= 2 })
    }

    static func matches(_ a: [String], _ b: [String]) -> Bool {
        !keys(a).isDisjoint(with: keys(b))
    }
}

import SwiftUI

/// Browse by tag: include or exclude any tag from the enabled sites, sorted by popularity, update, age or MyAnimeList rating.
struct DiscoverView: View {
    @Environment(LibraryStore.self) private var store
    @Bindable var model: DiscoverModel
    @Binding var path: [String]
    @State private var showTags = false
    @State private var opening: RatedManga?
    @State private var notFound: RatedManga?

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18)]
    private var enabled: [SourceID] { store.settings.enabledOrder }
    private var allowedRatings: Set<ContentRating> {
        var r: Set<ContentRating> = [.safe]
        if store.settings.showSuggestive { r.insert(.suggestive) }
        if store.settings.showErotica { r.insert(.erotica) }
        if store.settings.showPornographic { r.insert(.pornographic) }
        return r
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                languageBar
                filterBar
                notes
                progressNotes
                if model.sort == .rating { ratedGrid } else { sourceGrid }
                footer
            }
            .padding()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    Picker("Sort", selection: $model.sort) {
                        ForEach(BrowseSort.allCases) { Text($0.label).tag($0) }
                    }
                } label: {
                    Label(model.sort.label, systemImage: "arrow.up.arrow.down")
                }
                Button {
                    showTags = true
                } label: {
                    Label(tagButtonTitle, systemImage: "tag")
                }
            }
        }
        .sheet(isPresented: $showTags, onDismiss: { Task { await reload() } }) {
            TagPickerSheet(model: model, sources: enabled, allowedRatings: allowedRatings)
        }
        .onChange(of: model.sort) { _, _ in Task { await reload() } }
        .onChange(of: allowedRatings) { _, _ in Task { await reload() } }
        .task {
            // Tags and results load side by side; each site shows up as soon as it answers.
            if model.tags.isEmpty && !model.loadingTags { model.startTags(sources: enabled) }
            if !model.loadedOnce { await reload() }
        }
        .refreshable { await reload() }
        .overlay {
            if let opening {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Finding \(opening.title) on your sites…").font(.callout)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .alert("Not on your sites", isPresented: Binding(get: { notFound != nil }, set: { if !$0 { notFound = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("None of your enabled sites has a title matching \(notFound?.title ?? "this manga"). Try another source in Settings › Sources, or search for it by name.")
        }
    }

    private var tagButtonTitle: String {
        let n = model.include.count + model.exclude.count
            + (model.effectiveRatings.count < allowedRatings.count ? 1 : 0)
        return n == 0 ? "Tags" : "Tags (\(n))"
    }

    private func reload() async {
        await model.reload(sources: enabled, allowed: allowedRatings)
    }

    // MARK: Pieces

    /// Japanese / Korean / Chinese / Other: the surest way to tell manga from manhwa and manhua.
    private var languageBar: some View {
        HStack(spacing: 6) {
            Text("Original").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(OriginalLanguage.allCases) { l in
                let on = model.languages.contains(l)
                Button {
                    model.toggle(l); Task { await reload() }
                } label: {
                    Text(l.label)
                        .font(.subheadline)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(on ? Color.accentColor : Color(.secondarySystemFill), in: Capsule())
                        .foregroundStyle(on ? .white : .primary)
                }
                .buttonStyle(.plain)
                .accessibilityHint(l.detail)
            }
        }
    }

    /// Live status: titles still being checked against the filters, and slow sites.
    @ViewBuilder private var progressNotes: some View {
        if model.sort != .rating {
            if model.checkingCount > 0 {
                Label("Checking \(model.checkingCount) titles against your filters…", systemImage: "hourglass")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !model.waitingOn.isEmpty {
                Label("Waiting on: " + model.waitingOn.map { SourceRegistry.name($0) }.sorted().joined(separator: ", "),
                      systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var filterBar: some View {
        if model.include.isEmpty && model.exclude.isEmpty {
            Button {
                showTags = true
            } label: {
                Label("Pick tags to include or leave out", systemImage: "tag")
                    .font(.subheadline)
            }
        } else {
            FlowLayout(spacing: 6) {
                ForEach(model.include.sorted(by: { model.name(of: $0) < model.name(of: $1) }), id: \.self) { k in
                    TagChip(name: model.name(of: k), state: .include) { model.cycle(k); Task { await reload() } }
                }
                ForEach(model.exclude.sorted(by: { model.name(of: $0) < model.name(of: $1) }), id: \.self) { k in
                    TagChip(name: model.name(of: k), state: .exclude) { model.cycle(k); Task { await reload() } }
                }
                Button("Clear") { model.clearTags(); Task { await reload() } }
                    .font(.footnote)
                    .padding(.horizontal, 6)
            }
        }
    }

    @ViewBuilder private var notes: some View {
        if !model.ignoredForRating.isEmpty && model.sort == .rating {
            Label("MyAnimeList has no \(model.ignoredForRating.joined(separator: ", ")) tag, so ratings ignore it.",
                  systemImage: "info.circle")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if let e = model.ratingError, model.sort == .rating {
            Label("MyAnimeList didn't answer: \(e)", systemImage: "exclamationmark.triangle")
                .font(.footnote).foregroundStyle(.orange)
        }
        if model.sort != .rating && (!model.skipped.isEmpty || !model.failures.isEmpty) {
            DisclosureGroup(noteTitle) {
                ForEach(model.skipped.keys.sorted(), id: \.self) { id in
                    sourceNote(id, model.skipped[id] ?? "")
                }
                ForEach(model.failures.keys.sorted(), id: \.self) { id in
                    sourceNote(id, model.failures[id] ?? "")
                }
            }
            .font(.footnote)
        }
    }

    private var noteTitle: String {
        var parts: [String] = []
        if !model.skipped.isEmpty { parts.append("\(model.skipped.count) site\(model.skipped.count == 1 ? "" : "s") can't use these tags") }
        if !model.failures.isEmpty { parts.append("\(model.failures.count) didn't answer") }
        return parts.joined(separator: ", ")
    }

    private func sourceNote(_ id: SourceID, _ text: String) -> some View {
        HStack(alignment: .top) {
            SourceBadge(source: id)
            Text(text).font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
    }

    private var sourceGrid: some View {
        LazyVGrid(columns: columns, spacing: 22) {
            ForEach(model.visible) { shown in
                let r = shown.result
                Button {
                    path.append(store.resolve(r.links).id)
                } label: {
                    SeriesCard(title: r.title, coverURL: r.cover?.coverURL, coverSource: r.cover?.source,
                               sources: r.links.map(\.source),
                               altTitles: r.links.flatMap { [$0.title] + $0.altTitles },
                               contentRating: shown.level ?? ContentRating.of(r.links),
                               malID: r.links.lazy.compactMap(\.malID).first,
                               doubts: shown.doubts)
                }
                .buttonStyle(.plain)
                .onAppear { if r.id == model.visible.last?.id { Task { await model.loadMore() } } }
            }
        }
    }

    private var ratedGrid: some View {
        LazyVGrid(columns: columns, spacing: 22) {
            ForEach(model.rated) { m in
                Button {
                    Task { await open(m) }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        CoverView(url: m.coverURL, source: nil)
                            .overlay(alignment: .topLeading) {
                                if let s = m.score {
                                    Label(String(format: "%.2f", s), systemImage: "star.fill")
                                        .font(.caption.bold()).foregroundStyle(.white)
                                        .padding(.horizontal, 7).padding(.vertical, 3)
                                        .background(.blue, in: Capsule())
                                        .padding(6)
                                }
                            }
                        Text(m.englishTitle ?? m.title).font(.subheadline.weight(.medium)).lineLimit(2)
                        HStack(spacing: 4) {
                            if let level = m.contentRating { ContentLevelBadge(level: level) }
                            if let t = m.type { Text(t).font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(opening != nil)
                .onAppear { if m.id == model.rated.last?.id { Task { await model.loadMore() } } }
            }
        }
    }

    @ViewBuilder private var footer: some View {
        if model.loading {
            HStack { Spacer(); ProgressView("Loading…"); Spacer() }
                .padding(.vertical, 30)
        } else if model.loadedOnce && model.visible.isEmpty && model.rated.isEmpty {
            ContentUnavailableView("Nothing matches", systemImage: "tag.slash",
                                   description: Text("Try fewer tags, or turn on more sites in Settings › Sources."))
                .padding(.top, 40)
        } else if model.hasMore {
            HStack { Spacer(); Button("Load more") { Task { await model.loadMore() } }; Spacer() }
                .padding(.vertical, 20)
        }
    }

    private func open(_ m: RatedManga) async {
        opening = m
        let links = await model.findOnSources(m)
        opening = nil
        if let links, !links.isEmpty {
            var s = store.resolve(links)
            if s.coverURL == nil, let c = m.coverURL { s.coverURL = c; store.upsert(s) }
            path.append(s.id)
        } else {
            notFound = m
        }
    }
}

// MARK: - Presets

struct PresetManagerSheet: View {
    @Bindable var model: DiscoverModel
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: DiscoverModel.Preset?
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.presets) { p in
                    Button {
                        newName = p.name
                        renaming = p
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).foregroundStyle(.primary)
                            Text(summary(p)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                .onDelete { model.deletePresets(at: $0) }
                .onMove { model.movePresets(from: $0, to: $1) }
            }
            .navigationTitle("Presets")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Rename preset", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Save") { if let r = renaming { model.rename(r, to: newName) } }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func summary(_ p: DiscoverModel.Preset) -> String {
        var parts: [String] = []
        if !p.include.isEmpty { parts.append("+ " + p.include.map(model.name(of:)).joined(separator: ", ")) }
        if !p.exclude.isEmpty { parts.append("− " + p.exclude.map(model.name(of:)).joined(separator: ", ")) }
        let levels = p.ratings.compactMap(ContentRating.init(rawValue:)).sorted().map(\.label)
        if !levels.isEmpty { parts.append(levels.joined(separator: "/")) }
        let langs = p.languages.compactMap(OriginalLanguage.init(rawValue:)).sorted()
        if !langs.isEmpty && langs.count < OriginalLanguage.allCases.count { parts.append(langs.map(\.label).joined(separator: "/")) }
        if let s = BrowseSort(rawValue: p.sort) { parts.append(s.label) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Tag picker

/// Safe / Ecchi / Mature / R18, shown as the first group in the tags sheet.
/// Levels turned off in Settings show a lock.
struct ContentLevelPicker: View {
    @Bindable var model: DiscoverModel
    let allowedRatings: Set<ContentRating>
    @State private var ratingLocked: ContentRating?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Content level").font(.headline)
            Text("MangaDex's rating is used whenever the title is on MangaDex.")
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(ContentRating.allCases) { r in
                    let allowed = allowedRatings.contains(r)
                    let on = allowed && model.effectiveRatings.contains(r)
                    Button {
                        if allowed { model.toggle(r) } else { ratingLocked = r }
                    } label: {
                        HStack(spacing: 4) {
                            if !allowed { Image(systemName: "lock.fill").font(.caption2) }
                            Text(r.label)
                        }
                        .font(.subheadline)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(on ? Color.accentColor : Color(.secondarySystemFill), in: Capsule())
                        .foregroundStyle(on ? .white : (allowed ? .primary : .secondary))
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(r.detail)
                }
            }
        }
        .alert("\(ratingLocked?.label ?? "This rating") is turned off",
               isPresented: Binding(get: { ratingLocked != nil }, set: { if !$0 { ratingLocked = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Turn it on first in Settings › Language and content. \(ratingLocked?.detail ?? "")")
        }
    }
}

struct TagPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: DiscoverModel
    let sources: [SourceID]
    var allowedRatings: Set<ContentRating> = Set(ContentRating.allCases)
    @State private var filter = ""
    @State private var namingPreset = false
    @State private var presetName = ""
    @State private var managingPresets = false

    /// Saved filter sets: tap one to load it.
    private var presetsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Presets").font(.headline)
                Spacer()
                if !model.presets.isEmpty {
                    Button("Edit") { managingPresets = true }.font(.subheadline)
                }
                Button {
                    presetName = ""
                    namingPreset = true
                } label: {
                    Label("Save current", systemImage: "plus")
                }
                .font(.subheadline)
            }
            if model.presets.isEmpty {
                Text("Save the current tags, content levels, languages and sort to load them again with one tap.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(model.presets) { p in
                        let on = model.isCurrent(p)
                        Button {
                            model.apply(p)
                        } label: {
                            Label(p.name, systemImage: on ? "bookmark.fill" : "bookmark")
                                .font(.subheadline)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(on ? Color.accentColor : Color(.secondarySystemFill), in: Capsule())
                                .foregroundStyle(on ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var grouped: [(String, [MergedTag])] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        let shown = f.isEmpty ? model.tags : model.tags.filter { $0.name.localizedCaseInsensitiveContains(f) }
        var out: [(String, [MergedTag])] = []
        for t in shown {
            if out.last?.0 == t.group { out[out.count - 1].1.append(t) } else { out.append((t.group, [t])) }
        }
        return out
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Tap a tag once to require it, again to leave it out, and a third time to clear it. Tags that mean the same thing on different sites are merged.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if filter.isEmpty {
                        presetsRow
                        ContentLevelPicker(model: model, allowedRatings: allowedRatings)
                    }
                    if model.tags.isEmpty && model.loadingTags {
                        ProgressView("Loading tags from \(sources.count) sites…").frame(maxWidth: .infinity).padding(.top, 40)
                    } else if model.loadingTags {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("More tags are still arriving from slower sites.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(grouped, id: \.0) { group, tags in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(TagMerger.groupLabel(group)).font(.headline)
                            FlowLayout(spacing: 6) {
                                ForEach(tags) { t in
                                    TagChip(name: t.name, state: model.state(of: t.key), siteCount: t.perSource.count) {
                                        model.cycle(t.key)
                                    }
                                    .contextMenu {
                                        Text("On " + t.perSource.keys.sorted { (sources.firstIndex(of: $0) ?? 99) < (sources.firstIndex(of: $1) ?? 99) }
                                            .map(SourceRegistry.name).joined(separator: ", "))
                                    }
                                }
                            }
                        }
                    }
                    if !model.tagFailures.isEmpty {
                        DisclosureGroup("\(model.tagFailures.count) site\(model.tagFailures.count == 1 ? "" : "s") didn't send tags") {
                            ForEach(model.tagFailures.keys.sorted(), id: \.self) { id in
                                HStack(alignment: .top) {
                                    SourceBadge(source: id)
                                    Text(model.tagFailures[id] ?? "").font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                }
                            }
                        }
                        .font(.footnote)
                    }
                }
                .padding()
            }
            .searchable(text: $filter, prompt: "Find a tag")
            .alert("Save filters as preset", isPresented: $namingPreset) {
                TextField("Name", text: $presetName)
                Button("Save") { model.savePreset(named: presetName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Saves the included and excluded tags, content levels, original languages and sort. Using an existing name replaces it.")
            }
            .sheet(isPresented: $managingPresets) {
                PresetManagerSheet(model: model)
            }
            .navigationTitle("Tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("Clear all tags", role: .destructive) { model.clearTags() }
                        Button("Reload tag lists from sites") { Task { await model.loadTags(sources: sources, force: true) } }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct TagChip: View {
    let name: String
    let state: DiscoverModel.TagState
    var siteCount = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                switch state {
                case .include: Image(systemName: "plus").font(.caption2.bold())
                case .exclude: Image(systemName: "minus").font(.caption2.bold())
                case .none: EmptyView()
                }
                Text(name).strikethrough(state == .exclude)
                if siteCount > 1 && state == .none {
                    Text("\(siteCount)").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(background, in: Capsule())
            .foregroundStyle(foreground)
        }
        .buttonStyle(.plain)
        .accessibilityValue(state == .include ? "Included" : state == .exclude ? "Excluded" : "Off")
    }

    private var background: Color {
        switch state {
        case .include: return .green.opacity(0.85)
        case .exclude: return .red.opacity(0.85)
        case .none: return Color(.secondarySystemFill)
        }
    }

    private var foreground: Color { state == .none ? .primary : .white }
}

/// Lays children out left to right, wrapping onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty && rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var r = rows[rows.count - 1]
            r.width += (r.items.isEmpty ? 0 : spacing) + size.width
            r.height = max(r.height, size.height)
            r.items.append(i)
            rows[rows.count - 1] = r
        }
        return rows.filter { !$0.items.isEmpty }
    }
}

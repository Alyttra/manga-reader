import SwiftUI

/// New chapters for every title marked Reading, newest first.
/// Checks on its own while open (every 15 minutes) and when the app comes back to the front.
struct UpdatesView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(LibraryUpdater.self) private var updater

    private var visible: [ChapterUpdate] {
        store.updates.filter { store.series[$0.seriesID]?.inLibrary == true }
    }

    private struct DayGroup: Identifiable {
        var day: Date
        var items: [ChapterUpdate]
        var id: Date { day }
    }

    private var days: [DayGroup] {
        let cal = Calendar.current
        var order: [Date] = []
        var groups: [Date: [ChapterUpdate]] = [:]
        for u in visible {
            let d = cal.startOfDay(for: u.found)
            if groups[d] == nil { order.append(d) }
            groups[d, default: []].append(u)
        }
        return order.map { DayGroup(day: $0, items: groups[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                statusSection
                ForEach(days) { group in
                    Section(dayLabel(group.day)) {
                        ForEach(group.items) { u in row(u) }
                    }
                }
            }
            .overlay {
                if visible.isEmpty && !updater.checking {
                    if updater.readingIDs.isEmpty {
                        ContentUnavailableView("Nothing marked Reading", systemImage: "book",
                                               description: Text("Set a title's status to Reading and its new chapters show up here."))
                    } else {
                        ContentUnavailableView("No new chapters yet", systemImage: "bell",
                                               description: Text("New chapters for your \(updater.readingIDs.count) Reading titles appear here."))
                    }
                }
            }
            .navigationTitle("Updates")
            .navigationDestination(for: String.self) { SeriesDetailView(seriesID: $0) }
            .refreshable { await updater.check(updater.readingIDs) }
            .task {
                // Live while the page is open: check now if stale, then every 15 minutes.
                await updater.checkIfStale(maxAge: 5 * 60)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15 * 60))
                    if Task.isCancelled { break }
                    await updater.check(updater.readingIDs)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await updater.check(updater.readingIDs) } } label: {
                        Label("Check now", systemImage: "arrow.clockwise")
                    }
                    .disabled(updater.checking || updater.readingIDs.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { store.markUpdatesSeen() } label: { Label("Mark all as seen", systemImage: "eye") }
                        Button(role: .destructive) { store.clearUpdates() } label: { Label("Clear list", systemImage: "trash") }
                    } label: { Label("More", systemImage: "ellipsis.circle") }
                    .disabled(store.updates.isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        if updater.checking {
            Section {
                ProgressView(value: Double(updater.done), total: Double(max(updater.total, 1))) {
                    Text("Checking \(updater.done) of \(updater.total) titles").font(.caption)
                }
            }
        } else if let last = store.lastUpdateCheck {
            Section {
                HStack {
                    Text("Checked \(last, format: .relative(presentation: .named))")
                    if updater.failed > 0 {
                        Spacer()
                        Label("\(updater.failed) couldn't load", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ u: ChapterUpdate) -> some View {
        let s = store.series[u.seriesID]
        let read = s?.readChapters.contains(u.chapterKey) ?? false
        let fresh = !u.seen && !read
        return NavigationLink(value: u.seriesID) {
            HStack(spacing: 12) {
                CoverView(url: s?.coverURL, source: s?.coverSource).frame(width: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text(s?.title ?? "Unknown title").font(.headline).lineLimit(1)
                    Text(u.chapterTitle).foregroundStyle(read ? .secondary : .primary).lineLimit(1)
                    HStack(spacing: 6) {
                        SourceBadge(source: u.source)
                        if let r = u.released { Text(r, format: .dateTime.month().day().hour().minute()) }
                        if read { Text("Read") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if fresh { Circle().fill(.blue).frame(width: 9, height: 9) }
            }
        }
        .simultaneousGesture(TapGesture().onEnded { store.markSeen(u) })
        .swipeActions(edge: .leading) {
            Button(read ? "Unread" : "Read") {
                store.mutate(u.seriesID) { if read { $0.readChapters.remove(u.chapterKey) } else { $0.readChapters.insert(u.chapterKey) } }
                store.markSeen(u)
            }.tint(.blue)
        }
    }

    private func dayLabel(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.wide).month().day())
    }
}

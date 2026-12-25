import SwiftUI

/// Every print this iPad watched, newest first, grouped by day.
struct HistoryView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var filter = Filter.all
    @State private var query = SmartSearchState()
    private static let keys = ["result", "date"]
    private static let values = ["result": ["Finished", "Failed", "Canceled"],
                                 "date": ["today", "this week", "this month", "this year"]]
    @State private var confirmClear = false
    @State private var sort = [KeyPathComparator(\PrintHistory.Entry.ended, order: .reverse)]
    @State private var selection = Set<PrintHistory.Entry.ID>()
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var history: PrintHistory { .shared }

    enum Filter: String, CaseIterable, Identifiable {
        case all, finished, failed, cancelled
        var id: String { rawValue }
        // US spelling, as the rows say ("Canceled").
        var title: String {
            switch self {
            case .all: "All"
            case .finished: "Finished"
            case .failed: "Failed"
            case .cancelled: "Canceled"
            }
        }
        func includes(_ outcome: PrintHistory.Entry.Outcome) -> Bool {
            switch self {
            case .all: true
            case .finished: outcome == .finished
            case .failed: outcome == .failed
            case .cancelled: outcome == .cancelled
            }
        }
    }

    /// What the filter and search keep, worked out when they or the
    /// history change, not on every redraw (ticking a table row used to run
    /// the whole search again).
    @State private var shownList: [PrintHistory.Entry] = []
    @State private var shownSummary: PrintHistory.Summary?
    /// Bumped when `shownList` changes, for the animation.
    @State private var shownRevision = 0

    private struct ShownKey: Equatable {
        var filter: Filter
        var text: String
        var chips: [SearchChip]
        var entries: [PrintHistory.Entry]
    }

    private var shownKey: ShownKey {
        ShownKey(filter: filter, text: query.text, chips: query.chips, entries: history.entries)
    }

    private func refreshShown() {
        let list = computeShown()
        if list != shownList || shownSummary == nil {
            shownList = list
            shownSummary = history.summary(of: list)
            shownRevision += 1
        }
    }

    private func computeShown() -> [PrintHistory.Entry] {
        let base = history.entries.filter { filter.includes($0.outcome) }
        guard !query.isEmpty else { return base }
        let items = base.map { e in
            SearchItem(id: e.id.uuidString, title: e.name, keywords: [e.errorCode ?? ""], section: "History",
                       facets: [SearchFilter(key: "result", value: e.outcome.title.lowercased())],
                       dateUnix: Int64(e.ended.timeIntervalSince1970))
        }
        let hits = Set(searchItems(query: query.query(keys: Self.keys), items: items,
                                   nowUnix: Int64(Date().timeIntervalSince1970)).map(\.id))
        return base.filter { hits.contains($0.id.uuidString) }
    }

    /// Entries grouped by calendar day, newest day first. Entries are already
    /// newest first, so one pass keeps both orders.
    private struct DayGroup: Identifiable {
        let day: Date
        var entries: [PrintHistory.Entry]
        var id: Date { day }
    }

    private func days(_ list: [PrintHistory.Entry]) -> [DayGroup] {
        var out: [DayGroup] = []
        let calendar = Calendar.current
        for entry in list {
            let day = calendar.startOfDay(for: entry.ended)
            if out.last?.day == day {
                out[out.count - 1].entries.append(entry)
            } else {
                out.append(DayGroup(day: day, entries: [entry]))
            }
        }
        return out
    }

    var body: some View {
        let list = shownList
        Group {
            // A full-width iPad gets a sortable table, the way Files and Mail
            // lay out long lists; a narrow window keeps the grouped list.
            if sizeClass == .regular {
                VStack(spacing: 0) {
                    SummaryRow(summary: shownSummary ?? history.summary(of: list))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                    table(list)
                }
            } else {
                groupedList(list)
            }
        }
        .emptyState(history.entries.isEmpty) {
            ContentUnavailableView {
                Label("No prints yet", systemImage: "clock.arrow.circlepath")
            } description: {
                Text("Prints show up here when they finish, fail or are canceled while the app is connected.")
            } actions: {
                Button("Start a print") { router.section = .print }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
        .overlay {
            if !history.entries.isEmpty && list.isEmpty {
                ContentUnavailableView.search(text: query.text)
            }
        }
        .screenBackground()
        .animation(.dsSpring, value: shownRevision)
        .onChange(of: shownKey, initial: true) { refreshShown() }
        .smartSearchable($query, keys: Self.keys, values: Self.values, prompt: "Search prints",
                         when: !history.entries.isEmpty)
        .navigationTitle("History")
        .toolbar {
            if !history.entries.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                // A menu, so the bar keeps the page title and the Queue and
                // History switch.
                Menu {
                    Picker("Show", selection: $filter) {
                        ForEach(Filter.allCases) { Text($0.title).tag($0) }
                    }
                } label: {
                    Label("Show", systemImage: "line.3.horizontal.decrease.circle")
                }
                .disabled(history.entries.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Clear history", systemImage: "trash", role: .destructive) {
                        if SettingsRegistry.bool(SettingKey.confirmClearHistory) { confirmClear = true } else { history.clear() }
                    }
                        .disabled(history.entries.isEmpty)
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .disabled(history.entries.isEmpty)
            }
            }
        }
        .confirmationDialog("Clear print history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear \(history.entries.count) prints", role: .destructive) { history.clear() }
        } message: {
            Text("This can't be undone.")
        }
    }

    private func groupedList(_ list: [PrintHistory.Entry]) -> some View {
            List {
                Section {
                    SummaryRow(summary: shownSummary ?? history.summary(of: list))
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))

                ForEach(days(list)) { group in
                    Section(dayTitle(group.day)) {
                        ForEach(group.entries) { entry in
                            HistoryRow(entry: entry)
                                .contextMenu { menu(for: entry) }
                                .swipeActions {
                                    Button("Delete", role: .destructive) { history.delete([entry.id]) }
                                }
                        }
                    }
                }
            }
    }

    private func table(_ list: [PrintHistory.Entry]) -> some View {
        Table(list.sorted(using: sort), selection: $selection, sortOrder: $sort) {
            TableColumn("Name", value: \.name) { e in
                Label {
                    Text(e.name).lineLimit(1)
                } icon: {
                    Image(systemName: HistoryRow.icon(e.outcome)).foregroundStyle(HistoryRow.color(e.outcome))
                }
            }
            TableColumn("Result", value: \.sortOutcome) { e in
                Text(e.errorCode.map { "\(e.outcome.title), error \($0)" } ?? e.outcome.title)
                    .foregroundStyle(e.outcome == .finished ? .primary : .secondary)
            }
            .width(min: 90, ideal: 150)
            TableColumn("Ended", value: \.ended) { e in
                Text(e.ended.formatted(date: .abbreviated, time: .shortened))
            }
            .width(min: 130, ideal: 170)
            TableColumn("Duration", value: \.sortDuration) { e in
                Text(HistoryRow.durationText(e)).monospacedDigit()
            }
            .width(min: 70, ideal: 90)
            TableColumn("Layers", value: \.sortLayers) { e in
                Text(e.totalLayers.map { "\($0)" } ?? "–").monospacedDigit()
            }
            .width(min: 60, ideal: 70)
        }
        .contextMenu(forSelectionType: PrintHistory.Entry.ID.self) { ids in
            if ids.count == 1, let id = ids.first, let entry = list.first(where: { $0.id == id }) {
                menu(for: entry)
            } else if !ids.isEmpty {
                Button("Delete \(ids.count) prints", systemImage: "trash", role: .destructive) {
                    history.delete(ids)
                    selection.subtract(ids)
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for entry: PrintHistory.Entry) -> some View {
        if let saved = library.model(matchingJob: entry.name) {
            Button("Print again", systemImage: "printer") {
                Task {
                    guard let data = await library.loadData(for: saved) else { return }
                    router.incomingData = .init(data: data, name: saved.name + ".gcode.3mf")
                    router.section = .print
                }
            }
        }
        Button("Copy name", systemImage: "doc.on.doc") { UIPasteboard.general.string = entry.name }
        Button("Delete", systemImage: "trash", role: .destructive) { history.delete([entry.id]) }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }
}

private struct SummaryRow: View {
    let summary: PrintHistory.Summary

    var body: some View {
        // One strip with three figures, not three boxes.
        HStack(spacing: 0) {
            Metric(title: "Prints", value: "\(summary.count)",
                   detail: "\(summary.finished) finished", numeric: Double(summary.count))
            Divider().padding(.vertical, 10)
            Metric(title: "Success rate", value: rate, detail: "Cancels not counted")
            Divider().padding(.vertical, 10)
            Metric(title: "Print time", value: hours, detail: "Where the start was seen")
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentSurface(in: DS.card)
    }

    private var rate: String {
        summary.successRate.map { "\(Format.whole($0 * 100))%" } ?? "–"
    }

    private var hours: String {
        // A clock change can make an entry end before it started; one
        // negative total would trap UInt32().
        Format.duration(minutes: Format.minutes(seconds: summary.printTime))
    }
}

private struct HistoryRow: View {
    let entry: PrintHistory.Entry
    @State private var showPhoto = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.body.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if entry.outcome == .failed, FailurePhotos.hasPhoto(entry.id) {
                Button { showPhoto = true } label: {
                    Image(systemName: "photo")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Photo of the failed print")
            }
            Text(duration).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .sheet(isPresented: $showPhoto) { FailurePhotoSheet(entry: entry) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.name), \(entry.outcome.title), \(duration)")
    }

    private var icon: String { Self.icon(entry.outcome) }
    private var color: Color { Self.color(entry.outcome) }
    private var duration: String { Self.durationText(entry) }

    static func icon(_ outcome: PrintHistory.Entry.Outcome) -> String {
        switch outcome {
        case .finished: "checkmark.circle.fill"
        case .failed: "xmark.octagon.fill"
        case .cancelled: "stop.circle"
        }
    }

    static func color(_ outcome: PrintHistory.Entry.Outcome) -> Color {
        switch outcome {
        case .finished: .statusGreen
        case .failed: .statusRed
        case .cancelled: .secondary
        }
    }

    private var subtitle: String {
        let end = entry.ended.formatted(date: .omitted, time: .shortened)
        var parts: [String] = []
        if let start = entry.started {
            parts.append("\(start.formatted(date: .omitted, time: .shortened)) to \(end)")
        } else {
            parts.append("Ended \(end)")
        }
        if entry.outcome != .finished { parts.append(entry.outcome.title) }
        if let code = entry.errorCode { parts.append("Error \(code)") }
        if entry.outcome == .failed, FailurePhotos.wasUnavailable(entry.id) { parts.append("No photo, camera in use") }
        if let layers = entry.totalLayers { parts.append("\(layers) layers") }
        return parts.joined(separator: " · ")
    }

    static func durationText(_ entry: PrintHistory.Entry) -> String {
        guard let d = entry.duration else { return "–" }
        return Format.duration(minutes: Format.minutes(seconds: d))
    }
}

/// Non-optional keys for the history table's sortable columns.
private extension PrintHistory.Entry {
    var sortOutcome: String { outcome.title }
    var sortDuration: Double { duration ?? -1 }
    var sortLayers: Int { totalLayers.map { Int($0) } ?? -1 }
}

/// The camera picture saved when a print failed, with when it was taken:
/// at the failure, or later if the app was closed then.
private struct FailurePhotoSheet: View {
    let entry: PrintHistory.Entry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                if let image = FailurePhotos.image(entry.id) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel("Camera photo of \(entry.name)")
                } else {
                    ContentUnavailableView("No photo", systemImage: "photo",
                                           description: Text("The picture was deleted or couldn't be read."))
                }
                if let taken = FailurePhotos.takenAt(entry.id) {
                    Text(caption(taken))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(DS.panelInset)
            .screenBackground()
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    private func caption(_ taken: Date) -> String {
        let at = taken.formatted(date: .abbreviated, time: .shortened)
        // The app didn't see the moment it failed, so the picture shows the
        // plate some time after, and the real failure time isn't known.
        if FailurePhotos.wasTakenLate(entry.id) {
            return "Taken \(at), when the app next connected. The print had failed before then, while the app was closed."
        }
        return "Taken \(at), when the print failed."
    }
}

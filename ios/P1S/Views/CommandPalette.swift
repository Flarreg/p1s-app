import GameController
import SwiftUI

// The command palette: ⌘K, or the magnifying glass in the sidebar. One
// search box over everything the app can do: go to a screen, open a
// Settings page, run a printer command, undo, or open a saved model.
// Arrow keys move, Return runs, Escape closes, like Spotlight or
// Photoshop's search.

struct PaletteItem: Identifiable {
    enum Kind: Int { case action, screen, settings, model }

    let id: String
    let title: String
    var subtitle: String? = nil
    let icon: String
    var shortcut: String? = nil
    /// More words search should find it by, not shown.
    var keywords = ""
    let kind: Kind
    var enabled = true
    let run: @MainActor () -> Void

    /// How well `query` matches, 0 for no match. Every word of the query
    /// has to appear; matches at the start of the title or of a word rank
    /// above matches inside a word.
    func score(_ query: String) -> Int {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return 1 }
        let title = self.title.lowercased()
        let haystack = title + " " + (subtitle ?? "").lowercased() + " " + keywords.lowercased()
        var total = 0
        for word in words {
            let w = String(word)
            if title.hasPrefix(w) {
                total += 30
            } else if haystack.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(w) }) {
                total += 20
            } else if haystack.contains(w) {
                total += 8
            } else {
                return 0
            }
        }
        return total
    }
}

struct CommandPalette: View {
    @Environment(Router.self) private var router
    @Environment(PrinterModel.self) private var model
    @Environment(LibraryModel.self) private var library
    @Environment(UndoHistory.self) private var history
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    /// Results shown at most; the list scrolls.
    private static let limit = 40

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search screens, settings, commands and models", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .submitLabel(.go)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { run(at: selection) }
                    .onKeyPress(.downArrow) { moveSelection(1); return .handled }
                    .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
                    .onKeyPress(.escape) { close(); return .handled }
                if GCKeyboard.coalesced != nil {
                Text("esc")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(DS.inner.strokeBorder(Color.primary.opacity(0.2)))
                    .accessibilityHidden(true)
                }
            }
            .padding(16)
            Divider()
            results
        }
        .frame(maxWidth: 600)
        // Thick enough that the screen behind doesn't show through the
        // search text, like Spotlight.
        .background(.thickMaterial, in: DS.card)
        .overlay { DS.card.stroke(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5).allowsHitTesting(false) }
        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
        .padding(.horizontal, 24)
        // VoiceOver stays inside the palette, and a two-finger scrub
        // closes it, as Escape does.
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .task {
            // Asked again a moment later: opened at launch (or over a sheet
            // that's closing), the first ask can land before the field is
            // ready to take the keyboard.
            focused = true
            try? await Task.sleep(for: .milliseconds(250))
            if !focused { focused = true }
        }
        .onChange(of: query) { _, _ in selection = 0 }
        .background {
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var results: some View {
        let shown = matches
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if shown.isEmpty {
                        Text("Nothing matches \u{201C}\(query)\u{201D}")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 28)
                    }
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                        Button { run(at: index) } label: { row(item, selected: index == selection) }
                            .buttonStyle(.plain)
                            .id(item.id)
                    }
                }
                .padding(8)
            }
            // Only as tall as its results (rows are 48 pt and 2 apart), so
            // two results don't sit in a tall empty panel.
            .frame(height: shown.isEmpty ? 92 : min(420, CGFloat(shown.count) * 50 + 16))
            .onChange(of: selection) { _, i in
                guard shown.indices.contains(i) else { return }
                proxy.scrollTo(shown[i].id)
            }
        }
    }

    private func row(_ item: PaletteItem, selected: Bool) -> some View {
        // Icons sit on the title's line, not centred on title and subtitle.
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: item.icon)
                .font(.body)
                .frame(width: 28)
                .foregroundStyle(selected ? Color.white : Color.appAccent)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.body).lineLimit(1)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(selected ? Color.white.opacity(0.8) : .secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let shortcut = item.shortcut {
                Text(shortcut)
                    .font(.callout.monospaced())
                    .foregroundStyle(selected ? Color.white.opacity(0.85) : .secondary)
            }
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .opacity(item.enabled ? 1 : 0.45)
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
        .background(DS.inner.fill(selected ? Color.appAccent : Color.clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(item.enabled ? "" : "Not available right now")
    }

    // MARK: Behaviour

    private var matches: [PaletteItem] {
        let all = items
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            // With nothing typed: commands and screens, then recent models.
            return Array(all.filter { $0.kind != .settings }.prefix(Self.limit))
        }
        return all
            .map { ($0, $0.score(query)) }
            .filter { $0.1 > 0 }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                if a.0.enabled != b.0.enabled { return a.0.enabled }
                return a.0.kind.rawValue < b.0.kind.rawValue
            }
            .prefix(Self.limit)
            .map(\.0)
    }

    private func moveSelection(_ by: Int) {
        let count = matches.count
        guard count > 0 else { return }
        selection = (selection + by + count) % count
    }

    private func run(at index: Int) {
        let shown = matches
        guard shown.indices.contains(index), shown[index].enabled else { return }
        let item = shown[index]
        close()
        item.run()
    }

    private func close() {
        withAnimation(.dsPop) { router.showPalette = false }
    }

    // MARK: Items

    private var items: [PaletteItem] {
        var out: [PaletteItem] = []
        let connected = model.isConnected
        let status = model.status

        if let name = history.undoName {
            out.append(PaletteItem(id: "undo", title: "Undo \(name)", icon: "arrow.uturn.backward",
                                   shortcut: "⌘Z", kind: .action) { history.undo() })
        }
        if let name = history.redoName {
            out.append(PaletteItem(id: "redo", title: "Redo \(name)", icon: "arrow.uturn.forward",
                                   shortcut: "⇧⌘Z", kind: .action) { history.redo() })
        }
        if status?.state == .paused {
            out.append(PaletteItem(id: "resume", title: "Resume print", icon: "play.fill", shortcut: "⇧⌘P",
                                   kind: .action, enabled: model.pending == nil) {
                model.perform("Resume", success: "Resumed") { try await $0.resume() }
            })
        } else if status?.jobActive == true {
            out.append(PaletteItem(id: "pause", title: "Pause print", icon: "pause.fill", shortcut: "⇧⌘P",
                                   kind: .action, enabled: model.pending == nil) {
                model.perform("Pause", success: "Paused") { try await $0.pause() }
            })
        }
        if let light = status?.chamberLight {
            out.append(PaletteItem(id: "light", title: light ? "Turn light off" : "Turn light on",
                                   subtitle: "Chamber light", icon: light ? "lightbulb.slash" : "lightbulb",
                                   shortcut: "⌘L", kind: .action, enabled: connected) {
                model.perform("Chamber light") { try await $0.setLight(on: !light) }
            })
        }
        if model.status?.jobActive == true {
            out.append(PaletteItem(id: "skip", title: "Skip parts", subtitle: "Stop printing some parts of this job",
                                   icon: "square.dashed", keywords: "cancel object exclude", kind: .action) {
                router.showSkipParts = true
            })
        }
        out.append(PaletteItem(id: "refresh", title: "Refresh status", subtitle: "Ask the printer for a full report",
                               icon: "arrow.clockwise", shortcut: "⌘R", kind: .action, enabled: connected) {
            Task { await model.refresh() }
        })
        out.append(PaletteItem(id: "playground", title: "Playground", subtitle: "Draw, music, lithophanes and more",
                               icon: "paintbrush.pointed", keywords: "fun draw music lithophane image etch spirograph tilt",
                               kind: .action) {
            router.showPlayground = true
        })
        out.append(PaletteItem(id: "import", title: "Import a model file", subtitle: "Library",
                               icon: "square.and.arrow.down", kind: .action) {
            router.section = .library
            router.importModel = true
        })

        for sort in LibrarySort.allCases where sort != library.sort {
            out.append(PaletteItem(id: "sort:\(sort.rawValue)", title: "Sort library by \(sort.title.lowercased())",
                                   subtitle: "Library", icon: "arrow.up.arrow.down", keywords: "order arrange",
                                   kind: .action) {
                library.sort = sort
                router.section = .library
            })
        }
        for (index, section) in Router.Section.visible().enumerated() {
            out.append(PaletteItem(id: "go:\(section.rawValue)", title: section.title, subtitle: "Go to screen",
                                   icon: section.icon, shortcut: index < 9 ? "⌘\(index + 1)" : nil,
                                   kind: .screen) { router.section = section })
        }
        for page in SettingsPage.allCases {
            out.append(PaletteItem(id: "settings:\(page.rawValue)", title: page.title,
                                   subtitle: "Settings", icon: page.icon, keywords: page.keywords, kind: .settings) {
                router.section = .settings
                router.settingsPage = page
            })
        }

        for saved in library.allModels.prefix(300) {
            out.append(PaletteItem(id: "model:\(saved.id)", title: saved.name,
                                   subtitle: saved.favorite ? "Library · Favorite" : "Library",
                                   icon: saved.favorite ? "star.fill" : "cube", kind: .model) {
                router.section = .library
                router.openModelID = saved.id
            })
        }
        return out
    }
}

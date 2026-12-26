import SwiftUI

/// Find models on other sites and print them with one tap.
struct ExploreView: View {
    @Environment(ExploreModel.self) private var explore
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var showSettings = false
    @State private var confirming: RemoteModel?
    @AppStorage(PrefKey.confirmExplorePrint) private var askFirst = false

    private let columns = [GridItem(.adaptive(minimum: 210), spacing: 20, alignment: .top)]
    private let siteColumns = [GridItem(.adaptive(minimum: 250), spacing: 0, alignment: .top)]

    // The modifiers are split into steps so the compiler can type-check
    // each one quickly.
    var body: some View {
        printAlerts(on: printDialogs(on: sheets(on: page)))
    }

    private var page: some View {
        @Bindable var explore = explore
        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                activity
                // Each heading sits close to what it heads.
                VStack(alignment: .leading, spacing: 10) { thingiverse }
                VStack(alignment: .leading, spacing: 10) { otherSites }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
            .animation(.dsSpring, value: explore.importStage)
            .animation(.dsSpring, value: library.uploadProgress == nil)
        }
        .screenBackground()
        .navigationTitle("Explore")
        .searchable(text: $explore.query, prompt: "Search models")
        .onSubmit(of: .search) { Task { await explore.search() } }
        .refreshable { await explore.search() }
        .task { if explore.results.isEmpty { await explore.search() } }
        .onAppear(perform: takeIncomingModel)
        .onChange(of: router.incomingModel) { _, _ in takeIncomingModel() }
        .onChange(of: explore.importStage == nil) { _, idle in if idle { takeIncomingModel() } }
        .toolbar {
            if !explore.browser.tabs.isEmpty {
                // Back to the sites left open, as they were.
                Button { explore.browser.isPresented = true } label: {
                    Label("Open browser", systemImage: "safari")
                }
            }
            Button { showSettings = true } label: { Label("Explore settings", systemImage: "gearshape") }
        }
        .task {
            // Start the browser's web processes once the tab has drawn.
            try? await Task.sleep(for: .seconds(1))
            guard !ProcessInfo.processInfo.arguments.contains("-UITestNoBrowserPrewarm") else { return }
            explore.prewarmBrowser()
        }
    }

    private func sheets(on content: some View) -> some View {
        @Bindable var explore = explore
        return content
        .sheet(isPresented: $showSettings) { ExploreSettingsView() }
        .fullScreenCover(isPresented: Binding(
            get: { explore.browser.isPresented }, set: { explore.browser.isPresented = $0 }
        )) {
            SiteBrowserView(browser: explore.browser)
        }
        .sheet(item: $explore.pendingReview) { review in
            ReadyToPrintView(review: review)
        }
        .dsHaptic(.success, trigger: explore.justSent.count) { old, new in new > old }
    }

    private func printDialogs(on content: some View) -> some View {
        content
        .confirmationDialog("Print this model?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), titleVisibility: .visible, presenting: confirming) { model in
            Button("Download and print") { Task { await explore.print(model) } }
            Button("Cancel", role: .cancel) {}
        } message: { model in
            Text("\(model.name) is downloaded, sliced if needed and sent to the printer.")
        }
        .alert("Check before printing", isPresented: Binding(
            get: { explore.pendingWarning != nil }, set: { if !$0 { explore.pendingWarning = nil } }
        ), presenting: explore.pendingWarning) { warning in
            Button("Print anyway") { Task { await explore.send(warning.model) } }
            Button("Keep in library", role: .cancel) {}
        } message: { warning in
            Text(warning.text + "\n\n\(warning.model.name) is saved in your library.")
        }
    }

    private func printAlerts(on content: some View) -> some View {
        content
        .alert("This file needs slicing", isPresented: Binding(
            get: { explore.needsSlicer != nil }, set: { if !$0 { explore.needsSlicer = nil } }
        ), presenting: explore.needsSlicer) { _ in
            Button("Set up slice server") { showSettings = true }
            Button("Not now", role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .alert("Is the build plate clear?", isPresented: Binding(
            get: { explore.pendingClearPlate != nil }, set: { if !$0 { explore.pendingClearPlate = nil } }
        ), presenting: explore.pendingClearPlate) { _ in
            Button("Plate is clear, print") { Task { await explore.plateIsClear() } }
            Button("Not yet", role: .cancel) { explore.notYet() }
        } message: { model in
            Text("The last print is still on the plate as far as the printer knows. \(model.name) is first in the queue.")
        }
    }

    /// A model file opened, shared or dropped elsewhere in the app. One is
    /// prepared at a time; the next waits until the current one is done.
    private func takeIncomingModel() {
        guard explore.importStage == nil, let pending = router.incomingModel else { return }
        router.incomingModel = nil
        Task { await explore.importAndPrint(pending.data, fileName: pending.name, pageURL: nil) }
    }

    /// A download from a site being prepared, and the upload to the printer.
    @ViewBuilder private var activity: some View {
        if let stage = explore.importStage {
            ActivityCard {
                StageTrack(stage: stage)
            }
            .transition(.opacity)
        }
        if let progress = library.uploadProgress {
            ActivityCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Sending to the printer")
                        .font(.subheadline.weight(.medium))
                    ProgressView(value: progress)
                    Text("\(Int(progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText(value: progress))
                        .animation(.dsSpring, value: progress)
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private var thingiverse: some View {
        SectionHeading(title: "Thingiverse",
                       subtitle: explore.needsKey ? nil
                           : explore.lastQuery.isEmpty ? "Popular right now" : "Results for \u{201C}\(explore.lastQuery)\u{201D}") {
            if explore.searching && !explore.results.isEmpty {
                ProgressView().controlSize(.small)
            }
        }
        if explore.needsKey {
            ActivityCard {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Connect Thingiverse").font(.headline)
                        Text("Add your own Thingiverse app token to search and print from Thingiverse here.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Add token") { showSettings = true }.primaryActionStyle()
                }
            }
        } else {
            if let error = explore.searchError {
                InlineError(message: error) { Task { await explore.search() } }
            }
            if explore.searching && explore.results.isEmpty {
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(0..<8, id: \.self) { _ in SkeletonCard() }
                }
                .transition(.opacity)
            } else if explore.results.isEmpty && explore.searchError == nil {
                ContentUnavailableView.search(text: explore.lastQuery)
                    .frame(minHeight: 220)
            } else {
                LazyVGrid(columns: columns, spacing: 24) {
                    ForEach(explore.results, id: \.id) { model in
                        ModelCard(model: model, stage: explore.stages[model.id],
                                  sent: explore.justSent.contains(model.id)) {
                            if askFirst { confirming = model } else { Task { await explore.print(model) } }
                        }
                        .onAppear {
                            if model.id == explore.results.last?.id { Task { await explore.loadMore() } }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }

    @ViewBuilder private var otherSites: some View {
        let q = explore.query.trimmingCharacters(in: .whitespaces)
        // With a search typed, each row opens that site's own search for it,
        // so one query covers every site; the sites themselves do the search.
        SectionHeading(q.isEmpty ? "More sites" : "Search \u{201C}\(q)\u{201D} on more sites",
                       subtitle: q.isEmpty
                           ? "These sites don't let apps download for you. Open one and tap its Download button: the file opens here, ready to check and print."
                           : "Each site's results open in the browser. Tap Download on a model there and it opens here, ready to print.")
        // One grouped surface of plain rows, not twelve separate tiles.
        LazyVGrid(columns: siteColumns, spacing: 0) {
            ForEach(explore.browserSources, id: \.id) { source in
                Button {
                    explore.browse(source)
                } label: {
                    SiteRow(source: source)
                }
                .buttonStyle(.pressable)
            }
        }
        .padding(.vertical, 4)
        .contentSurface(in: DS.card)
    }
}

/// Status at the top of a screen, on the plain content surface.
private struct ActivityCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentSurface(in: DS.card)
    }
}

/// A site as a row: name, the files it usually has, and an arrow that says
/// it opens in a browser.
private struct SiteRow: View {
    let source: ExploreSource

    var body: some View {
        // Top-aligned, so a row whose files line wraps keeps its tile and
        // name level with the rows beside it in the grid.
        HStack(alignment: .top, spacing: 12) {
            // A lettered tile, the way Safari shows a favourite without an
            // icon, so each row has something to scan by besides blue text.
            Text(String(source.name.prefix(1)))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.name).fontWeight(.semibold).foregroundStyle(.primary)
                Text(source.usualFiles).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                .padding(.top, 13)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A model in the results grid, drawn like an App Store or Music item: the
/// picture with rounded corners, the name and creator under it, and a small
/// capsule Print button. No card around it, and no prominent button on
/// every item, so the grid reads as content rather than a wall of controls.
private struct ModelCard: View {
    let model: RemoteModel
    let stage: PrepareStage?
    let sent: Bool
    let print: () -> Void

    private var byline: String {
        var parts: [String] = []
        if let creator = model.creator, !creator.isEmpty { parts.append(creator) }
        if let likes = model.likes { parts.append("\(likes) likes") }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RemoteThumbnail(url: model.thumbnailUrl.flatMap(URL.init(string:)), height: 160) { failed in
                placeholder(icon: failed ? "photo" : nil)
            }
            .clipShape(DS.tile)

            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name).font(.subheadline.weight(.semibold)).lineLimit(2, reservesSpace: true)
                    Text(byline).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                action
                    .animation(.dsSpring, value: stage)
                    .animation(.dsSpring, value: sent)
            }
            if let stage {
                StageTrack(stage: stage).transition(.opacity)
            }
        }
        .contextMenu {
            Button("Print", systemImage: "printer", action: print)
                .disabled(stage != nil)
            if let page = URL(string: model.pageUrl) {
                Link(destination: page) { Label("Open on Thingiverse", systemImage: "safari") }
                ShareLink(item: page)
            }
        }
    }

    @ViewBuilder private var action: some View {
        if stage != nil {
            ProgressView().controlSize(.small).frame(minWidth: 56)
        } else if sent {
            Label("Sent", systemImage: "checkmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        } else {
            Button("Print", action: print)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .accessibilityLabel("Print \(model.name)")
        }
    }

    private func placeholder(icon: String?) -> some View {
        Rectangle()
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
            .overlay {
                if let icon { Image(systemName: icon).font(.title2).foregroundStyle(.tertiary) }
            }
    }
}

/// Thingiverse token and the P1S slicer on the person's computer.
struct ExploreSettingsView: View {
    @Environment(ExploreModel.self) private var explore
    @Environment(\.dismiss) private var dismiss
    @State private var thingiverseToken = ""
    @State private var slicerAddress = ""
    @State private var slicerToken = ""
    @State private var testResult: String?
    @State private var testing = false
    @State private var addressError: String?

    /// In Settings it's a page that saves as you go; from Explore it's a
    /// sheet with Cancel and Save.
    var embedded = false

    var body: some View {
        if embedded {
            form
                .formStyle(.grouped)
                .listSectionSpacing(28)
                .screenBackground()
                .navigationTitle("Explore and slicer")
                .onAppear(perform: load)
                .onDisappear { save() }
        } else {
            NavigationStack {
                form
                    .scrollContentBackground(.hidden)
                    .background { AmbientBackground() }
                    .navigationTitle("Explore and slicer")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { if save() { dismiss() } }
                        }
                    }
                    .onAppear(perform: load)
            }
        }
    }

    private func load() {
        thingiverseToken = explore.settings.thingiverseToken ?? ""
        slicerAddress = explore.settings.slicerUrl ?? ""
        slicerToken = explore.settings.slicerToken ?? ""
    }

    private var form: some View {
        Form {
            Section {
                SecureField("App token", text: $thingiverseToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if let help = explore.apiSources.first?.keyHelp {
                    Text(help).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Thingiverse")
            } footer: {
                Text("The token stays in this iPad's Keychain and is only sent to api.thingiverse.com.")
            }

            Section {
                TextField("Computer address, e.g. 192.168.1.20", text: $slicerAddress)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Slicer token", text: $slicerToken)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if let addressError { Text(addressError).foregroundStyle(.statusRed) }
                HStack {
                    Button("Test connection") { Task { await test() } }
                        .buttonStyle(.bordered)
                        .tint(Color.appAccent)
                        .disabled(slicerAddress.isEmpty || testing)
                    if testing { ProgressView().padding(.leading, 8) }
                }
                if let testResult { Text(testResult).font(.callout) }
            } header: {
                Text("PC server (p1s-server)")
            } footer: {
                Text("Most models are STL or unsliced 3MF files. Run p1s-server on your PC or Steam Deck and the app sends those to it to slice. Already-sliced files skip this.")
            }
        }
    }

    private func normalizedAddress() -> String?? {
        let trimmed = slicerAddress.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .some(nil) }
        do {
            addressError = nil
            let url = try exploreNormalizeSlicerUrl(input: trimmed)
            return .some(url)
        } catch {
            addressError = describe(error)
            return nil
        }
    }

    @discardableResult
    private func save() -> Bool {
        guard let address = normalizedAddress() else { return false }
        func clean(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        explore.save(ExploreSettings(thingiverseToken: clean(thingiverseToken),
                                     slicerUrl: address, slicerToken: clean(slicerToken)))
        if let address { slicerAddress = address }
        return true
    }

    private func test() async {
        guard save() else { return }
        testResult = nil
        testing = true
        defer { testing = false }
        do {
            let status = try await explore.slicerStatus()
            testResult = "Connected to \(status.slicer) (p1s-server \(status.version))."
                + (status.meshProfiles ? "" : " It has no printer profiles yet, so STL files can't be sliced.")
        } catch {
            testResult = describe(error)
        }
    }
}

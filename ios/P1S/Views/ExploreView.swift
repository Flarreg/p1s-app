import SwiftUI

/// Find models on other sites and print them with one tap.
struct ExploreView: View {
    @Environment(ExploreModel.self) private var explore
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @State private var showSettings = false
    @State private var browsing: BrowseTarget?
    @State private var confirming: RemoteModel?
    @AppStorage(PrefKey.confirmExplorePrint) private var askFirst = false

    struct BrowseTarget: Identifiable {
        let source: ExploreSource
        let url: URL
        var id: String { source.id }
    }

    private let columns = [GridItem(.adaptive(minimum: 230), spacing: 16)]
    private let siteColumns = [GridItem(.adaptive(minimum: 200), spacing: 12)]

    var body: some View {
        @Bindable var explore = explore
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                activity
                thingiverse
                otherSites
            }
            .padding()
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
            .animation(.dsSpring, value: explore.importStage)
            .animation(.dsSpring, value: library.uploadProgress == nil)
        }
        .screenBackground()
        .navigationTitle("Explore")
        .searchable(text: $explore.query, prompt: "Search Thingiverse and other sites")
        .onSubmit(of: .search) { Task { await explore.search() } }
        .refreshable { await explore.search() }
        .task { if explore.results.isEmpty { await explore.search() } }
        .onAppear(perform: takeIncomingModel)
        .onChange(of: router.incomingModel) { _, _ in takeIncomingModel() }
        .onChange(of: explore.importStage == nil) { _, idle in if idle { takeIncomingModel() } }
        .toolbar {
            Button { showSettings = true } label: { Label("Explore settings", systemImage: "gearshape") }
        }
        .sheet(isPresented: $showSettings) { ExploreSettingsView() }
        .sheet(item: $browsing) { target in
            SiteBrowserView(source: target.source, start: target.url) { data, name, page in
                browsing = nil
                Task { await explore.importAndPrint(data, fileName: name, pageURL: page) }
            }
        }
        .sheet(item: $explore.pendingReview) { review in
            ReadyToPrintView(review: review)
        }
        .dsHaptic(.success, trigger: explore.justSent.count) { old, new in new > old }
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
            .transition(.move(edge: .top).combined(with: .opacity))
        }
        if let progress = library.uploadProgress {
            ActivityCard {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Sending to the printer", systemImage: "arrow.up.circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                    ProgressView(value: progress)
                    Text("\(Int(progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText(value: progress))
                        .animation(.dsSpring, value: progress)
                }
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    @ViewBuilder private var thingiverse: some View {
        SectionHeading(title: "Thingiverse",
                       subtitle: explore.query.isEmpty ? "Popular right now" : "Results for \u{201C}\(explore.query)\u{201D}") {
            if explore.searching && !explore.results.isEmpty {
                ProgressView().controlSize(.small)
            }
        }
        if explore.needsKey {
            ActivityCard {
                HStack(spacing: 16) {
                    Image(systemName: "key.horizontal.fill")
                        .font(.title)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Connect Thingiverse").font(.headline)
                        Text("Add your own Thingiverse app token to search and print from Thingiverse here.")
                            .font(.callout).foregroundStyle(.secondary)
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
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(0..<6, id: \.self) { _ in SkeletonCard() }
                }
                .transition(.opacity)
            } else if explore.results.isEmpty && explore.searchError == nil {
                ContentUnavailableView.search(text: explore.query)
                    .frame(minHeight: 220)
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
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
        SectionHeading("More sites",
                       subtitle: "These sites don't let apps download for you. Open one, tap its Download button, and the file goes straight to the printer.")
        GlassGroup(spacing: 12) {
            LazyVGrid(columns: siteColumns, spacing: 12) {
                ForEach(explore.browserSources, id: \.id) { source in
                    Button {
                        if let url = explore.browseURL(for: source) {
                            browsing = BrowseTarget(source: source, url: url)
                        }
                    } label: {
                        SiteTile(source: source)
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
    }
}

/// A glass card for status at the top of a screen.
private struct ActivityCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassSurface(in: DS.tile)
    }
}

private struct SiteTile: View {
    let source: ExploreSource

    var body: some View {
        HStack(spacing: 12) {
            Monogram(name: source.name)
            VStack(alignment: .leading, spacing: 4) {
                Text(source.name).font(.headline).foregroundStyle(.primary)
                Text(source.usualFiles).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.up.forward").font(.caption.weight(.bold)).foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(in: DS.tile, interactive: true)
        .contentShape(DS.tile)
    }
}

/// A site's first letter on a neutral tile. Neutral on purpose: twelve
/// different colours side by side would compete with the accent colour.
private struct Monogram: View {
    let name: String

    var body: some View {
        Text(String(name.prefix(1)))
            .font(.headline)
            .foregroundStyle(.secondary)
            .frame(width: 38, height: 38)
            .background(Color.primary.opacity(0.07), in: DS.inner)
            .accessibilityHidden(true)
    }
}

private struct ModelCard: View {
    let model: RemoteModel
    let stage: PrepareStage?
    let sent: Bool
    let print: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RemoteThumbnail(url: model.thumbnailUrl.flatMap(URL.init(string:)), height: 170) { failed in
                placeholder(icon: failed ? "photo" : nil)
            }
            .clipShape(DS.inner)
            .overlay(alignment: .topTrailing) {
                if let likes = model.likes {
                    Label("\(likes)", systemImage: "heart.fill")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .glassSurface(in: Capsule())
                        .padding(8)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(model.name).font(.headline).lineLimit(2, reservesSpace: true)
                Text(model.creator ?? " ").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }

            HStack(spacing: 8) {
                ZStack {
                    if let stage {
                        StageTrack(stage: stage)
                            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                            .transition(.opacity)
                    } else if sent {
                        Label("Sent", systemImage: "checkmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .transition(.opacity)
                    } else {
                        Button(action: print) {
                            Label("Print", systemImage: "printer.fill").frame(maxWidth: .infinity)
                        }
                        .primaryActionStyle()
                        .accessibilityLabel("Print \(model.name)")
                        .transition(.opacity)
                    }
                }
                .animation(.dsSpring, value: stage)
                .animation(.dsSpring, value: sent)
                if let page = URL(string: model.pageUrl) {
                    Link(destination: page) { Image(systemName: "safari") }
                        .secondaryActionStyle()
                        .accessibilityLabel("Open on Thingiverse")
                }
            }
        }
        .padding(12)
        .glassSurface(in: DS.card)
    }

    private func placeholder(icon: String?) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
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

    var body: some View {
        NavigationStack {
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
                    if let addressError { Text(addressError).foregroundStyle(.red) }
                    Button {
                        Task { await test() }
                    } label: {
                        HStack {
                            Text("Test connection")
                            if testing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(slicerAddress.isEmpty || testing)
                    if let testResult { Text(testResult).font(.callout) }
                } header: {
                    Text("P1S slicer on your computer")
                } footer: {
                    Text("Most models are STL or unsliced 3MF files. Run p1s-slicer on your PC or Steam Deck and the app sends those to it to slice. Already-sliced files skip this.")
                }
            }
            .scrollContentBackground(.hidden)
            .background { AmbientBackground() }
            .navigationTitle("Explore settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { if save() { dismiss() } }
                }
            }
            .onAppear {
                thingiverseToken = explore.settings.thingiverseToken ?? ""
                slicerAddress = explore.settings.slicerUrl ?? ""
                slicerToken = explore.settings.slicerToken ?? ""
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
            testResult = "Connected to \(status.slicer) (p1s-slicer \(status.version))."
                + (status.meshProfiles ? "" : " It has no printer profiles yet, so STL files can't be sliced.")
        } catch {
            testResult = describe(error)
        }
    }
}

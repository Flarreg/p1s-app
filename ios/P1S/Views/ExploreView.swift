import SwiftUI

/// Find models on other sites and print them with one tap.
struct ExploreView: View {
    @Environment(ExploreModel.self) private var explore
    @Environment(LibraryModel.self) private var library
    @State private var showSettings = false
    @State private var browsing: BrowseTarget?

    struct BrowseTarget: Identifiable {
        let source: ExploreSource
        let url: URL
        var id: String { source.id }
    }

    private let columns = [GridItem(.adaptive(minimum: 220), spacing: 16)]

    var body: some View {
        @Bindable var explore = explore
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let stage = explore.importStage {
                    StageBanner(text: "\(stage.label) your download…")
                }
                if let progress = library.uploadProgress {
                    ProgressView("Sending to the printer", value: progress)
                }
                thingiverse
                otherSites
            }
            .padding()
        }
        .navigationTitle("Explore")
        .searchable(text: $explore.query, prompt: "Search Thingiverse and other sites")
        .onSubmit(of: .search) { Task { await explore.search() } }
        .refreshable { await explore.search() }
        .task { if explore.results.isEmpty { await explore.search() } }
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
        .alert("Sliced for another printer", isPresented: Binding(
            get: { explore.pendingWarning != nil }, set: { if !$0 { explore.pendingWarning = nil } }
        ), presenting: explore.pendingWarning) { warning in
            Button("Print anyway") { Task { await explore.send(warning.model) } }
            Button("Keep in library", role: .cancel) {}
        } message: { warning in
            Text(warning.text + "\n\n\(warning.model.name) is saved in your library.")
        }
        .alert("Is the build plate clear?", isPresented: Binding(
            get: { explore.pendingClearPlate != nil }, set: { if !$0 { explore.pendingClearPlate = nil } }
        ), presenting: explore.pendingClearPlate) { model in
            Button("Plate is clear, print") { Task { await explore.plateIsClear() } }
            Button("Not yet", role: .cancel) { explore.notYet() }
        } message: { model in
            Text("The last print is still on the plate as far as the printer knows. \(model.name) is first in the queue.")
        }
    }

    @ViewBuilder private var thingiverse: some View {
        Text("Thingiverse").font(.title2.bold())
        if explore.needsKey {
            VStack(alignment: .leading, spacing: 8) {
                Text("Add your own Thingiverse app token to search and print from Thingiverse here.")
                Button("Add token") { showSettings = true }.buttonStyle(.borderedProminent)
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
        } else {
            if let error = explore.searchError {
                Text(error).foregroundStyle(.red)
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(explore.results, id: \.id) { model in
                    ModelCard(model: model, stage: explore.stages[model.id]) {
                        Task { await explore.print(model) }
                    }
                    .onAppear {
                        if model.id == explore.results.last?.id { Task { await explore.loadMore() } }
                    }
                }
            }
            if explore.searching {
                ProgressView().frame(maxWidth: .infinity)
            } else if explore.results.isEmpty && explore.searchError == nil {
                Text("Nothing found").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var otherSites: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("More sites").font(.title2.bold())
            Text("These sites don't let apps download for you. Open one, tap its Download button, and the file goes straight to the printer.")
                .font(.callout).foregroundStyle(.secondary)
        }
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(explore.browserSources, id: \.id) { source in
                Button {
                    if let url = explore.browseURL(for: source) {
                        browsing = BrowseTarget(source: source, url: url)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source.name).font(.headline)
                        Text(source.usualFiles).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct ModelCard: View {
    let model: RemoteModel
    let stage: PrepareStage?
    let print: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            AsyncImage(url: model.thumbnailUrl.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Rectangle().fill(.quaternary).overlay(Image(systemName: "cube").foregroundStyle(.secondary))
            }
            .frame(height: 160)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            Text(model.name).font(.headline).lineLimit(2)
            HStack {
                if let creator = model.creator { Text(creator).lineLimit(1) }
                Spacer()
                if let likes = model.likes { Label("\(likes)", systemImage: "heart") }
            }
            .font(.caption).foregroundStyle(.secondary)

            HStack {
                if let stage {
                    ProgressView().controlSize(.small)
                    Text(stage.label).font(.caption)
                    Spacer()
                } else {
                    Button(action: print) {
                        Label("Print", systemImage: "printer").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                if let page = URL(string: model.pageUrl) {
                    Link(destination: page) { Image(systemName: "safari") }
                        .accessibilityLabel("Open on Thingiverse")
                }
            }
        }
        .padding(10)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct StageBanner: View {
    let text: String
    var body: some View {
        HStack {
            ProgressView()
            Text(text)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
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

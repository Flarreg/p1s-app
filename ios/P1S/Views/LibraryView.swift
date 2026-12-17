import SwiftUI
import UniformTypeIdentifiers

/// Saved models: favorites, search, and adding prints to the queue.
struct LibraryView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ExploreModel.self) private var explore
    @Environment(Router.self) private var router

    @State private var showImporter = false
    @State private var selected: SavedModel?
    @State private var renaming: SavedModel?
    @State private var newName = ""
    @State private var toRemove: SavedModel?
    @Namespace private var zoom

    private let columns = [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 16)]

    var body: some View {
        @Bindable var library = library
        ScrollView {
            if let error = library.loadError {
                InlineError(message: error).padding([.horizontal, .top])
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(library.models, id: \.id) { model in
                    ModelTile(model: model, image: library.thumbnail(for: model)) {
                        library.toggleFavorite(model)
                    }
                    .onTapGesture { selected = model }
                    .accessibilityAddTraits(.isButton)
                    .zoomSource(model.id, in: zoom)
                    .transition(.opacity)
                    .contextMenu {
                        Button(model.favorite ? "Remove from favorites" : "Add to favorites",
                               systemImage: model.favorite ? "star.slash" : "star") {
                            library.toggleFavorite(model)
                        }
                        Button("Rename", systemImage: "pencil") {
                            newName = model.name
                            renaming = model
                        }
                        Button("Remove from library", systemImage: "trash", role: .destructive) {
                            toRemove = model
                        }
                    }
                }
            }
            .padding()
            .animation(.dsSpring, value: library.models.map(\.id))
            .animation(.dsSpring, value: library.models.map(\.favorite))
        }
        .screenBackground()
        .overlay {
            if library.models.isEmpty {
                if library.favoritesOnly || !library.search.isEmpty {
                    ContentUnavailableView.search(text: library.search)
                } else {
                    ContentUnavailableView {
                        Label("No saved models yet", systemImage: "star.square.on.square")
                    } description: {
                        Text("Add sliced .3mf files here to reprint them, keep favorites and queue several prints.")
                    } actions: {
                        Button("Add a file") { showImporter = true }.primaryActionStyle()
                    }
                }
            }
        }
        .navigationTitle("Library")
        .searchable(text: $library.search, prompt: "Search models")
        .toolbar {
            ToolbarItemGroup {
                Toggle(isOn: $library.favoritesOnly.animation(.dsSpring)) {
                    Label("Favorites only", systemImage: library.favoritesOnly ? "star.fill" : "star")
                        .contentTransition(.symbolEffect(.replace))
                }
                .toggleStyle(.button)
                Button { showImporter = true } label: { Label("Add a file", systemImage: "plus") }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: ModelFiles.importTypes,
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            // Read every file now, while access lasts. Sliced 3MFs are saved
            // as they are; anything else is converted and sliced first, one
            // at a time.
            var others: [(Data, String)] = []
            for url in urls {
                guard let data = try? ModelFiles.read(url) else {
                    library.add(contentsOf: url) // reports the read error
                    continue
                }
                let name = url.lastPathComponent
                if ModelFiles.isSliced(data, name: name) {
                    library.add(data, name: url.deletingPathExtension().deletingPathExtension().lastPathComponent)
                } else {
                    others.append((data, name))
                }
            }
            guard !others.isEmpty else { return }
            Task {
                for (data, name) in others {
                    await explore.importAndPrint(data, fileName: name, pageURL: nil, print: false)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let stage = explore.importStage {
                StageTrack(stage: stage)
                    .padding(14)
                    .frame(maxWidth: 420)
                    .glassSurface(in: DS.card)
                    .padding()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.dsSpring, value: explore.importStage == nil)
        .sheet(item: $selected) { model in
            NavigationStack { ModelDetail(model: model) }
                .zoomDestination(model.id, in: zoom)
        }
        .alert("Rename model", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") {
                if let model = renaming, !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                    library.rename(model, to: newName)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: router.openModelID, initial: true) { _, id in
            guard let id else { return }
            router.openModelID = nil
            if !library.models.contains(where: { $0.id == id }) {
                library.search = ""
                library.favoritesOnly = false
            }
            selected = library.models.first { $0.id == id }
        }
        .onChange(of: router.importModel, initial: true) { _, open in
            guard open else { return }
            router.importModel = false
            showImporter = true
        }
        .confirmationDialog("Remove \(toRemove?.name ?? "") from your library?",
                            isPresented: Binding(get: { toRemove != nil }, set: { if !$0 { toRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                if let model = toRemove { library.remove(model) }
            }
        } message: {
            Text("Queued prints of it are removed too. Files on the printer's SD card stay.")
        }
    }
}

extension SavedModel: Identifiable {}

private struct ModelTile: View {
    let model: SavedModel
    let image: UIImage?
    let toggleFavorite: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: "cube").font(.largeTitle).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 160)
                .background(Color.primary.opacity(0.05), in: DS.inner)

                Button(action: toggleFavorite) {
                    Image(systemName: model.favorite ? "star.fill" : "star")
                        .foregroundStyle(model.favorite ? Color.yellow : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                        .glassSurface(in: Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .padding(8)
                .dsHaptic(.impact(weight: .light), trigger: model.favorite)
                .accessibilityLabel(model.favorite ? "Remove from favorites" : "Add to favorites")
            }
            Text(model.name).font(.subheadline.weight(.semibold)).lineLimit(2, reservesSpace: true)
                .foregroundStyle(.primary)
            HStack(spacing: 8) {
                Text(Format.duration(minutes: model.plates.first?.printMinutes))
                if model.plates.count > 1 { Text("· \(model.plates.count) plates") }
                if model.printCount > 0 { Text("· printed \(model.printCount)×") }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let site = model.sourceSite {
                Text(site).font(.caption2.weight(.medium)).foregroundStyle(.tint)
            }
        }
        .padding(12)
        .glassSurface(in: DS.card)
        .contentShape(DS.card)
    }
}

/// One saved model: pick a plate and copies, then queue it.
private struct ModelDetail: View {
    let model: SavedModel
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var plate: UInt32 = 1
    @State private var copies = 1
    @State private var request = preferredPrintRequest(plate: 1)

    var body: some View {
        Form {
            Section {
                ModelPreview(source: .library(id: model.id, plate: plate), name: model.name,
                             picture: library.thumbnail(for: model), height: 340)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.name).font(.headline)
                        if let site = model.sourceSite { Text("From \(site)").font(.caption).foregroundStyle(.secondary) }
                        Text(Format.bytes(model.fileSize)).font(.caption).foregroundStyle(.secondary)
                        if let last = model.lastPrintedUnix {
                            Text("Last printed \(Date(timeIntervalSince1970: TimeInterval(last)).formatted(.relative(presentation: .named)))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if model.plates.count > 1 {
                Section("Plate") {
                    Picker("Plate", selection: $plate) {
                        ForEach(model.plates, id: \.index) { p in
                            Text("Plate \(p.index) · \(Format.duration(minutes: p.printMinutes))").tag(p.index)
                        }
                    }
                }
            }
            Section {
                Stepper("Copies: \(copies)", value: $copies, in: 1...50)
                Toggle("Use AMS", isOn: $request.useAms)
                Toggle("Auto bed leveling", isOn: $request.bedLeveling)
                Toggle("Timelapse", isOn: $request.timelapse)
            } header: {
                Text("Queue")
            } footer: {
                Text("AMS trays are matched to the filaments when each print starts. After every print the queue waits for you to confirm the plate is clear.")
            }
            Section {
                Button {
                    var r = request
                    r.plate = plate
                    r.trays = []
                    library.enqueue(model, request: r, copies: UInt32(copies))
                    dismiss()
                } label: {
                    Label("Add to queue", systemImage: "text.badge.plus").frame(maxWidth: .infinity)
                }
                .primaryActionStyle()
                .controlSize(.large)
                Button {
                    if let data = library.data(for: model) {
                        router.incomingData = .init(data: data, name: model.name + ".gcode.3mf")
                        router.section = .print
                    }
                    dismiss()
                } label: {
                    Label("Print now with full settings", systemImage: "printer").frame(maxWidth: .infinity)
                }
                .secondaryActionStyle()
                .controlSize(.large)
            }
            .listRowBackground(Color.clear)
        }
        .screenBackground()
        .navigationTitle("Model")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { dismiss() } }
        .onAppear {
            plate = model.plates.first?.index ?? 1
            request = preferredPrintRequest(plate: plate)
        }
    }
}

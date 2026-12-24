import SwiftUI
import UniformTypeIdentifiers

/// Saved models: favorites, search, sorting, and adding prints to the
/// queue. Select mode works on many models at once, like a file browser:
/// tap to pick, ⌘A for all, then favourite, queue or remove them. Every
/// one of those can be undone.
struct LibraryView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(ExploreModel.self) private var explore
    @Environment(Router.self) private var router

    @State private var showImporter = false
    @State private var selected: SavedModel?
    @State private var renaming: SavedModel?
    @State private var newName = ""
    @State private var selecting = false
    @State private var picked: Set<String> = []
    @Namespace private var zoom

    @AppStorage(SettingKey.tileSize) private var tileSize = "medium"
    private var columns: [GridItem] {
        let (lo, hi): (CGFloat, CGFloat) = switch tileSize {
        case "small": (140, 180)
        case "large": (240, 320)
        default: (165, 240)
        }
        return [GridItem(.adaptive(minimum: lo, maximum: hi), spacing: 20, alignment: .top)]
    }

    var body: some View {
        @Bindable var library = library
        ScrollView {
            if let error = library.loadError {
                InlineError(message: error, retry: { library.reload() }).padding([.horizontal, .top])
            }
            LazyVGrid(columns: columns, spacing: 24) {
                ForEach(library.models, id: \.id) { model in
                    // A button, not a tap gesture, so a keyboard, Full
                    // Keyboard Access and Switch Control can open it too.
                    Button {
                        if selecting { togglePick(model) } else { Perf.shared.begin("open.\(model.name)"); AnimationAudit.run(after: 4, tag: "model"); FrameWatch.watch("open", seconds: 1.5); selected = model }
                    } label: {
                        ModelTile(model: model, library: library,
                                  picked: selecting ? picked.contains(model.id) : nil)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(selecting && picked.contains(model.id) ? .isSelected : [])
                    .accessibilityIdentifier("model.\(model.name)")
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
                        Button("Select", systemImage: "checkmark.circle") {
                            withAnimation(.dsSpring) {
                                selecting = true
                                picked.insert(model.id)
                            }
                        }
                        Button("Remove from library", systemImage: "trash", role: .destructive) {
                            library.remove(model)
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .animation(.dsSpring, value: library.models.map(\.id))
            .animation(.dsSpring, value: library.models.map(\.favorite))
            .scrollTargetLayout()
        }
        // Library is built fresh on every visit; where it was scrolled to
        // lives in Router, so coming back lands on the same models.
        .scrollPosition(id: Binding(get: { router.libraryTopID }, set: { router.libraryTopID = $0 }), anchor: .top)
        .screenBackground()
        .emptyState(library.models.isEmpty) {
            if library.models.isEmpty {
                if library.favoritesOnly || !library.query.isEmpty {
                    ContentUnavailableView.search(text: library.search)
                } else {
                    ContentUnavailableView {
                        Label("No saved models yet", systemImage: "star.square.on.square")
                    } description: {
                        Text("Add 3MF, STL, STEP or other model files here to reprint them, keep favorites and queue several prints.")
                    } actions: {
                        Button("Add a file") { showImporter = true }.primaryActionStyle().controlSize(.large)
                    }
                }
            }
        }
        .navigationTitle("Library")
        .smartSearchable($library.query, keys: LibraryModel.searchKeys, values: library.searchValues,
                         prompt: "Search models")
        .toolbar {
            ToolbarItemGroup {
                if selecting {
                    Button(allPicked ? "Deselect all" : "Select all") {
                        picked = allPicked ? [] : Set(library.models.map(\.id))
                    }
                    .keyboardShortcut("a", modifiers: .command)
                    Button("Done") { endSelecting() }
                        .fontWeight(.semibold)
                        .keyboardShortcut(.cancelAction)
                } else {
                    Menu {
                        Picker("Sort by", selection: $library.sort) {
                            ForEach(LibrarySort.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                    }
                    .disabled(library.models.count < 2)
                    Toggle(isOn: $library.favoritesOnly.animation(.dsSpring)) {
                        Label("Favorites only", systemImage: library.favoritesOnly ? "star.fill" : "star")
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .toggleStyle(.button)
                    .disabled(library.models.isEmpty)
                    Button("Select") { withAnimation(.dsSpring) { selecting = true } }
                        .disabled(library.models.isEmpty)
                    Button { showImporter = true } label: { Label("Import a model file", systemImage: "square.and.arrow.down") }
                        .keyboardShortcut("o", modifiers: .command)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if selecting { selectionBar.dsTransition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.dsSpring, value: selecting)
        .onChange(of: library.models.map(\.id)) { _, ids in
            // Picks of models that went away (removed, filtered out) drop.
            picked.formIntersection(ids)
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: ModelFiles.importTypes,
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            // Sliced 3MFs are saved as they are; anything else is converted
            // and sliced first, one at a time. Files are read off the main
            // thread, so picking a dozen big files doesn't freeze the screen.
            Task {
                var others: [(Data, String)] = []
                for url in urls {
                    let name = url.lastPathComponent
                    let read = await Task.detached(priority: .userInitiated) { () -> (Data, Bool)? in
                        guard let data = try? ModelFiles.read(url) else { return nil }
                        return (data, ModelFiles.isSliced(data, name: name))
                    }.value
                    guard let read else {
                        library.add(contentsOf: url) // reports the read error
                        continue
                    }
                    let (data, sliced) = read
                    if sliced {
                        library.add(data, name: url.deletingPathExtension().deletingPathExtension().lastPathComponent)
                    } else {
                        others.append((data, name))
                    }
                }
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
                    .dsTransition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.dsSpring, value: explore.importStage == nil)
        .onChange(of: selected?.id) { _, id in
            if let model = selected, id != nil {
                Diagnostics.shared.note("Library: opened \(model.name), \(model.fileSize) bytes, \(model.plates.count) plates")
            } else {
                Diagnostics.shared.note("Library: closed the model")
            }
        }
        .sheet(item: $selected) { model in
            NavigationStack { ModelDetail(model: model) }
                .pageSheet()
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
            if id == Router.firstModel {
                selected = library.models.first
                return
            }
            if !library.models.contains(where: { $0.id == id }) {
                library.query = SmartSearchState()
                library.favoritesOnly = false
            }
            selected = library.models.first { $0.id == id }
        }
        .onChange(of: router.closeModel) { _, close in
            guard close else { return }
            router.closeModel = false
            selected = nil
        }
        .onChange(of: router.importModel, initial: true) { _, open in
            guard open else { return }
            router.importModel = false
            showImporter = true
        }
    }
}

extension LibraryView {
    private var allPicked: Bool { !library.models.isEmpty && picked.count == library.models.count }

    private var pickedModels: [SavedModel] { library.models.filter { picked.contains($0.id) } }

    private func togglePick(_ model: SavedModel) {
        if picked.contains(model.id) { picked.remove(model.id) } else { picked.insert(model.id) }
    }

    private func endSelecting() {
        withAnimation(.dsSpring) {
            selecting = false
            picked = []
        }
    }

    /// What to do with the picked models. ⌘⌫ removes them.
    private var selectionBar: some View {
        let models = pickedModels
        let allFavorite = !models.isEmpty && models.allSatisfy(\.favorite)
        return HStack(spacing: 12) {
            Text(models.isEmpty ? "Select models" : models.count == 1 ? "1 selected" : "\(models.count) selected")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
            Spacer(minLength: 8)
            Button {
                library.setFavorite(models, !allFavorite)
            } label: {
                Label(allFavorite ? "Unfavorite" : "Favorite", systemImage: allFavorite ? "star.slash" : "star")
            }
            Button {
                library.enqueue(models)
                endSelecting()
            } label: {
                Label("Add to queue", systemImage: "text.badge.plus")
            }
            Button(role: .destructive) {
                library.remove(models)
                endSelecting()
            } label: {
                Label("Remove", systemImage: "trash")
            }
            // ⌘⌫ as in Finder; a plain Backspace could fire while typing in search.
            .keyboardShortcut(.delete, modifiers: .command)
        }
        .disabled(models.isEmpty)
        .labelStyle(.titleAndIcon)
        .buttonStyle(.bordered)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: 640)
        .glassSurface(in: DS.card)
        .padding()
        .animation(.dsSpring, value: models.count)
    }
}

extension SavedModel: Identifiable {}

/// A saved model, laid out like an item in Files or Photos: the thumbnail
/// on a plain rounded tile, the name and print time under it. Favourites
/// carry a small star; favouriting is in the context menu and the selection
/// bar, so the grid has no button on every item.
private struct ModelTile: View {
    let model: SavedModel
    let library: LibraryModel
    /// In select mode, whether this tile is picked; nil otherwise.
    var picked: Bool? = nil
    /// Decoded off the main thread when the tile first appears; a tile
    /// that was seen before starts from the cache with no flash.
    @State private var loaded: UIImage?
    @AppStorage(SettingKey.tileSize) private var tileSize = "medium"
    @AppStorage(SettingKey.showFileType) private var showFileType = true
    @AppStorage(SettingKey.showPrintCount) private var showPrintCount = true

    private var image: UIImage? { loaded ?? library.cachedThumbnail(for: model) }
    private var pictureHeight: CGFloat {
        switch tileSize {
        case "small": 110
        case "large": 210
        default: 150
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().padding(10)
                } else {
                    Image(systemName: "cube").font(.largeTitle).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: pictureHeight)
            .task(id: model.id) {
                if loaded == nil { loaded = await library.loadThumbnail(for: model) }
            }
            .contentSurface(in: DS.tile)
            .overlay {
                if picked == true {
                    DS.tile.strokeBorder(Color.appAccent, lineWidth: 3)
                }
            }
            .overlay(alignment: .topLeading) {
                // Only worth a badge when the library mixes types; a row
                // of identical "3MF" labels says nothing.
                if showFileType, library.mixedFileTypes {
                    Text(LibraryModel.fileType(model.name))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        // A plain fill, not a blur: a blur per tile is
                        // extra drawing work on every tile of the grid.
                        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                        .padding(8)
                        .accessibilityLabel("\(LibraryModel.fileType(model.name)) file")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let picked {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(picked ? Color.white : Color.secondary,
                                         picked ? Color.appAccent : Color.clear)
                        .padding(8)
                        .accessibilityHidden(true)
                } else if model.favorite {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.statusGold)
                        .padding(8)
                        .accessibilityLabel("Favorite")
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(model.name).font(.subheadline.weight(.semibold)).lineLimit(2)
                    .foregroundStyle(.primary)
                Text(meta).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .animation(.dsPop, value: picked)
        .animation(.dsPop, value: model.favorite)
        .contentShape(Rectangle())
        .dsHaptic(.impact(weight: .light), trigger: model.favorite)
    }

    /// Print time, plates, times printed and the site, on one line.
    private var meta: String {
        var parts = [Format.duration(minutes: model.plates.first?.printMinutes)]
        if model.plates.count > 1 { parts.append("\(model.plates.count) plates") }
        if showPrintCount, model.printCount > 0 { parts.append("printed \(model.printCount)×") }
        if let site = model.sourceSite { parts.append(site) }
        return parts.joined(separator: " · ")
    }
}

/// A saved model: the 3D preview large, with the print choices beside it in
/// landscape or under it in portrait, in a page-sized sheet rather than a
/// phone-sized one. The preview is not inside a list row, so scrolling the
/// choices never tears down the 3D view.
private struct ModelDetail: View {
    let model: SavedModel
    @Environment(LibraryModel.self) private var library
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var plate: UInt32
    @State private var copies = 1
    @State private var opening = false
    @State private var request: PrintRequest

    init(model: SavedModel) {
        self.model = model
        // Set before the first load starts, so the preview loads one plate once.
        let first = model.plates.first?.index ?? 1
        _plate = State(initialValue: first)
        _request = State(initialValue: preferredPrintRequest(plate: first))
    }

    var body: some View {
        GeometryReader { geo in
            // One layout whose axis changes, not two branches: turning the
            // iPad keeps the same preview view, so the 3D model is not
            // loaded again on rotation.
            // Side by side only when the page is wider than tall: in portrait
            // a narrow, tall preview frames the model too tightly.
            let wide = geo.size.width >= 760 && geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 0))
                              : AnyLayout(VStackLayout(spacing: 0))
            layout {
                preview(height: wide ? geo.size.height - 32
                                     : min(geo.size.height * 0.4, 420))
                    .padding(wide ? EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)
                                  : EdgeInsets(top: 16, leading: 16, bottom: 8, trailing: 16))
                    .frame(width: wide ? geo.size.width * 0.6 : nil)
                if wide { Divider() }
                options
            }
        }
        .screenBackground()
        .navigationTitle(model.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }

    private func preview(height: CGFloat) -> some View {
        ModelPreview(source: .library(id: model.id, plate: plate), name: model.name,
                     // The tile already decoded it; reading the cache keeps
                     // file work off the frame that opens the sheet.
                     picture: library.cachedThumbnail(for: model), height: max(height, 240))
    }

    private var options: some View {
        Form {
            Section {
                LabeledContent("File size", value: Format.bytes(model.fileSize))
                if let minutes = model.plates.first(where: { $0.index == plate })?.printMinutes {
                    LabeledContent("Print time", value: Format.duration(minutes: minutes))
                }
                if let site = model.sourceSite { LabeledContent("From", value: site) }
                if let last = model.lastPrintedUnix {
                    LabeledContent("Last printed",
                                   value: Date(timeIntervalSince1970: TimeInterval(last)).formatted(.relative(presentation: .named)))
                }
            }
            if model.plates.count > 1 {
                Section {
                    Picker("Plate", selection: $plate) {
                        ForEach(model.plates, id: \.index) { p in
                            Text("Plate \(p.index)").tag(p.index)
                        }
                    }
                }
            }
            Section {
                Stepper("Copies: \(copies)", value: $copies, in: 1...50)
                Toggle("Use the AMS", isOn: $request.useAms)
                Toggle("Auto bed leveling", isOn: $request.bedLeveling)
                Toggle("Timelapse", isOn: $request.timelapse)
            } header: {
                Text("Print options")
            } footer: {
                Text("AMS slots are matched to the filaments when each print starts. Between prints the queue waits for you to confirm the plate is clear.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 12, for: .scrollContent)
        // Both ways to print stay in view at the bottom, however far the
        // options scroll.
        .safeAreaInset(edge: .bottom) {
            // Side by side when both labels fit on one line, stacked when
            // the column is narrow (the options column in landscape).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { queueButton; printButton }
                VStack(spacing: 10) { printButton; queueButton }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(Color(uiColor: .systemGroupedBackground))
        }
    }

    private var queueButton: some View {
        Button {
            var r = request
            r.plate = plate
            r.trays = []
            library.enqueue(model, request: r, copies: UInt32(copies))
            dismiss()
        } label: {
            Label(copies > 1 ? "Add \(copies) to queue" : "Add to queue", systemImage: "text.badge.plus")
                .lineLimit(1)
                // Full width when measured, so the bar stacks instead of cutting the label.
                .fixedSize(horizontal: true, vertical: false)
                .frame(maxWidth: .infinity, minHeight: 30)
        }
        .buttonStyle(.bordered)
        // Gray rather than blue on blue, so it reads in dark mode.
        .tint(.primary)
        .controlSize(.large)
    }

    /// Opens the print page with this file, where filaments, plate and
    /// options are set before it goes to the printer.
    private var printButton: some View {
        Button {
            opening = true
            Task {
                if let data = await library.loadData(for: model) {
                    router.incomingData = .init(data: data, name: model.name + ".gcode.3mf")
                    router.section = .print
                }
                opening = false
                dismiss()
            }
        } label: {
            Label {
                Text("Print…")
            } icon: {
                if opening { ProgressView().controlSize(.small) } else { Image(systemName: "printer") }
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity, minHeight: 30)
        }
        .disabled(opening)
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .accessibilityHint("Opens the print page with every setting.")
    }
}

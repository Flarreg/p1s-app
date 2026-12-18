import SwiftUI
import UniformTypeIdentifiers
import simd

// The CAD tab: the feature history and bodies on the left, the 3D view in
// the middle with its tools along the top, and the inspector on the right
// while a feature is being made or changed. Sketches open full screen.

struct CadView: View {
    @Environment(Router.self) private var router
    private var store: CadStore { CadStore.shared }

    @State private var command = ViewerCommand()
    @State private var showEdges = true
    @State private var showGrid = true
    @State private var showBrowser = true
    @State private var sectionOn = false
    @State private var sectionAxis = 0
    @State private var sectionOffset = 0.0
    @State private var sectionFlip = false
    @State private var measuring = false
    @State private var measurePicks: [CadPick] = []
    @State private var measureLines: [String] = []
    @State private var exportFile: ExportFile?
    @State private var importing = false
    @State private var working: String?
    @State private var renamingDoc = false
    @State private var docName = ""
    @State private var renamingFeature: CadFeature?
    @State private var featureName = ""
    @State private var showParameters = false
    @State private var showInterference = false
    @State private var openDrawing: DrawingTarget?

    var body: some View {
        HStack(spacing: 0) {
            if showBrowser {
                CadBrowser(store: store, renameFeature: { f in featureName = f.name; renamingFeature = f })
                    .frame(width: 280)
                    .transition(.move(edge: .leading))
                Divider()
            }
            ZStack {
                viewport
                overlays
            }
            if store.edit != nil {
                Divider()
                CadInspector(store: store)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.dsSpring, value: store.edit != nil)
        .animation(.dsSpring, value: showBrowser)
        .navigationTitle(store.doc.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu { documentMenu }
        .toolbar { toolbar }
        .fullScreenCover(isPresented: sketchOpen) {
            if let sketch = store.sketch { SketchEditorView(model: sketch, store: store) }
        }
        .sheet(item: $exportFile) { file in ShareSheet(url: file.url).ignoresSafeArea() }
        .sheet(isPresented: $showParameters) { ParametersView(store: store) }
        .sheet(isPresented: $showInterference) { InterferenceSheet(store: store) }
        .fullScreenCover(item: $openDrawing) { t in DrawingScreen(store: store, sheetID: t.id) }
        .fileImporter(isPresented: $importing, allowedContentTypes: stepTypes) { result in importSTEP(result) }
        .alert("Rename design", isPresented: $renamingDoc) {
            TextField("Name", text: $docName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { store.rename(docName) }
        }
        .alert("Rename feature", isPresented: Binding(get: { renamingFeature != nil }, set: { if !$0 { renamingFeature = nil } })) {
            TextField("Name", text: $featureName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let f = renamingFeature { store.renameFeature(f.id, featureName) } }
        }
        .onChange(of: measuring) { _, on in
            measurePicks = []
            measureLines = []
            if on { store.selection = [] }
        }
        .onChange(of: store.scene.generation) { _, _ in
            if measuring { measurePicks = []; measureLines = [] }
        }
    }

    private var sketchOpen: Binding<Bool> {
        Binding(get: { store.sketch != nil }, set: { if !$0 { store.cancelSketch() } })
    }

    private var stepTypes: [UTType] {
        [UTType(filenameExtension: "step"), UTType(filenameExtension: "stp")].compactMap { $0 } + [.data]
    }

    // MARK: Viewport

    private var viewport: some View {
        CadViewport(
            scene: store.scene,
            selection: measuring ? measurePicks : store.selection,
            filter: measuring ? [.faces, .edges] : store.pickFilter,
            section: section,
            showEdges: showEdges,
            showGrid: showGrid,
            command: command
        ) { pick, point in
            if measuring {
                guard let pick else { measurePicks = []; measureLines = []; return }
                if let i = measurePicks.firstIndex(of: pick) { measurePicks.remove(at: i) } else { measurePicks.append(pick) }
                if measurePicks.count > 2 { measurePicks.removeFirst(measurePicks.count - 2) }
                runMeasure()
            } else {
                store.apply(pick: pick, at: point)
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private var section: SectionPlane? {
        guard sectionOn else { return nil }
        var n = V3.zero
        n[sectionAxis] = sectionFlip ? -1 : 1
        var p = V3.zero
        p[sectionAxis] = sectionOffset
        return SectionPlane(point: p, normal: n)
    }

    private var sectionRange: ClosedRange<Double> {
        guard let b = store.scene.bounds, b.min.x.isFinite else { return -50...50 }
        let lo = b.min[sectionAxis], hi = b.max[sectionAxis]
        return hi - lo < 1e-6 ? (lo - 1)...(hi + 1) : lo...hi
    }

    // MARK: Overlays

    private var overlays: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                if let hint = pickHint {
                    Label(hint, systemImage: "hand.tap")
                        .font(.subheadline)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .glassSurface(in: Capsule())
                        .transition(.opacity)
                }
                Spacer()
                if store.building {
                    ProgressView().controlSize(.small)
                        .padding(10).glassSurface(in: Circle())
                }
            }
            .padding(12)
            Spacer()
            HStack(alignment: .bottom, spacing: 12) {
                viewControls
                Spacer()
                VStack(alignment: .trailing, spacing: 10) {
                    if sectionOn { sectionPanel }
                    if measuring { measurePanel }
                    if let w = working {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(w).font(.subheadline) }
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .glassSurface(in: Capsule())
                    }
                    if let m = store.message {
                        Text(m)
                            .font(.subheadline)
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .glassSurface(in: Capsule())
                            .onTapGesture { store.message = nil }
                            .task(id: m) {
                                try? await Task.sleep(for: .seconds(4))
                                if store.message == m { store.message = nil }
                            }
                    }
                }
            }
            .padding(12)
        }
        .animation(.dsPop, value: pickHint)
        .animation(.dsPop, value: sectionOn)
        .animation(.dsPop, value: measuring)
    }

    private var pickHint: String? {
        if measuring { return measurePicks.isEmpty ? "Tap faces or edges to measure" : nil }
        guard let e = store.edit, let f = e.field else { return nil }
        switch f {
        case .profile: return "Tap the regions to use"
        case .profiles: return "Tap a region in each sketch, in order"
        case .path:
            if case .rib = e.feature.kind { return "Tap the rib's sketch line" }
            return "Tap a curve of the path sketch"
        case .axis, .direction, .direction2: return "Tap a straight edge or sketch line"
        case .edges:
            switch e.feature.kind {
            case .fillet, .chamfer: return "Tap edges, or a face for every edge around it. Smooth runs of edges follow along."
            default: return "Tap edges"
            }
        case .faces:
            if case .draft = e.feature.kind { return "Tap the faces to tilt" }
            if case .thread = e.feature.kind { return "Tap the side of a shaft or the inside of a hole" }
            return "Tap faces to remove"
        case .face: return "Tap a flat face"
        case .plane: return "Tap a flat face or construction plane"
        case .bodies: return "Tap bodies"
        case .target: return "Tap the body to change"
        case .tools: return "Tap the bodies to combine with it"
        case .features: return "Tap features in the history"
        case .jointMoving: return "Tap a face or edge on the part that moves"
        case .jointFixed: return "Tap a face or edge on the part it attaches to"
        case .curves: return "Tap a curve in each sketch to use"
        }
    }

    private var viewControls: some View {
        HStack(spacing: 2) {
            Menu {
                ForEach(ViewerAngle.allCases) { a in
                    Button { command = ViewerCommand(angle: a, id: command.id + 1) } label: { Label(a.title, systemImage: a.symbol) }
                }
            } label: {
                Image(systemName: "cube").frame(width: 40, height: 36)
            }
            .accessibilityLabel("View angle")
            Button { command = ViewerCommand(angle: .standard, id: command.id + 1) } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 40, height: 36)
            }
            .accessibilityLabel("Reset view")
            Button { showEdges.toggle() } label: {
                Image(systemName: showEdges ? "square.on.square" : "square.on.square.dashed").frame(width: 40, height: 36)
            }
            .accessibilityLabel(showEdges ? "Hide edges" : "Show edges")
            Button { showGrid.toggle() } label: {
                Image(systemName: showGrid ? "grid" : "square").frame(width: 40, height: 36)
            }
            .accessibilityLabel(showGrid ? "Hide grid" : "Show grid")
        }
        .buttonStyle(.plain)
        .padding(4)
        .glassSurface(in: Capsule())
    }

    private var sectionPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Section").font(.headline)
                Spacer()
                Picker("Axis", selection: $sectionAxis) {
                    Text("X").tag(0); Text("Y").tag(1); Text("Z").tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 120)
                Button { sectionFlip.toggle() } label: { Image(systemName: "arrow.left.arrow.right") }
                    .accessibilityLabel("Flip side")
            }
            Slider(value: $sectionOffset, in: sectionRange)
            Text("\(["X", "Y", "Z"][sectionAxis]) = \(Format.mm(sectionOffset))")
                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding(14)
        .frame(width: 300)
        .glassSurface(in: DS.tile)
        .onChange(of: sectionAxis) { _, _ in
            let r = sectionRange
            sectionOffset = (r.lowerBound + r.upperBound) / 2
        }
    }

    private var measurePanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Measure").font(.headline)
                Spacer()
                Button("Done") { measuring = false }.buttonStyle(.borderless)
            }
            if measureLines.isEmpty {
                Text(totalsLine).font(.subheadline).foregroundStyle(.secondary)
            } else {
                ForEach(measureLines, id: \.self) { Text($0).font(.subheadline).monospacedDigit().textSelection(.enabled) }
            }
        }
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .glassSurface(in: DS.tile)
    }

    private var totalsLine: String {
        let bodies = store.scene.bodies.filter { !$0.hidden }
        let volume = bodies.compactMap { $0.properties?.volume }.reduce(0, +)
        guard !bodies.isEmpty else { return "No bodies yet" }
        var s = "\(bodies.count == 1 ? "1 body" : "\(bodies.count) bodies"), \(Format.number(volume / 1000, digits: 2)) cm³"
        if let b = store.scene.bounds {
            let d = b.max - b.min
            s += "\n\(Format.number(d.x, digits: 1)) × \(Format.number(d.y, digits: 1)) × \(Format.number(d.z, digits: 1)) mm"
        }
        return s
    }

    private func runMeasure() {
        let picks = measurePicks
        let scene = store.scene
        Task {
            let lines = await CadMeasure.describe(picks, scene: scene)
            if picks == measurePicks { measureLines = lines }
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button { showBrowser.toggle() } label: { Image(systemName: "sidebar.left") }
                .accessibilityLabel(showBrowser ? "Hide history" : "Show history")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Button("Top plane (XY)") { store.newSketch(on: PlaneRef(base: .xy)) }
                Button("Front plane (XZ)") { store.newSketch(on: PlaneRef(base: .xz)) }
                Button("Right plane (YZ)") { store.newSketch(on: PlaneRef(base: .yz)) }
                Divider()
                ForEach(store.doc.features.prefix(store.doc.activeCount).filter { $0.kind.isPlane }) { f in
                    Button(f.name) { store.newSketch(on: PlaneRef(base: .datum(f.id))) }
                }
                Divider()
                Button("On selected face or plane") {
                    if let p = selectedSketchPlane { store.newSketch(on: p) }
                }
                .disabled(selectedSketchPlane == nil)
                Divider()
                Button { store.start(.plane) } label: { Label("Construction Plane", systemImage: "square.dashed") }
                    .disabled(store.edit != nil)
            } label: {
                Label("Sketch", systemImage: "pencil.and.outline")
            } primaryAction: {
                store.newSketch(on: selectedSketchPlane ?? PlaneRef(base: .xy))
            }
            .help("New sketch (on the selected face or plane, or the top plane)")

            featureMenu("Create", "square.3.layers.3d.top.filled", [.extrude, .revolve, .sweep, .loft, .hole, .thread, .rib],
                        extra: [.box, .cylinder, .sphere, .cone, .torus, .coil])
            featureMenu("Modify", "square.dashed.inset.filled", [.fillet, .chamfer, .shell, .draft, .pushPull, .split, .combine, .move])
            featureMenu("Pattern", "square.grid.3x3", [.pattern, .mirror])
            featureMenu("Surface", "water.waves", [.surfaceExtrude, .surfaceRevolve, .surfaceLoft, .patch, .sew, .thicken])
            featureMenu("Sheet Metal", "rectangle.portrait.and.arrow.forward", [.sheetMetal])
            Button { store.start(.joint) } label: { Label("Joint", systemImage: "link") }
                .help("Place one body against another with a joint")
                .disabled(store.edit != nil || store.scene.bodies.count < 2)

            Button { showParameters = true } label: { Label("Parameters", systemImage: "function") }
                .help("Named values that drive dimensions and features")
                .disabled(store.edit != nil)

            Menu {
                Toggle(isOn: $measuring) { Label("Measure", systemImage: "ruler") }
                Toggle(isOn: $sectionOn) { Label("Section view", systemImage: "square.split.diagonal") }
                Divider()
                Button { showInterference = true } label: { Label("Check Interference", systemImage: "exclamationmark.triangle") }
                    .disabled(store.scene.bodies.filter { !$0.hidden }.count < 2)
            } label: {
                Label("Inspect", systemImage: "ruler")
            }

            Menu {
                ForEach(store.doc.drawingList) { sheet in
                    Button(sheet.name) { openDrawing = DrawingTarget(id: sheet.id) }
                }
                if !store.doc.drawingList.isEmpty { Divider() }
                Button { newDrawing() } label: { Label("New Drawing", systemImage: "plus") }
            } label: {
                Label("Drawing", systemImage: "doc.richtext")
            } primaryAction: {
                if let first = store.doc.drawingList.first { openDrawing = DrawingTarget(id: first.id) } else { newDrawing() }
            }
            .help("2D drawings with views, dimensions and PDF or DXF export")
            .disabled(store.edit != nil || store.scene.bodies.isEmpty)

            Menu {
                Button { export(.threeMF) } label: { Label("3MF", systemImage: "cube") }
                Button { export(.stl) } label: { Label("STL", systemImage: "triangle") }
                Button { export(.step) } label: { Label("STEP", systemImage: "gearshape.2") }
                Divider()
                Button { importing = true } label: { Label("Import STEP…", systemImage: "square.and.arrow.down") }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .disabled(working != nil)

            Button { sliceAndPrint() } label: { Label("Slice and Print", systemImage: "printer") }
                .disabled(working != nil || store.scene.bodies.allSatisfy(\.hidden))
                .help("Slice the visible bodies and print them")
        }
    }

    private func newDrawing() {
        var sheet = DrawingSheet()
        sheet.name = "Drawing \(store.doc.drawingList.count + 1)"
        sheet.title = store.doc.name
        let id = sheet.id
        store.mutate("New drawing", rebuild: false) { $0.drawingList.append(sheet) }
        openDrawing = DrawingTarget(id: id)
    }

    /// Where a new sketch goes: the one selected flat face or construction plane.
    private var selectedSketchPlane: PlaneRef? {
        guard store.selection.count == 1, let pick = store.selection.first else { return nil }
        switch pick {
        case .face(let b, let f):
            guard store.faceInfo(pick)?.planar == true, let r = store.faceRef(b, f) else { return nil }
            return PlaneRef(base: .face(r))
        case .datum(let id):
            return PlaneRef(base: .datum(id))
        default:
            return nil
        }
    }

    private func featureMenu(_ title: String, _ symbol: String, _ items: [NewFeature], extra: [NewFeature] = []) -> some View {
        Menu {
            ForEach(items) { f in
                Button { store.start(f) } label: { Label(f.title, systemImage: f.symbol) }
            }
            if !extra.isEmpty {
                Divider()
                Menu("Primitives") {
                    ForEach(extra) { f in
                        Button { store.start(f) } label: { Label(f.title, systemImage: f.symbol) }
                    }
                }
            }
        } label: {
            Label(title, systemImage: symbol)
        }
        .disabled(store.edit != nil)
    }

    @ViewBuilder
    private var documentMenu: some View {
        Button { store.newDocument() } label: { Label("New Design", systemImage: "plus") }
        Button { store.duplicateDocument() } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
        Button { docName = store.doc.name; renamingDoc = true } label: { Label("Rename…", systemImage: "pencil") }
        if store.documents.count > 1 {
            Divider()
            Menu("Open") {
                ForEach(store.documents.filter { $0.id != store.doc.id }) { d in
                    Button(d.name) { store.openDocument(d.id) }
                }
            }
        }
        Divider()
        Button(role: .destructive) { store.deleteDocument(store.doc.id) } label: { Label("Delete Design", systemImage: "trash") }
    }

    // MARK: Files

    private enum ExportKind { case threeMF, stl, step }

    private func export(_ kind: ExportKind) {
        working = "Exporting…"
        Task {
            defer { working = nil }
            do {
                let url: URL
                switch kind {
                case .threeMF: url = try await store.export3MF()
                case .stl: url = try await store.exportSTL()
                case .step: url = try await store.exportSTEP()
                }
                exportFile = ExportFile(url: url)
            } catch {
                store.message = (error as? CadError)?.message ?? error.localizedDescription
            }
        }
    }

    private func sliceAndPrint() {
        working = "Preparing the model…"
        Task {
            defer { working = nil }
            do {
                let url = try await store.export3MF()
                let data = try Data(contentsOf: url)
                router.incomingModel = Router.PendingPrint(data: data, name: url.lastPathComponent)
                router.section = .explore
            } catch {
                store.message = (error as? CadError)?.message ?? error.localizedDescription
            }
        }
    }

    private func importSTEP(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            store.message = "Couldn't read \(url.lastPathComponent)"
            return
        }
        store.importSTEP(data, name: url.deletingPathExtension().lastPathComponent)
    }
}

struct ExportFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - Browser

/// The feature history, bodies and sketches.
struct CadBrowser: View {
    let store: CadStore
    let renameFeature: (CadFeature) -> Void
    @State private var renamingBody: Int?
    @State private var bodyName = ""

    var body: some View {
        List {
            Section("History") {
                if store.doc.features.isEmpty {
                    Text("Start with a sketch, or add a box from Create.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                ForEach(Array(store.doc.features.enumerated()), id: \.element.id) { i, f in
                    featureRow(f, index: i)
                    if store.doc.rollback == i + 1 && i + 1 < store.doc.features.count {
                        rollbackBar
                    }
                }
            }
            if !store.scene.bodies.isEmpty {
                Section("Bodies") {
                    ForEach(store.scene.bodies.indices, id: \.self) { i in bodyRow(i) }
                }
            }
        }
        .listStyle(.sidebar)
        .alert("Rename body", isPresented: Binding(get: { renamingBody != nil }, set: { if !$0 { renamingBody = nil } })) {
            TextField("Name", text: $bodyName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { if let i = renamingBody { store.renameBody(i, bodyName) } }
        }
    }

    private var rollbackBar: some View {
        Button { store.setRollback(nil) } label: {
            HStack(spacing: 8) {
                Rectangle().fill(Color.accentColor).frame(height: 2)
                Text("Roll forward").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
        .buttonStyle(.plain)
        .listRowSeparator(.hidden)
    }

    private func featureRow(_ f: CadFeature, index i: Int) -> some View {
        let active = i < store.doc.activeCount
        let error = store.featureError(f.id)
        let picking = store.edit?.field == .features
        let included: Bool = {
            switch store.edit?.feature.kind {
            case .pattern(let x)?: x.features.contains(f.id)
            case .mirror(let x)?: x.features.contains(f.id)
            default: false
            }
        }()
        let editing = store.edit?.index == i
        return Button {
            if picking { store.toggleFeatureInEdit(f.id) } else { store.beginEditing(f.id) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: f.kind.symbol)
                    .frame(width: 22)
                    .foregroundStyle(error != nil ? Color.red : Color.accentColor)
                Text(f.name)
                    .strikethrough(f.suppressed)
                    .foregroundStyle(active && !f.suppressed ? Color.primary : Color.secondary)
                Spacer()
                if let error {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).help(error)
                }
                if f.kind.isSketch || f.kind.isPlane {
                    Button { store.toggleSketchHidden(f.id) } label: {
                        Image(systemName: store.doc.hiddenSketches.contains(f.id) ? "eye.slash" : "eye")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(store.doc.hiddenSketches.contains(f.id) ? "Show \(f.kind.typeName.lowercased())" : "Hide \(f.kind.typeName.lowercased())")
                }
                if picking && included { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
        }
        .buttonStyle(.plain)
        .listRowBackground(editing ? Color.accentColor.opacity(0.12) : nil)
        .contextMenu {
            Button { store.beginEditing(f.id) } label: { Label("Edit", systemImage: "slider.horizontal.3") }
            Button { renameFeature(f) } label: { Label("Rename", systemImage: "pencil") }
            Button { store.toggleSuppressed(f.id) } label: {
                Label(f.suppressed ? "Unsuppress" : "Suppress", systemImage: f.suppressed ? "eye" : "eye.slash")
            }
            Button { store.setRollback(i + 1) } label: { Label("Roll Back to Here", systemImage: "backward.end") }
            if i > 0 {
                Button { store.moveFeature(from: IndexSet(integer: i), to: i - 1) } label: { Label("Move Up", systemImage: "arrow.up") }
            }
            if i + 1 < store.doc.features.count {
                Button { store.moveFeature(from: IndexSet(integer: i), to: i + 2) } label: { Label("Move Down", systemImage: "arrow.down") }
            }
            Divider()
            Button(role: .destructive) { store.deleteFeature(f.id) } label: { Label("Delete", systemImage: "trash") }
        }
    }

    private func bodyRow(_ i: Int) -> some View {
        let b = store.scene.bodies[i]
        let selected = store.selection.contains(.body(i))
        return HStack(spacing: 10) {
            Circle()
                .fill(Color(uiColor: CadViewport.Coordinator.color(hex: b.colorHex) ?? UIColor(red: 0.72, green: 0.75, blue: 0.80, alpha: 1)))
                .frame(width: 12, height: 12)
            Text(b.name).foregroundStyle(b.hidden ? Color.secondary : Color.primary)
            Spacer()
            if let v = b.properties?.volume {
                Text("\(Format.number(v / 1000, digits: 2)) cm³").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Button { store.toggleBodyHidden(i) } label: {
                Image(systemName: b.hidden ? "eye.slash" : "eye").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(b.hidden ? "Show \(b.name)" : "Hide \(b.name)")
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if store.edit != nil {
                store.apply(pick: .body(i), at: nil)
            } else if selected {
                store.selection.removeAll { $0 == .body(i) }
            } else {
                store.selection.append(.body(i))
            }
        }
        .listRowBackground(selected ? Color.accentColor.opacity(0.12) : nil)
        .contextMenu {
            Button { bodyName = b.name; renamingBody = i } label: { Label("Rename", systemImage: "pencil") }
            Menu("Colour") {
                ForEach(CadBrowser.palette.indices, id: \.self) { k in
                    Button(CadBrowser.palette[k].0) { store.setBodyColor(i, CadBrowser.palette[k].1) }
                }
                Button("Default") { store.setBodyColor(i, nil) }
            }
            Button { store.toggleBodyHidden(i) } label: { Label(b.hidden ? "Show" : "Hide", systemImage: b.hidden ? "eye" : "eye.slash") }
        }
    }

    static let palette: [(String, String)] = [
        ("Graphite", "4A4D52"), ("Silver", "B8BFC9"), ("White", "EDEDED"), ("Red", "C8423B"),
        ("Orange", "E07A2E"), ("Yellow", "E5C143"), ("Green", "4E9A5B"), ("Blue", "3D6FB6"), ("Purple", "7C5BB0"),
    ]
}

// MARK: - Measure

enum CadMeasure {
    /// Plain-language measurements for one or two picks.
    static func describe(_ picks: [CadPick], scene: CadScene) async -> [String] {
        func face(_ p: CadPick) -> FaceInfo? {
            guard case .face(let b, let f) = p, scene.bodies.indices.contains(b), scene.bodies[b].faces.indices.contains(f - 1) else { return nil }
            return scene.bodies[b].faces[f - 1]
        }
        func edge(_ p: CadPick) -> EdgeInfo? {
            guard case .edge(let b, let e) = p, scene.bodies.indices.contains(b), scene.bodies[b].edges.indices.contains(e - 1) else { return nil }
            return scene.bodies[b].edges[e - 1]
        }
        func single(_ p: CadPick) -> [String] {
            if let f = face(p) {
                var out = ["Area \(Format.number(f.area, digits: 2)) mm²"]
                if f.cylindrical { out.append("Radius \(Format.mm(f.radius)), ⌀\(Format.mm(f.radius * 2))") }
                return out
            }
            if let e = edge(p) {
                var out = ["Length \(Format.mm(e.length))"]
                if e.kind == 1 { out.append("Radius \(Format.mm(e.radius)), ⌀\(Format.mm(e.radius * 2))") }
                return out
            }
            return []
        }
        guard let first = picks.first else { return [] }
        guard picks.count == 2 else { return single(first) }
        let second = picks[1]
        var lines: [String] = []
        let d = try? await Kernel.run { () -> (distance: Double, a: V3, b: V3)? in
            func shape(_ p: CadPick) -> BRep? {
                guard let b = p.body, scene.bodies.indices.contains(b) else { return nil }
                let whole = scene.bodies[b].shape
                switch p {
                case .face(_, let f): return try? Kernel.subFace(whole, f)
                case .edge(_, let e): return try? Kernel.subEdge(whole, e)
                case .body: return whole
                default: return nil
                }
            }
            guard let sa = shape(first), let sb = shape(second) else { return nil }
            return Kernel.distance(sa, sb)
        }
        if let d {
            lines.append("Distance \(Format.mm(d.distance))")
            let delta = d.b - d.a
            if d.distance > 1e-6 {
                lines.append("ΔX \(Format.number(abs(delta.x), digits: 2))  ΔY \(Format.number(abs(delta.y), digits: 2))  ΔZ \(Format.number(abs(delta.z), digits: 2))")
            }
        }
        var dirs: [V3] = []
        for p in [first, second] {
            if let f = face(p), f.planar { dirs.append(f.normal) } else if let e = edge(p), e.kind == 0 { dirs.append(e.tangent) }
        }
        if dirs.count == 2, simd_length(dirs[0]) > 0, simd_length(dirs[1]) > 0 {
            let c = abs(simd_dot(simd_normalize(dirs[0]), simd_normalize(dirs[1])))
            lines.append("Angle \(Format.degrees(acos(min(1, c))))")
        }
        return lines
    }
}


/// Which drawing sheet is open full screen.
struct DrawingTarget: Identifiable {
    let id: UUID
}

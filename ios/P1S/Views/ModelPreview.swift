import SwiftUI
import UIKit

/// Shapes read recently, so going back to a model opens at once. Four at
/// most and 64 MB, which a 4 GB iPad gives up without a fight.
final class ShapeCache: @unchecked Sendable {
    static let shared = ShapeCache()
    private final class Box { let shape: ModelShape; init(_ s: ModelShape) { shape = s } }
    private let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 4
        c.totalCostLimit = 64 << 20
        return c
    }()

    func shape(for key: String) -> ModelShape? { cache.object(forKey: key as NSString)?.shape }

    /// UI tests turn the cache off (-UITestNoCache) so every open reads the file.
    private let disabled = ProcessInfo.processInfo.arguments.contains("-UITestNoCache")

    func insert(_ shape: ModelShape, for key: String) {
        guard !disabled else { return }
        cache.setObject(Box(shape), forKey: key as NSString, cost: shape.positions.count + shape.indices.count)
    }

    func removeAll() { cache.removeAllObjects() }

    private init() {
        // NSCache also lets go under pressure, but only bit by bit; on a
        // memory warning the whole cache goes at once.
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: nil) { [cache] _ in cache.removeAllObjects() }
    }
}

/// The 3D preview with its controls: angle menu, reset, size and a
/// full-screen button. Falls back to the plate picture when the file has
/// no shape in it (a 3MF sliced with only G-code).
struct ModelPreview: View {
    enum Source {
        /// A model in the library.
        case library(id: String, plate: UInt32)
        /// A file that isn't saved yet, such as one picked in Print a file.
        case file(name: String, data: Data, plate: UInt32)

        /// A hash of the start and end of a file: cheap even for 100 MB, and
        /// enough to tell two files apart for the in-memory caches.
        private static func sample(_ data: Data) -> Int {
            var h = Hasher()
            h.combine(data.prefix(4096))
            h.combine(data.suffix(4096))
            return h.finalize()
        }

        var key: String {
            switch self {
            case .library(let id, let plate): "lib:\(id):\(plate)"
            // Name and size alone let two different downloads of "model.3mf"
            // share a cached shape, so a sample of the bytes goes in too.
            case .file(let name, let data, let plate): "file:\(name):\(data.count):\(Self.sample(data)):\(plate)"
            }
        }
    }

    let source: Source
    var name = ""
    var picture: UIImage?
    var height: CGFloat = 360
    /// False inside the full-screen view, which has its own close button.
    var allowsFullScreen = true
    /// Opens on this view instead of the one chosen in Settings, so full
    /// screen keeps what was showing.
    var initialMode: ViewerStartMode?
    /// The layer the printer is on, when this file is printing now.
    var liveLayer: UInt32?

    @Environment(LibraryModel.self) private var library
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PrefKey.viewerHintSeen) private var hintSeen = false
    @AppStorage(PrefKey.lowPowerEffects) private var lowPowerEffects = true
    @AppStorage(PrefKey.viewerStartMode) private var startMode = ViewerStartMode.model
    @State private var state: LoadState = .loading
    @State private var pathState: PathState = .idle
    @State private var hasPath = false
    @State private var mode = ViewerStartMode.model
    @State private var command = ViewerCommand()
    @State private var fullScreen = false
    @State private var showHint = false
    @State private var snapshotID = 0
    @State private var snapshot: Snapshot?
    /// The 3D view is made once the page has finished opening: the sheet
    /// slides up with the saved picture (or a quiet placeholder), and the
    /// GPU setup doesn't land in the middle of the slide.
    @State private var viewerReady = false

    struct Snapshot: Identifiable {
        let id = UUID()
        let image: UIImage
    }

    private enum LoadState {
        case loading
        case shape(ModelShape)
        case noShape
        case failed(String)
    }

    private enum PathState {
        case idle
        case loading
        case path(PrintPath)
        case none
        case failed(String)
    }

    private var lowPower: Bool { lowPowerEffects && PowerState.shared.lowPower }

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Color.primary.opacity(0.04), in: DS.tile)
            .clipShape(DS.tile)
            .task(id: source.key) {
                FrameWatch.mark("open", "sheet")
                await load()
            }
            .task {
                // About the length of a sheet's slide.
                try? await Task.sleep(for: .milliseconds(350))
                viewerReady = true
            }
            .onChange(of: mode) { _, new in
                if new == .layers { Task { await loadPath() } }
            }
            .sheet(item: $snapshot) { shot in
                SnapshotSheet(image: shot.image, name: name)
            }
            .fullScreenCover(isPresented: $fullScreen) {
                FullScreenPreview(source: source, name: name, picture: picture, mode: mode)
            }
    }

    @ViewBuilder private var content: some View {
        ZStack {
            if mode == .layers && hasPath {
                layers
            } else {
                model
            }
            VStack {
                HStack(alignment: .top, spacing: 8) {
                    if hasPath, hasShape {
                        modePicker
                    }
                    if showHint {
                        Label("Drag to turn · Pinch to zoom", systemImage: "hand.draw")
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, 12).frame(height: 32)
                            .glassSurface(in: Capsule())
                            .transition(.opacity)
                    }
                    Spacer()
                    if showsViewer {
                        controls
                    }
                }
                Spacer()
            }
            .padding(12)
        }
    }

    private var hasShape: Bool {
        if case .shape = state { return true }
        return false
    }

    /// Whether a 3D view (model or layers) is on screen, so the camera
    /// controls apply.
    private var showsViewer: Bool {
        if mode == .layers && hasPath {
            if case .path = pathState { return true }
            return false
        }
        return hasShape && viewerReady
    }

    @ViewBuilder private var model: some View {
        switch state {
        case .loading:
            loading("Reading the model")
                .accessibilityIdentifier("preview.loading")
        case .shape where !viewerReady:
            placeholder
                .accessibilityIdentifier("preview.loading")
        case .shape(let shape):
            ZStack {
                ModelViewer(shape: shape, color: Self.color(shape, scheme: colorScheme), command: command,
                            lowPower: lowPower, snapshotID: snapshotID) { snapshot = Snapshot(image: $0) }
                    .id(source.key)
                    .accessibilityLabel("3D preview of \(name.isEmpty ? "the model" : name)")
                    .accessibilityValue(Self.sizeText(shape))
                    .accessibilityHint("Drag to turn, pinch to zoom, double-tap to reset.")
                overlay(shape)
            }
            .accessibilityIdentifier("preview.ready")
        case .noShape:
            fallback(message: "This file holds only the print instructions, so there's no 3D shape to show.")
        case .failed(let message):
            fallback(message: message)
        }
    }

    @ViewBuilder private var layers: some View {
        switch pathState {
        case .idle, .loading:
            loading("Reading the print path")
        case .path(let path):
            LayerPreview(path: path, name: name, command: command, lowPower: lowPower, roomy: height >= 480,
                         liveLayer: liveLayer, snapshotID: snapshotID) { snapshot = Snapshot(image: $0) }
                .id(source.key)
        case .none:
            fallback(message: "This plate isn't sliced, so there's no print path to show.")
        case .failed(let message):
            fallback(message: message)
        }
    }

    /// What shows while the page opens: the saved picture of the model if
    /// there is one, so the page is never blank.
    @ViewBuilder private var placeholder: some View {
        if let picture {
            Image(uiImage: picture).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(24)
                .transition(.opacity)
        } else {
            Color.clear
        }
    }

    private func loading(_ text: String) -> some View {
        VStack(spacing: 10) {
            ProgressView()
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
    }

    /// Model or layers: the system segmented control, as Finder and Files use
    /// for view modes, rather than a hand-made capsule switch.
    private var modePicker: some View {
        Picker("Show", selection: Binding(
            get: { mode },
            set: { new in withAnimation(.dsSpring) { mode = new } }
        )) {
            ForEach(ViewerStartMode.allCases) { m in
                Text(m == .model ? "Model" : "Layers").tag(m)
            }
        }
        .pickerStyle(.segmented)
        .frame(width: 200)
        .padding(4)
        .glassSurface(in: Capsule())
    }

    private func overlay(_ shape: ModelShape) -> some View {
        VStack {
            Spacer()
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.sizeText(shape))
                        .font(.footnote.monospacedDigit().weight(.medium))
                    if shape.sourceTriangles > UInt64(shape.triangleCount) {
                        Text("Simplified to \(Self.count(UInt64(shape.triangleCount))) of \(Self.count(shape.sourceTriangles)) triangles")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .glassSurface(in: DS.inner)
                Spacer()
                if !shape.fitsBuildVolume {
                    Label("Bigger than the 256 mm build volume", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.statusOrange)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .glassSurface(in: DS.inner)
                }
            }
        }
        .padding(12)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            // Reset lives in this menu with the angles, rather than as a
            // bare arrow icon that didn't say what it reset.
            Menu {
                Button("Reset view", systemImage: "arrow.counterclockwise") {
                    command = ViewerCommand(angle: .standard, id: command.id + 1)
                }
                Divider()
                ForEach(ViewerAngle.allCases) { angle in
                    Button(angle.title, systemImage: angle.symbol) {
                        command = ViewerCommand(angle: angle, id: command.id + 1)
                    }
                }
            } label: {
                Image(systemName: "rotate.3d").frame(width: 44, height: 44)
            }
            .accessibilityLabel("View from")
            Button { snapshotID += 1 } label: {
                Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Share a picture of this view")
            if allowsFullScreen {
                Button { fullScreen = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Full screen")
            }
        }
        .font(.body.weight(.medium))
        .foregroundStyle(.primary)
        .glassSurface(in: Capsule())
    }

    @ViewBuilder private func fallback(message: String) -> some View {
        VStack(spacing: 12) {
            if let picture {
                Image(uiImage: picture).resizable().scaledToFit().frame(maxHeight: height - 80)
            } else {
                Image(systemName: "cube.transparent").font(.system(size: 44)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("preview.message")
    }

    // MARK: Loading

    @MainActor private func load() async {
        let key = source.key
        pathState = .idle
        let source = source
        let lib = library.printLibrary
        // Whether the file has a print path and its 3D shape are read at the
        // same time, off the main thread: the shape no longer waits for the
        // first read to finish.
        let cached = ShapeCache.shared.shape(for: key)
        let pathTask = Task.detached(priority: .userInitiated) { () -> Bool in
            switch source {
            case .library(let id, let plate): return lib?.hasPrintPath(id: id, plate: plate) ?? false
            case .file(let name, let data, let plate): return modelHasPrintPath(fileName: name, bytes: data, plate: plate)
            }
        }
        let loadStart = CACurrentMediaTime()
        let shapeTask: Task<Result<ModelShape?, Error>, Never>? = cached != nil ? nil : Task.detached(priority: .userInitiated) {
            Result {
                switch source {
                case .library(let id, let plate): return try lib?.shape(id: id, plate: plate)
                case .file(let name, let data, let plate): return try modelShape(fileName: name, bytes: data, plate: plate)
                }
            }
        }
        if cached == nil {
            state = .loading
            Diagnostics.shared.note("Preview: reading shape for \(Self.describeKey(key))")
        }
        hasPath = await pathTask.value
        guard !Task.isCancelled else { shapeTask?.cancel(); return }
        mode = hasPath ? (initialMode ?? startMode) : .model
        if mode == .layers { Task { await loadPath() } }

        if let hit = cached {
            state = .shape(hit)
            FrameWatch.mark("open", "loaded")
            startHint()
            return
        }
        guard let shapeTask else { return }
        let result = await shapeTask.value
        Perf.shared.add("preview.read", (CACurrentMediaTime() - loadStart) * 1000)
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let shape?):
            Diagnostics.shared.note("Preview: shape ready, \(shape.triangleCount) triangles, \(shape.vertexCount) corners")
            ShapeCache.shared.insert(shape, for: key)
            state = .shape(shape)
            FrameWatch.mark("open", "loaded")
            startHint()
        case .success(nil):
            Diagnostics.shared.note("Preview: no shape in the file")
            state = .noShape
            // Only print instructions: the print path is the only view.
            if hasPath { mode = .layers }
        case .failure(let error):
            Diagnostics.shared.note("Preview: shape failed, \(describe(error))")
            state = .failed("Couldn't read the model's shape. \(describe(error))")
        }
    }

    /// A key for the log without the file's contents.
    static func describeKey(_ key: String) -> String { String(key.prefix(80)) }

    @MainActor private func loadPath() async {
        switch pathState {
        case .idle, .failed: break
        default: return
        }
        let key = source.key
        if let hit = PathCache.shared.path(for: key) {
            pathState = .path(hit)
            return
        }
        pathState = .loading
        Diagnostics.shared.note("Preview: reading print path for \(Self.describeKey(key))")
        let source = source
        let lib = library.printLibrary
        let result = await Task.detached(priority: .userInitiated) { () -> Result<PrintPath?, Error> in
            Result {
                switch source {
                case .library(let id, let plate): return try lib?.printPath(id: id, plate: plate)
                case .file(let name, let data, let plate): return try modelPrintPath(fileName: name, bytes: data, plate: plate)
                }
            }
        }.value
        guard key == self.source.key else { return }
        switch result {
        case .success(let path?):
            PathCache.shared.insert(path, for: key)
            pathState = .path(path)
            startHint()
        case .success(nil):
            pathState = .none
        case .failure(let error):
            pathState = .failed("Couldn't read the print path. \(describe(error))")
        }
    }

    /// The gesture hint, the first few times only.
    @MainActor private func startHint() {
        guard !hintSeen else { return }
        withAnimation(.dsSpring) { showHint = true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.dsSpring) { showHint = false }
            hintSeen = true
        }
    }

    // MARK: Formatting

    static func sizeText(_ s: ModelShape) -> String {
        func f(_ v: Float) -> String { v < 10 ? String(format: "%.1f", v) : String(format: "%.0f", v) }
        return "\(f(s.widthMm)) × \(f(s.depthMm)) × \(f(s.heightMm)) mm"
    }

    static func count(_ n: UInt64) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000)
            : n >= 10_000 ? "\(n / 1000)k" : "\(n)"
    }

    /// The filament colour when the file says it, lifted a little when it's
    /// too dark to see shading on; otherwise a neutral grey.
    static func color(_ s: ModelShape, scheme: ColorScheme) -> UIColor {
        let grey = UIColor(white: scheme == .dark ? 0.72 : 0.78, alpha: 1)
        switch SettingsRegistry.string(SettingKey.modelColor) {
        case "grey": return grey
        case "accent":
            let raw = UserDefaults.standard.string(forKey: PrefKey.accent) ?? ""
            return UIColor((AccentChoice(rawValue: raw) ?? .blue).color)
        default: break
        }
        // RRGGBB; an RRGGBBAA colour from a slicer keeps its first six digits.
        guard let hex = s.colorHex?.prefix(6), hex.count == 6, let v = UInt32(hex, radix: 16) else {
            return UIColor(white: scheme == .dark ? 0.72 : 0.78, alpha: 1)
        }
        var r = CGFloat((v >> 16) & 0xFF) / 255, g = CGFloat((v >> 8) & 0xFF) / 255, b = CGFloat(v & 0xFF) / 255
        let floor: CGFloat = 0.16
        r = floor + r * (1 - floor); g = floor + g * (1 - floor); b = floor + b * (1 - floor)
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }
}

/// The preview filling the screen, for a close look before printing.
private struct FullScreenPreview: View {
    let source: ModelPreview.Source
    let name: String
    let picture: UIImage?
    let mode: ViewerStartMode
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ModelPreview(source: source, name: name, picture: picture,
                             height: geo.size.height, allowsFullScreen: false, initialMode: mode)
            }
            .padding()
            .screenBackground()
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

/// A picture of the 3D view, ready to share or save.
private struct SnapshotSheet: View {
    let image: UIImage
    let name: String
    @Environment(\.dismiss) private var dismiss

    private var title: String { name.isEmpty ? "3D preview" : name }

    var body: some View {
        NavigationStack {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(DS.tile)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .screenBackground()
                .navigationTitle("Picture")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: Image(uiImage: image), preview: SharePreview(title, image: Image(uiImage: image)))
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

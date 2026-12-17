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

    func insert(_ shape: ModelShape, for key: String) {
        cache.setObject(Box(shape), forKey: key as NSString, cost: shape.positions.count + shape.indices.count)
    }

    func removeAll() { cache.removeAllObjects() }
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

        var key: String {
            switch self {
            case .library(let id, let plate): "lib:\(id):\(plate)"
            case .file(let name, let data, let plate): "file:\(name):\(data.count):\(plate)"
            }
        }
    }

    let source: Source
    var name = ""
    var picture: UIImage?
    var height: CGFloat = 360
    /// False inside the full-screen view, which has its own close button.
    var allowsFullScreen = true

    @Environment(LibraryModel.self) private var library
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PrefKey.viewerHintSeen) private var hintSeen = false
    @AppStorage(PrefKey.lowPowerEffects) private var lowPowerEffects = true
    @State private var state: LoadState = .loading
    @State private var command = ViewerCommand()
    @State private var fullScreen = false
    @State private var showHint = false

    private enum LoadState {
        case loading
        case shape(ModelShape)
        case noShape
        case failed(String)
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Color.primary.opacity(0.04), in: DS.tile)
            .clipShape(DS.tile)
            .task(id: source.key) { await load() }
            .fullScreenCover(isPresented: $fullScreen) {
                FullScreenPreview(source: source, name: name, picture: picture)
            }
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .loading:
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading the model").font(.footnote).foregroundStyle(.secondary)
            }
        case .shape(let shape):
            ZStack {
                ModelViewer(shape: shape, color: Self.color(shape, scheme: colorScheme), command: command,
                            lowPower: lowPowerEffects && PowerState.shared.lowPower)
                    .accessibilityLabel("3D preview of \(name.isEmpty ? "the model" : name)")
                    .accessibilityValue(Self.sizeText(shape))
                    .accessibilityHint("Drag to turn, pinch to zoom, double-tap to reset.")
                overlay(shape)
            }
        case .noShape:
            fallback(message: "This file holds only the print instructions, so there's no 3D shape to show.")
        case .failed(let message):
            fallback(message: message)
        }
    }

    private func overlay(_ shape: ModelShape) -> some View {
        VStack {
            HStack(alignment: .top) {
                if showHint {
                    Label("Drag to turn · Pinch to zoom", systemImage: "hand.draw")
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 12).frame(height: 32)
                        .glassSurface(in: Capsule())
                        .transition(.opacity)
                }
                Spacer()
                controls
            }
            Spacer()
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.sizeText(shape))
                        .font(.footnote.monospacedDigit().weight(.medium))
                    if shape.sourceTriangles > UInt64(shape.triangleCount) {
                        Text("Simplified to \(Self.count(UInt64(shape.triangleCount))) of \(Self.count(shape.sourceTriangles)) triangles")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .glassSurface(in: DS.inner)
                Spacer()
                if !shape.fitsBuildVolume {
                    Label("Bigger than the 256 mm build volume", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .glassSurface(in: DS.inner)
                }
            }
        }
        .padding(12)
    }

    private var controls: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(ViewerAngle.allCases) { angle in
                    Button(angle.title, systemImage: angle.symbol) {
                        command = ViewerCommand(angle: angle, id: command.id + 1)
                    }
                }
            } label: {
                Image(systemName: "rotate.3d").frame(width: 44, height: 44)
            }
            .accessibilityLabel("View from")
            Button {
                command = ViewerCommand(angle: .standard, id: command.id + 1)
            } label: {
                Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Reset view")
            if allowsFullScreen {
                Button { fullScreen = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Full screen")
            }
        }
        .font(.body.weight(.medium))
        .foregroundStyle(.primary)
        .glassSurface(in: Capsule(), interactive: true)
    }

    @ViewBuilder private func fallback(message: String) -> some View {
        VStack(spacing: 12) {
            if let picture {
                Image(uiImage: picture).resizable().scaledToFit().frame(maxHeight: height - 80)
            } else {
                Image(systemName: "cube.transparent").font(.system(size: 44)).foregroundStyle(.secondary)
            }
            Text(message).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding()
    }

    // MARK: Loading

    @MainActor private func load() async {
        let key = source.key
        if let hit = ShapeCache.shared.shape(for: key) {
            state = .shape(hit)
            startHint()
            return
        }
        state = .loading
        let source = source
        let lib = library.printLibrary
        // Big files take a moment to read; keep it off the main thread.
        let result = await Task.detached(priority: .userInitiated) { () -> Result<ModelShape?, Error> in
            Result {
                switch source {
                case .library(let id, let plate): return try lib?.shape(id: id, plate: plate)
                case .file(let name, let data, let plate): return try modelShape(fileName: name, bytes: data, plate: plate)
                }
            }
        }.value
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let shape?):
            ShapeCache.shared.insert(shape, for: key)
            state = .shape(shape)
            startHint()
        case .success(nil):
            state = .noShape
        case .failure(let error):
            state = .failed("Couldn't read the model's shape. \(describe(error))")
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
        guard let hex = s.colorHex, let v = UInt32(hex, radix: 16) else {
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                ModelPreview(source: source, name: name, picture: picture,
                             height: geo.size.height, allowsFullScreen: false)
            }
            .padding()
            .screenBackground()
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

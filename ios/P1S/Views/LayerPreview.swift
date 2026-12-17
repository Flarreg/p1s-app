import SwiftUI
import UIKit

/// Print paths read recently. Two at most and 96 MB: a big print's buffers
/// are about 20 MB, and a 4 GB iPad needs the rest.
final class PathCache: @unchecked Sendable {
    static let shared = PathCache()
    private final class Box { let path: PrintPath; init(_ p: PrintPath) { path = p } }
    private let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 2
        c.totalCostLimit = 96 << 20
        return c
    }()

    func path(for key: String) -> PrintPath? { cache.object(forKey: key as NSString)?.path }

    func insert(_ path: PrintPath, for key: String) {
        let cost = path.positions.count + path.indices.count + path.featureColors.count + path.filamentColors.count
        cache.setObject(Box(path), forKey: key as NSString, cost: cost)
    }

    func removeAll() { cache.removeAllObjects() }
}

/// The layer view with its controls: play, a layer slider, a slider
/// through the current layer, and a colour key. Sits inside
/// `ModelPreview`, which owns the camera controls.
struct LayerPreview: View {
    let path: PrintPath
    let name: String
    let command: ViewerCommand
    let lowPower: Bool
    /// Room for the colour key beside the path.
    let roomy: Bool
    /// The layer the printer reports while this file prints. The view
    /// follows it until the person moves the slider.
    var liveLayer: UInt32? = nil
    var snapshotID = 0
    var onSnapshot: ((UIImage) -> Void)?

    @AppStorage(PrefKey.pathColoring) private var coloring = PathColoring.features
    @AppStorage(PrefKey.pathSingleLayer) private var singleLayer = false
    @AppStorage(PrefKey.pathSpeed) private var speed = PathPlaySpeed.normal
    @State private var cursor: PathCursor
    @State private var playing = false
    @State private var showKey: Bool
    @State private var following = true
    @State private var timelineWidth: CGFloat = 300

    init(path: PrintPath, name: String, command: ViewerCommand, lowPower: Bool, roomy: Bool, liveLayer: UInt32? = nil,
         snapshotID: Int = 0, onSnapshot: ((UIImage) -> Void)? = nil) {
        self.snapshotID = snapshotID
        self.onSnapshot = onSnapshot
        self.path = path
        self.name = name
        self.command = command
        self.lowPower = lowPower
        self.roomy = roomy
        self.liveLayer = liveLayer
        _cursor = State(initialValue: PathCursor(layer: max(path.layers.count - 1, 0), progress: 1))
        _showKey = State(initialValue: roomy)
    }

    private var lastLayer: Int { max(path.layers.count - 1, 0) }

    var body: some View {
        ZStack {
            PrintPathViewer(path: path, coloring: coloring, cursor: cursor, singleLayer: singleLayer,
                            command: command, lowPower: lowPower, snapshotID: snapshotID, onSnapshot: onSnapshot)
                .accessibilityLabel("Print path of \(name.isEmpty ? "the model" : name)")
                .accessibilityValue(layerText)
                .accessibilityHint("Drag to turn, pinch to zoom. Use the layer slider to move through the print.")
            VStack(alignment: .leading, spacing: 8) {
                Spacer(minLength: 56)
                if showKey {
                    key
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                Spacer(minLength: 0)
                bar
            }
            .padding(12)
        }
        .task(id: playing) { await play() }
        .onChange(of: liveLayer, initial: true) { _, _ in follow() }
        .onDisappear { playing = false }
        .dsHaptic(.selection, trigger: cursor.layer) { _, _ in !playing }
    }

    // MARK: Bottom bar

    private var bar: some View {
        VStack(spacing: 6) {
            if roomy, path.layers.count > 1, (path.layers.last?.endSeconds ?? 0) > 0 {
                timeline
            }
            HStack(spacing: 6) {
                Button {
                    playing.toggle()
                } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 44, height: 44)
                }
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityLabel(playing ? "Pause" : "Play through the layers")
                Button { step(-1) } label: {
                    Image(systemName: "chevron.left").frame(width: 36, height: 44)
                }
                .disabled(cursor.layer == 0)
                .keyboardShortcut(.downArrow, modifiers: [])
                .accessibilityLabel("Previous layer")
                Slider(value: layerBinding, in: 0...Double(max(lastLayer, 1)), step: 1)
                    .disabled(lastLayer == 0)
                    .accessibilityLabel("Layer")
                    .accessibilityValue(layerText)
                Button { step(1) } label: {
                    Image(systemName: "chevron.right").frame(width: 36, height: 44)
                }
                .disabled(cursor.layer >= lastLayer)
                .keyboardShortcut(.upArrow, modifiers: [])
                .accessibilityLabel("Next layer")
                Button {
                    withAnimation(.dsSpring) { showKey.toggle() }
                } label: {
                    Image(systemName: showKey ? "list.bullet.circle.fill" : "list.bullet.circle")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(showKey ? "Hide the colour key" : "Show the colour key")
            }
            .font(.body.weight(.medium))
            HStack(spacing: 10) {
                if liveLayer != nil {
                    Button {
                        following = true
                        follow()
                    } label: {
                        Label("Live", systemImage: following ? "dot.radiowaves.left.and.right" : "arrow.uturn.forward")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 28)
                            .background(Capsule().fill((following ? Color.red : Color.accentColor).opacity(0.18)))
                            .foregroundStyle(following ? Color.red : Color.accentColor)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(following ? "Following the print" : "Go back to the layer printing now")
                }
                Text(layerText)
                    .font(.footnote.monospacedDigit().weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Slider(value: progressBinding, in: 0...1)
                    .frame(maxWidth: roomy ? 260 : 150)
                    .accessibilityLabel("Progress through this layer")
                    .accessibilityValue("\(Int(cursor.progress * 100)) percent")
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 4)
        }
        .padding(.horizontal, 6)
        .padding(.top, 2)
        .foregroundStyle(.primary)
        .glassSurface(in: DS.tile, interactive: true)
    }

    /// How long each stretch of layers takes, as bars: tall bars are slow
    /// layers (big areas, supports, ironing). Drawn up to the current layer
    /// in the accent colour. Drag along it to jump.
    private var timeline: some View {
        let bars = Self.layerTimes(path, buckets: 160)
        let current = path.layers.isEmpty ? 0 : Double(cursor.layer) / Double(max(lastLayer, 1))
        return Canvas { ctx, size in
            guard let peak = bars.max(), peak > 0 else { return }
            let w = size.width / CGFloat(bars.count)
            for (i, v) in bars.enumerated() {
                let h = max(2, size.height * CGFloat(v / peak))
                let rect = CGRect(x: CGFloat(i) * w, y: size.height - h, width: max(w - 1, 1), height: h)
                let done = (Double(i) + 0.5) / Double(bars.count) <= current
                ctx.fill(Path(rect), with: .color(done ? Color.accentColor : Color.primary.opacity(0.22)))
            }
        }
        .frame(height: 22)
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            // The bars sit inside 14 pt of padding on each side.
            let f = min(max(Double((g.location.x - 14) / max(timelineWidth - 28, 1)), 0), 1)
            playing = false
            following = false
            cursor = PathCursor(layer: Int((f * Double(lastLayer)).rounded()), progress: 1)
        })
        .background(GeometryReader { geo in
            Color.clear.onAppear { timelineWidth = geo.size.width }
                .onChange(of: geo.size.width) { _, w in timelineWidth = w }
        })
        .accessibilityHidden(true)
    }

    /// Seconds spent in each of `buckets` equal runs of layers.
    static func layerTimes(_ path: PrintPath, buckets: Int) -> [Double] {
        let n = path.layers.count
        guard n > 0 else { return [] }
        let count = min(buckets, n)
        var out = [Double](repeating: 0, count: count)
        var previous: Float = 0
        for (i, layer) in path.layers.enumerated() {
            out[i * count / n] += Double(max(layer.endSeconds - previous, 0))
            previous = layer.endSeconds
        }
        return out
    }

    private var layerBinding: Binding<Double> {
        Binding(
            get: { Double(cursor.layer) },
            set: { v in
                playing = false
                following = false
                cursor = PathCursor(layer: min(max(Int(v.rounded()), 0), lastLayer), progress: 1)
            })
    }

    private var progressBinding: Binding<Double> {
        Binding(
            get: { cursor.progress },
            set: { v in
                playing = false
                following = false
                cursor.progress = v
            })
    }

    private func step(_ by: Int) {
        playing = false
        following = false
        cursor = PathCursor(layer: min(max(cursor.layer + by, 0), lastLayer), progress: 1)
    }

    /// Jump to the layer the printer is on: everything below it done, and
    /// that layer drawn half way, since the printer doesn't say how far in.
    private func follow() {
        guard following, let live = liveLayer, !path.layers.isEmpty else { return }
        let index = path.layers.lastIndex { $0.number <= live } ?? 0
        let printing = path.layers[index].number == live
        cursor = PathCursor(layer: index, progress: printing ? 0.5 : 1)
    }

    @MainActor private func play() async {
        guard playing, lastLayer > 0 else {
            playing = false
            return
        }
        following = false
        if cursor.layer >= lastLayer { cursor = PathCursor(layer: 0, progress: 1) }
        let pause = 1.0 / Double(speed.rawValue)
        while playing, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(pause))
            guard playing, !Task.isCancelled else { return }
            if cursor.layer >= lastLayer {
                playing = false
                return
            }
            cursor = PathCursor(layer: cursor.layer + 1, progress: 1)
        }
    }

    private var layerText: String {
        guard !path.layers.isEmpty else { return "No layers" }
        let layer = path.layers[min(cursor.layer, lastLayer)]
        let last = path.layers[lastLayer]
        var text = "Layer \(layer.number) of \(last.number) · \(String(format: "%.2f", layer.zMm)) mm"
        if last.endSeconds > 0 {
            text += " · \(Self.time(layer.endSeconds)) of \(Self.time(last.endSeconds))"
        }
        return text
    }

    static func time(_ seconds: Float) -> String {
        let minutes = Int((seconds / 60).rounded())
        if minutes < 1 { return "under 1 min" }
        return Format.duration(minutes: UInt32(minutes))
    }

    // MARK: Colour key

    private var key: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Colour by", selection: $coloring) {
                ForEach(PathColoring.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 220)

            let items = coloring == .features ? path.features : path.filaments
            let total = max(Double(path.segmentCount), 1)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items, id: \.name) { item in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Self.color(item.colorHex))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                        Text(item.name).font(.footnote)
                        Spacer(minLength: 8)
                        Text(Self.share(Double(item.segments) / total))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(width: 220)

            Toggle("Only this layer", isOn: $singleLayer)
                .font(.footnote)
                .frame(width: 220)

            if let note = simplifiedNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 220, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .glassSurface(in: DS.tile)
    }

    private var simplifiedNote: String? {
        var parts: [String] = []
        parts.append("\(String(format: "%.1f", path.filamentMm / 1000)) m of filament.")
        if path.sourceSegments > UInt64(path.segmentCount) {
            parts.append("Drawn with \(ModelPreview.count(UInt64(path.segmentCount))) of \(ModelPreview.count(path.sourceSegments)) lines; no line moved more than \(String(format: "%.2f", path.toleranceMm)) mm.")
        }
        if path.layerStep > 1 {
            parts.append("A very long print, so every \(Self.ordinal(Int(path.layerStep))) layer is drawn.")
        }
        return parts.joined(separator: " ")
    }

    static func share(_ f: Double) -> String {
        f >= 0.995 ? "100%" : f < 0.01 ? "<1%" : "\(Int((f * 100).rounded()))%"
    }

    static func ordinal(_ n: Int) -> String {
        switch n {
        case 2: "second"
        case 3: "third"
        default: "\(n)th"
        }
    }

    static func color(_ hex: String) -> Color {
        guard let v = UInt32(hex, radix: 16) else { return .gray }
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }
}

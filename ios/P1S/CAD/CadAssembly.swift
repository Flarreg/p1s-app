import SwiftUI
import simd

// Assemblies: joints that place one body against another, joint driving and
// an interference check. A joint is a history feature, so later features see
// the body where the joint put it, and joints placed in order solve as a tree.

enum JointKind: String, Codable, CaseIterable, Identifiable {
    case rigid, revolute, slider, cylindrical, planar, ball
    var id: String { rawValue }

    var title: String {
        switch self {
        case .rigid: "Rigid"
        case .revolute: "Revolute"
        case .slider: "Slider"
        case .cylindrical: "Cylindrical"
        case .planar: "Planar"
        case .ball: "Ball"
        }
    }

    var symbol: String {
        switch self {
        case .rigid: "lock"
        case .revolute: "arrow.clockwise"
        case .slider: "arrow.left.and.right"
        case .cylindrical: "cylinder"
        case .planar: "square.on.square.dashed"
        case .ball: "circle.dotted"
        }
    }

    /// The number this joint is usually driven by: an angle or a distance.
    var drivesAngle: Bool { self == .revolute || self == .cylindrical || self == .ball }
    var drivesDistance: Bool { self == .slider || self == .cylindrical || self == .planar }
}

enum JointAxis: String, Codable, CaseIterable, Identifiable {
    case x, y, z
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
}

/// Where a joint attaches on a body: a flat or round face, or a straight or
/// round edge.
struct JointOrigin: Codable, Equatable {
    var face: FaceRef?
    var edge: EdgeRef?
    var isSet: Bool { face != nil || edge != nil }
}

struct JointFeature: Codable, Equatable {
    var kind: JointKind = .rigid
    /// On the body that moves.
    var moving = JointOrigin()
    /// On the body it attaches to.
    var fixed = JointOrigin()
    /// The fixed origin's axis the joint turns about or slides along.
    var axis: JointAxis = .z
    /// Degrees about `axis` (rigid, revolute, cylindrical, planar; yaw for ball).
    var angle: Double = 0
    /// Ball joint pitch and roll, in degrees.
    var pitch: Double = 0
    var roll: Double = 0
    /// Millimetres along `axis` (slider, cylindrical), or across the plane (planar, X).
    var distance: Double = 0
    /// Planar joints: millimetres across the plane along Y.
    var distance2: Double = 0
    /// A gap along the fixed origin's normal, for every kind.
    var offset: Double = 0
    /// Faces touch by default (normals opposite); flip lines them up instead.
    var flip = false
    /// Limits for the driven value (degrees or millimetres), used when animating.
    var minimum: Double?
    var maximum: Double?
}

// MARK: - Solving

private func perpendicular(_ x: V3, to n: V3) -> V3 {
    let p = x - n * simd_dot(x, n)
    if simd_length(p) > 1e-6 { return simd_normalize(p) }
    let seed = abs(n.z) < 0.9 ? V3(0, 0, 1) : V3(1, 0, 0)
    return simd_normalize(simd_cross(seed, n))
}

private func basis(_ f: CadFrame) -> simd_double3x3 {
    simd_double3x3(columns: (f.x, f.y, f.normal))
}

/// A row-major 3×4 matrix that carries frame `a` onto frame `b`.
func frameTransform(from a: CadFrame, to b: CadFrame) -> [Double] {
    let r = basis(b) * basis(a).transpose
    let t = b.origin - r * a.origin
    // simd matrices index [column][row].
    return [r[0][0], r[1][0], r[2][0], t.x,
            r[0][1], r[1][1], r[2][1], t.y,
            r[0][2], r[1][2], r[2][2], t.z]
}

private func axisRotation(_ axis: JointAxis, _ degrees: Double) -> simd_double3x3 {
    let v: V3 = axis == .x ? V3(1, 0, 0) : axis == .y ? V3(0, 1, 0) : V3(0, 0, 1)
    return simd_double3x3(simd_quatd(angle: degrees * .pi / 180, axis: v))
}

private func axisVector(_ axis: JointAxis) -> V3 {
    axis == .x ? V3(1, 0, 0) : axis == .y ? V3(0, 1, 0) : V3(0, 0, 1)
}

extension JointFeature {
    /// The joint's motion in the fixed origin's own axes.
    var localMotion: (rotation: simd_double3x3, translation: V3) {
        var r = matrix_identity_double3x3
        var t = V3(0, 0, offset)
        switch kind {
        case .rigid, .revolute:
            r = axisRotation(axis, angle)
        case .slider:
            t += axisVector(axis) * distance
        case .cylindrical:
            r = axisRotation(axis, angle)
            t += axisVector(axis) * distance
        case .planar:
            r = axisRotation(.z, angle)
            t += V3(distance, distance2, 0)
        case .ball:
            r = axisRotation(.z, angle) * axisRotation(.y, pitch) * axisRotation(.x, roll)
        }
        return (r, t)
    }

    /// Where the moving origin has to end up, given the fixed origin.
    func target(_ fixed: CadFrame) -> CadFrame {
        let (r, t) = localMotion
        let b = basis(fixed) * r
        let origin = fixed.origin + basis(fixed) * t
        let x = b.columns.0, n = b.columns.2
        return CadFrame(origin: origin, x: x, normal: flip ? n : -n)
    }
}

extension CadBuilder {
    /// The body a joint origin sits on and the frame it stands for.
    func jointFrame(_ o: JointOrigin, _ s: BuildState) throws -> (body: Int, frame: CadFrame) {
        if let fr = o.face {
            guard let (b, face) = resolveFace(fr, s), let info = Kernel.faceInfo(s.bodies[b].shape, face) else {
                throw CadError(message: "A joint's face is gone")
            }
            if info.planar {
                let n = simd_normalize(info.normal)
                return (b, CadFrame(origin: info.centroid, x: perpendicular(info.frame.x, to: n), normal: n))
            }
            if info.cylindrical {
                let n = simd_normalize(info.axisDir)
                let origin = info.axisOrigin + n * simd_dot(info.centroid - info.axisOrigin, n)
                return (b, CadFrame(origin: origin, x: perpendicular(V3(1, 0, 0), to: n), normal: n))
            }
            throw CadError(message: "Joints need a flat or round face")
        }
        if let er = o.edge {
            guard let (b, edge) = resolveEdge(er, s), let info = Kernel.edgeInfo(s.bodies[b].shape, edge) else {
                throw CadError(message: "A joint's edge is gone")
            }
            switch info.kind {
            case 1:
                let n = simd_normalize(info.axis)
                return (b, CadFrame(origin: info.center, x: perpendicular(info.start - info.center, to: n), normal: n))
            case 0:
                let n = simd_normalize(info.tangent)
                return (b, CadFrame(origin: info.mid, x: perpendicular(V3(0, 0, 1), to: n), normal: n))
            default:
                throw CadError(message: "Joints need a straight or round edge")
            }
        }
        throw CadError(message: "Pick where the joint goes on both bodies")
    }

    func applyJoint(_ j: JointFeature, _ s: inout BuildState) throws {
        let (mb, mf) = try jointFrame(j.moving, s)
        let (fb, ff) = try jointFrame(j.fixed, s)
        guard mb != fb else { throw CadError(message: "Both ends of the joint are on the same body") }
        let m = frameTransform(from: mf, to: j.target(ff))
        s.bodies[mb].shape = try Kernel.transform(s.bodies[mb].shape, m)
    }
}

// MARK: - Interference

struct Interference: Identifiable, Equatable {
    var a: Int
    var b: Int
    var volume: Double
    var id: String { "\(a)-\(b)" }
}

extension CadStore {
    /// Every pair of visible bodies that overlap, with the shared volume.
    func interference() async -> [Interference] {
        let shown = scene.bodies.filter { !$0.hidden }
        let items = shown.map { ($0.id, $0.shape, $0.properties) }
        return (try? await Kernel.run { () -> [Interference] in
            var out: [Interference] = []
            for i in items.indices {
                for k in items.indices where k > i {
                    // Skip pairs whose boxes don't touch.
                    if let p = items[i].2, let q = items[k].2,
                       p.max.x < q.min.x || q.max.x < p.min.x || p.max.y < q.min.y || q.max.y < p.min.y
                        || p.max.z < q.min.z || q.max.z < p.min.z { continue }
                    guard let common = try? Kernel.boolean(items[i].1, items[k].1, .common),
                          let v = Kernel.properties(common)?.volume, v > 1e-6 else { continue }
                    out.append(Interference(a: items[i].0, b: items[k].0, volume: v))
                }
            }
            return out.sorted { $0.volume > $1.volume }
        }) ?? []
    }

    /// Changes the driven value of the joint being edited, for the drive slider.
    func driveJoint(_ value: Double) {
        updateEdit { f in
            guard case .joint(var j) = f.kind else { return }
            if j.kind.drivesAngle { j.angle = value } else { j.distance = value }
            f.kind = .joint(j)
            f.expressions?.removeValue(forKey: j.kind.drivesAngle ? "°angle" : "distance")
        }
    }
}

/// The overlap report, shown from the Inspect menu.
struct InterferenceSheet: View {
    let store: CadStore
    @Environment(\.dismiss) private var dismiss
    @State private var results: [Interference]?

    var body: some View {
        NavigationStack {
            Group {
                if let results {
                    if results.isEmpty {
                        ContentUnavailableView("No overlaps", systemImage: "checkmark.circle",
                                               description: Text("None of the visible bodies run into each other."))
                    } else {
                        List(results) { r in
                            Button {
                                store.selection = [.body(r.a), .body(r.b)]
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(name(r.a)) and \(name(r.b))").foregroundStyle(Color.primary)
                                        Text("Overlap \(Format.number(r.volume)) mm³").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                                    }
                                    Spacer()
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusOrange)
                                }
                            }
                        }
                    }
                } else {
                    ProgressView("Checking every pair of bodies…")
                }
            }
            .navigationTitle("Interference")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task { results = await store.interference() }
    }

    private func name(_ i: Int) -> String {
        store.scene.bodies.indices.contains(i) ? store.scene.bodies[i].name : "Body \(i + 1)"
    }
}

/// A slider that drives a joint, with a button that sweeps it through its range.
struct JointDriveRow: View {
    let store: CadStore
    let value: Double
    let range: ClosedRange<Double>
    let unit: String
    @State private var playing: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 12) {
            Button {
                if let task = playing { task.cancel(); playing = nil } else { play() }
            } label: {
                Image(systemName: playing == nil ? "play.fill" : "pause.fill")
                    .frame(width: 24)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(playing == nil ? "Animate the joint" : "Stop")
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) },
                                  set: { store.driveJoint(($0 * 10).rounded() / 10) }),
                   in: range)
        }
        .onDisappear { playing?.cancel() }
    }

    /// Sweeps there and back once, at about 30 steps a second; each step waits
    /// for the rebuild so a slow model doesn't queue up frames.
    private func play() {
        let lo = range.lowerBound, hi = range.upperBound
        guard hi > lo else { return }
        playing = Task { @MainActor in
            let steps = 90
            for k in 0...(2 * steps) {
                if Task.isCancelled { break }
                let f = Double(k <= steps ? k : 2 * steps - k) / Double(steps)
                store.driveJoint(lo + (hi - lo) * f)
                try? await Task.sleep(for: .milliseconds(33))
                while store.building, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            }
            playing = nil
        }
    }
}

import SceneKit
import SwiftUI
import UIKit
import simd

// The CAD tab's 3D view: bodies with their edges, sketches as faint fills,
// the picked faces and edges, a section plane, and tap-to-pick. Model space
// is Z up in millimetres; SceneKit is Y up, so everything sits under one
// node turned a quarter turn.

/// A plane that hides everything on its positive side.
struct SectionPlane: Equatable {
    var point: V3
    var normal: V3
}

struct CadViewport: UIViewRepresentable {
    let scene: CadScene
    var selection: [CadPick]
    var filter: PickFilter
    var section: SectionPlane?
    var showEdges = true
    var showGrid = true
    var command = ViewerCommand()
    /// The pick and, for a face, the model-space point the tap landed on.
    var onPick: (CadPick?, V3?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SizedSCNView(frame: .zero)
        // Set explicitly: the edge shader's depth nudge assumes reversed depth.
        view.usesReverseZ = true
        context.coordinator.setUp(in: view)
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "cad.viewport"
        view.accessibilityLabel = "Model view"
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        c.onPick = onPick
        c.filter = filter
        c.update(scene: scene, showEdges: showEdges, showGrid: showGrid)
        c.highlight(selection)
        let solids = scene.bodies.filter { !$0.hidden }
        let volume = solids.compactMap { $0.properties?.volume }.reduce(0, +)
        view.accessibilityValue = "\(solids.count) \(solids.count == 1 ? "body" : "bodies"), \(Format.number(volume, digits: 0)) cubic millimeters"
        c.setSection(section)
        if command != c.lastCommand {
            c.lastCommand = command
            c.move(to: command.angle, animated: true)
        }
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        view.scene = nil
    }

    final class Coordinator: NSObject {
        weak var view: SCNView?
        var onPick: (CadPick?, V3?) -> Void = { _, _ in }
        var filter: PickFilter = .all
        var lastCommand = ViewerCommand()

        private let world = SCNNode()
        private let bodiesNode = SCNNode()
        private let sketchNode = SCNNode()
        private let datumNode = SCNNode()
        private let highlightNode = SCNNode()
        private let gridNode = SCNNode()
        private let camera = SCNNode()
        private var generation = -1
        private var lastSelection: [CadPick] = []
        private var lastSection: SectionPlane?
        private var edgesShown = true
        private var gridShown = true
        private var scene = CadScene()
        private var target = SCNVector3Zero
        private var distance: Float = 200
        private var framedOnce = false
        private var materials: [SCNMaterial] = []
        private var lastHit: V3?

        static let bodyCategory = 1 << 1
        static let regionCategory = 1 << 2
        static let datumCategory = 1 << 3

        // MARK: Set-up

        func setUp(in view: SCNView) {
            self.view = view
            let s = SCNScene()
            s.background.contents = UIColor.clear
            view.backgroundColor = .clear
            view.scene = s
            let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            (view as? SizedSCNView)?.lowPower = lowPower
            view.preferredFramesPerSecond = lowPower ? 30 : 60
            view.rendersContinuously = false
            view.isJitteringEnabled = false

            world.eulerAngles.x = -Float.pi / 2
            s.rootNode.addChildNode(world)
            for n in [gridNode, bodiesNode, sketchNode, datumNode, highlightNode] { world.addChildNode(n) }
            highlightNode.renderingOrder = 10

            let cam = SCNCamera()
            cam.fieldOfView = 30
            cam.zNear = 0.5
            cam.zFar = 50_000
            cam.automaticallyAdjustsZRange = true
            camera.camera = cam
            s.rootNode.addChildNode(camera)
            view.pointOfView = camera

            let key = SCNNode()
            key.light = Self.light(.directional, 760)
            key.eulerAngles = SCNVector3(Float(-0.4), Float(-0.5), Float(0))
            camera.addChildNode(key)
            let fill = SCNNode()
            fill.light = Self.light(.directional, 280)
            fill.eulerAngles = SCNVector3(Float(0.6), Float.pi * 0.8, Float(0))
            s.rootNode.addChildNode(fill)
            let ambient = SCNNode()
            ambient.light = Self.light(.ambient, 340)
            s.rootNode.addChildNode(ambient)

            view.allowsCameraControl = true
            let controller = view.defaultCameraController
            controller.interactionMode = .orbitTurntable
            controller.inertiaEnabled = true
            controller.maximumVerticalAngle = 89
            controller.minimumVerticalAngle = -89

            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(fit))
            doubleTap.numberOfTapsRequired = 2
            view.addGestureRecognizer(doubleTap)
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
            tap.require(toFail: doubleTap)
            view.addGestureRecognizer(tap)
        }

        private static func light(_ type: SCNLight.LightType, _ intensity: CGFloat) -> SCNLight {
            let l = SCNLight()
            l.type = type
            l.intensity = intensity
            return l
        }

        // MARK: Scene

        func update(scene new: CadScene, showEdges: Bool, showGrid: Bool) {
            guard new.generation != generation || showEdges != edgesShown || showGrid != gridShown else { return }
            let firstContent = !framedOnce && !new.bodies.isEmpty
            generation = new.generation
            edgesShown = showEdges
            gridShown = showGrid
            scene = new
            bodiesNode.childNodes.forEach { $0.removeFromParentNode() }
            sketchNode.childNodes.forEach { $0.removeFromParentNode() }
            materials = []
            for (i, b) in new.bodies.enumerated() where !b.hidden {
                bodiesNode.addChildNode(bodyNode(b, index: i, edges: showEdges))
            }
            for sk in new.sketches { sketchNode.addChildNode(makeSketchNode(sk)) }
            datumNode.childNodes.forEach { $0.removeFromParentNode() }
            for d in new.datums { datumNode.addChildNode(makeDatumNode(d, color: .systemTeal, alpha: 0.10)) }
            buildGrid(show: showGrid)
            lastSelection = []
            applySection()
            if firstContent || !framedOnce {
                framedOnce = framedOnce || firstContent
                frameAll(animated: false)
            }
        }

        private func bodyNode(_ b: SceneBody, index: Int, edges: Bool) -> SCNNode {
            let m = b.mesh
            let node = SCNNode()
            node.name = "body:\(index)"
            guard m.triangleCount > 0 else { return node }
            let geo = Self.triangles(m.positions, m.normals, m.indices)
            let mat = SCNMaterial()
            mat.lightingModel = .blinn
            mat.diffuse.contents = Self.color(hex: b.colorHex) ?? UIColor(red: 0.72, green: 0.75, blue: 0.80, alpha: 1)
            mat.specular.contents = UIColor(white: 0.25, alpha: 1)
            mat.shininess = 0.3
            mat.isDoubleSided = true
            mat.shaderModifiers = [.fragment: Self.sectionShader]
            geo.materials = [mat]
            materials.append(mat)
            let solid = SCNNode(geometry: geo)
            solid.name = node.name
            solid.categoryBitMask = Self.bodyCategory
            node.addChildNode(solid)
            if edges, m.edgeCount > 0 {
                var idx: [UInt32] = []
                idx.reserveCapacity(m.edgePoints.count / 3 * 2)
                for e in 0..<m.edgeCount {
                    let s = Int(m.edgeStarts[e]), t = Int(m.edgeStarts[e + 1])
                    guard t - s >= 2 else { continue }
                    for k in s..<(t - 1) { idx.append(UInt32(k)); idx.append(UInt32(k + 1)) }
                }
                if !idx.isEmpty {
                    // Edges 1.5 points wide, dark on light bodies in both
                    // appearances, so outlines read at any zoom.
                    let lines = Self.wideLines(m.edgePoints, idx)
                    let lm = Self.lineMaterial(Self.edgeColor, width: CGFloat(SettingsRegistry.double(SettingKey.cadEdgeWidth)))
                    lines.materials = [lm]
                    materials.append(lm)
                    let ln = SCNNode(geometry: lines)
                    ln.renderingOrder = 1
                    node.addChildNode(ln)
                }
            }
            return node
        }

        private func makeSketchNode(_ sk: SceneSketch) -> SCNNode {
            let node = SCNNode()
            for (k, r) in sk.regions.enumerated() where r.triangles.count >= 9 {
                let n = r.triangles.count / 3
                let normal = sk.frame.normal
                var normals = [Float](repeating: 0, count: r.triangles.count)
                for i in 0..<n {
                    normals[i * 3] = Float(normal.x); normals[i * 3 + 1] = Float(normal.y); normals[i * 3 + 2] = Float(normal.z)
                }
                let geo = Self.triangles(r.triangles, normals, (0..<UInt32(n)).map { $0 })
                let mat = SCNMaterial()
                mat.lightingModel = .constant
                mat.diffuse.contents = Self.sketchColor.withAlphaComponent(0.2)
                mat.isDoubleSided = true
                mat.writesToDepthBuffer = false
                geo.materials = [mat]
                let fill = SCNNode(geometry: geo)
                fill.name = "region:\(sk.id.uuidString):\(k)"
                fill.categoryBitMask = Self.regionCategory
                fill.renderingOrder = 2
                node.addChildNode(fill)
            }
            var pts: [Float] = [], idx: [UInt32] = [], cpts: [Float] = [], cidx: [UInt32] = []
            for curve in sk.curves where curve.points.count >= 2 {
                let base = UInt32((curve.construction ? cpts.count : pts.count) / 3)
                for (i, p) in curve.points.enumerated() {
                    let f = [Float(p.x), Float(p.y), Float(p.z)]
                    if curve.construction { cpts += f } else { pts += f }
                    if i > 0 {
                        if curve.construction { cidx += [base + UInt32(i - 1), base + UInt32(i)] } else { idx += [base + UInt32(i - 1), base + UInt32(i)] }
                    }
                }
            }
            // Sketch curves in the sketch colour, as wide as set in Settings
            // (2.5 points to start); construction lines thinner and grey, as
            // in the sketch editor.
            let sketchWidth = SettingsRegistry.double(SettingKey.cadSketchWidth)
            for (p, i, color, width) in [(pts, idx, Self.sketchColor, sketchWidth), (cpts, cidx, UIColor.systemGray, sketchWidth * 0.5)] where !i.isEmpty {
                let g = Self.wideLines(p, i)
                let m = Self.lineMaterial(color, width: CGFloat(width))
                g.materials = [m]
                materials.append(m)
                let ln = SCNNode(geometry: g)
                ln.renderingOrder = 3
                node.addChildNode(ln)
            }
            return node
        }

        /// Half the side of a construction plane's square, from the model's size.
        private var datumHalfSize: Double {
            guard let b = scene.bounds, b.min.x.isFinite else { return 30 }
            return min(max(simd_length(b.max - b.min) * 0.35, 15), 400)
        }

        private func datumCorners(_ d: SceneDatum) -> [V3] {
            let h = datumHalfSize
            let f = d.frame
            return [f.point(SIMD2(-h, -h)), f.point(SIMD2(h, -h)), f.point(SIMD2(h, h)), f.point(SIMD2(-h, h))]
        }

        private func makeDatumNode(_ d: SceneDatum, color: UIColor, alpha: CGFloat) -> SCNNode {
            let c = datumCorners(d)
            let pts = c.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
            let n = d.frame.normal
            let normals = (0..<4).flatMap { _ in [Float(n.x), Float(n.y), Float(n.z)] }
            let fill = Self.triangles(pts, normals, [0, 1, 2, 0, 2, 3])
            let fm = SCNMaterial()
            fm.lightingModel = .constant
            fm.diffuse.contents = color.withAlphaComponent(alpha)
            fm.isDoubleSided = true
            fm.writesToDepthBuffer = false
            fill.materials = [fm]
            let node = SCNNode(geometry: fill)
            node.name = "datum:\(d.id.uuidString)"
            node.categoryBitMask = Self.datumCategory
            node.renderingOrder = 4
            let border = Self.lines(pts, [0, 1, 1, 2, 2, 3, 3, 0])
            let bm = SCNMaterial()
            bm.lightingModel = .constant
            bm.diffuse.contents = color.withAlphaComponent(min(1, alpha * 6))
            border.materials = [bm]
            let b = SCNNode(geometry: border)
            b.renderingOrder = 4
            node.addChildNode(b)
            return node
        }

        private func buildGrid(show: Bool) {
            gridNode.childNodes.forEach { $0.removeFromParentNode() }
            guard show else { return }
            var extent: Double = 100
            if let b = scene.bounds {
                extent = max(abs(b.min.x), abs(b.min.y), abs(b.max.x), abs(b.max.y), 20) * 1.6
            }
            let raw = extent / 10
            let p10 = pow(10, floor(log10(raw)))
            let step = [1.0, 2, 5, 10].map { $0 * p10 }.first { $0 >= raw } ?? raw
            let n = Int(ceil(extent / step))
            let half = Double(n) * step
            var pts: [Float] = [], idx: [UInt32] = []
            for k in -n...n {
                let v = Float(Double(k) * step)
                let base = UInt32(pts.count / 3)
                pts += [v, Float(-half), 0, v, Float(half), 0, Float(-half), v, 0, Float(half), v, 0]
                idx += [base, base + 1, base + 2, base + 3]
            }
            // Drawn with the same screen-width lines as edges: Metal's own
            // lines are one pixel wide and all but vanish on a Retina screen.
            let g = Self.wideLines(pts, idx)
            let m = Self.lineMaterial(UIColor(white: 0.5, alpha: 0.4), width: 1)  // shows on light and dark backgrounds
            m.writesToDepthBuffer = false
            g.materials = [m]
            let grid = SCNNode(geometry: g)
            grid.renderingOrder = -1
            gridNode.addChildNode(grid)
            // Axes: X red, Y green, Z blue.
            let len = Float(half)
            for (end, color) in [(SIMD3<Float>(len, 0, 0), UIColor.systemRed), (SIMD3<Float>(0, len, 0), UIColor.systemGreen),
                                 (SIMD3<Float>(0, 0, len * 0.5), UIColor.systemBlue)] {
                let ag = Self.wideLines([0, 0, 0, end.x, end.y, end.z], [0, 1])
                ag.materials = [Self.lineMaterial(color.withAlphaComponent(0.85), width: 2)]
                gridNode.addChildNode(SCNNode(geometry: ag))
            }
        }

        // MARK: Highlight

        func highlight(_ selection: [CadPick]) {
            guard selection != lastSelection else { return }
            lastSelection = selection
            highlightNode.childNodes.forEach { $0.removeFromParentNode() }
            let accent = Self.selectionColor
            let diag = scene.bounds.map { Float(simd_length($0.max - $0.min)) } ?? 100
            for pick in selection {
                switch pick {
                case .face(let b, let f):
                    guard scene.bodies.indices.contains(b) else { continue }
                    if let n = faceHighlight(scene.bodies[b].mesh, face: f, lift: diag * 0.0006, color: accent) { highlightNode.addChildNode(n) }
                case .edge(let b, let e):
                    guard scene.bodies.indices.contains(b) else { continue }
                    highlightNode.addChildNode(edgeHighlight(scene.bodies[b].mesh, edge: e - 1, radius: max(diag * 0.0025, 0.05), color: accent))
                case .body(let b):
                    guard scene.bodies.indices.contains(b) else { continue }
                    let m = scene.bodies[b].mesh
                    let ids = Set(m.triangleFace)
                    for f in ids {
                        if let n = faceHighlight(m, face: Int(f), lift: diag * 0.0006, color: accent.withAlphaComponent(0.35)) { highlightNode.addChildNode(n) }
                    }
                case .region(let id, let p):
                    guard let sk = scene.sketches.first(where: { $0.id == id }),
                          let r = sk.regions.first(where: { $0.region.contains(p) }), r.triangles.count >= 9 else { continue }
                    let n = r.triangles.count / 3
                    let nv = sk.frame.normal
                    var tris = r.triangles
                    var normals = [Float](repeating: 0, count: tris.count)
                    for i in 0..<n {
                        tris[i * 3] += Float(nv.x * 0.02); tris[i * 3 + 1] += Float(nv.y * 0.02); tris[i * 3 + 2] += Float(nv.z * 0.02)
                        normals[i * 3] = Float(nv.x); normals[i * 3 + 1] = Float(nv.y); normals[i * 3 + 2] = Float(nv.z)
                    }
                    let g = Self.triangles(tris, normals, (0..<UInt32(n)).map { $0 })
                    let m = SCNMaterial()
                    m.lightingModel = .constant
                    m.diffuse.contents = accent.withAlphaComponent(0.45)
                    m.isDoubleSided = true
                    m.writesToDepthBuffer = false
                    g.materials = [m]
                    highlightNode.addChildNode(SCNNode(geometry: g))
                case .sketchLine(let id, let entity):
                    guard let sk = scene.sketches.first(where: { $0.id == id }),
                          let curve = sk.curves.first(where: { $0.entity == entity }) else { continue }
                    let pts = curve.points.flatMap { [Float($0.x), Float($0.y), Float($0.z)] }
                    highlightNode.addChildNode(tube(pts, radius: max(diag * 0.0025, 0.05), color: accent))
                case .datum(let id):
                    guard let d = scene.datums.first(where: { $0.id == id }) else { continue }
                    highlightNode.addChildNode(makeDatumNode(d, color: accent, alpha: 0.3))
                }
            }
            view?.setNeedsDisplay()
        }

        private func faceHighlight(_ m: KernelMesh, face: Int, lift: Float, color: UIColor) -> SCNNode? {
            var pos: [Float] = [], nor: [Float] = [], idx: [UInt32] = []
            for t in 0..<m.triangleCount where Int(m.triangleFace[t]) == face {
                for c in 0..<3 {
                    let v = Int(m.indices[t * 3 + c])
                    let nx = m.normals[v * 3], ny = m.normals[v * 3 + 1], nz = m.normals[v * 3 + 2]
                    pos += [m.positions[v * 3] + nx * lift, m.positions[v * 3 + 1] + ny * lift, m.positions[v * 3 + 2] + nz * lift]
                    nor += [nx, ny, nz]
                    idx.append(UInt32(idx.count))
                }
            }
            guard !idx.isEmpty else { return nil }
            let g = Self.triangles(pos, nor, idx)
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = color.withAlphaComponent(min(color.cgColor.alpha, 0.55))
            mat.isDoubleSided = true
            mat.shaderModifiers = [.fragment: Self.sectionShader]
            g.materials = [mat]
            materials.append(mat)
            return SCNNode(geometry: g)
        }

        private func edgeHighlight(_ m: KernelMesh, edge: Int, radius: Float, color: UIColor) -> SCNNode {
            guard edge >= 0, edge < m.edgeCount else { return SCNNode() }
            let s = Int(m.edgeStarts[edge]), t = Int(m.edgeStarts[edge + 1])
            return tube(Array(m.edgePoints[(s * 3)..<(t * 3)]), radius: radius, color: color)
        }

        /// A polyline drawn as thin cylinders, since Metal lines are one pixel wide.
        private func tube(_ pts: [Float], radius: Float, color: UIColor) -> SCNNode {
            let node = SCNNode()
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = color
            let count = pts.count / 3
            guard count >= 2 else { return node }
            for k in 0..<(count - 1) {
                let a = SIMD3<Float>(pts[k * 3], pts[k * 3 + 1], pts[k * 3 + 2])
                let b = SIMD3<Float>(pts[k * 3 + 3], pts[k * 3 + 4], pts[k * 3 + 5])
                let len = simd_length(b - a)
                guard len > 1e-6 else { continue }
                let cyl = SCNCylinder(radius: CGFloat(radius), height: CGFloat(len))
                cyl.radialSegmentCount = 6
                cyl.materials = [mat]
                let n = SCNNode(geometry: cyl)
                n.simdPosition = (a + b) / 2
                // SCNCylinder runs along its local Y.
                n.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: (b - a) / len)
                node.addChildNode(n)
            }
            return node
        }

        // MARK: Section

        /// Hides fragments past the plane and paints the inside of cut
        /// solids a flat colour, so the cut reads as a solid face.
        static let sectionShader = """
        #pragma arguments
        float4 cutPlane;
        #pragma body
        float4 wp = scn_frame.inverseViewTransform * float4(_surface.position, 1.0);
        if (dot(wp.xyz, cutPlane.xyz) > cutPlane.w) {
            discard_fragment();
        }
        if (cutPlane.w < 1.0e8 && dot(_surface.normal, _surface.view) < 0.0) {
            _output.color = float4(0.86, 0.42, 0.20, 1.0);
        }
        """

        func setSection(_ s: SectionPlane?) {
            guard s != lastSection else { return }
            lastSection = s
            applySection()
        }

        private func applySection() {
            let value: SCNVector4
            if let s = lastSection, simd_length(s.normal) > 1e-9 {
                // Model (x, y, z) is scene (x, z, -y).
                let n = simd_normalize(s.normal)
                let sn = SIMD3<Float>(Float(n.x), Float(n.z), Float(-n.y))
                value = SCNVector4(sn.x, sn.y, sn.z, Float(simd_dot(n, s.point)))
            } else {
                value = SCNVector4(0, 0, 0, 1.0e9)
            }
            for m in materials { m.setValue(NSValue(scnVector4: value), forKey: "cutPlane") }
            view?.setNeedsDisplay()
        }

        // MARK: Camera

        @objc func fit() { frameAll(animated: true) }

        func frameAll(animated: Bool) {
            var lo = V3(repeating: -50), hi = V3(repeating: 50)
            if let b = scene.bounds, b.min.x.isFinite { lo = b.min; hi = b.max }
            let c = (lo + hi) / 2
            target = SCNVector3(Float(c.x), Float(c.z), Float(-c.y))
            let radius = max(Float(simd_length(hi - lo)) / 2, 5)
            let fov = Float(camera.camera?.fieldOfView ?? 30)
            distance = radius / sin(fov / 2 * .pi / 180) * 1.1
            move(to: .standard, animated: animated)
        }

        func move(to angle: ViewerAngle, animated: Bool) {
            guard let view else { return }
            let (az, el) = angle.angles
            let a = az * .pi / 180, e = el * .pi / 180
            let offset = SCNVector3(distance * cos(e) * sin(a), distance * sin(e), distance * cos(e) * cos(a))
            view.defaultCameraController.stopInertia()
            SCNTransaction.begin()
            SCNTransaction.animationDuration = animated && !UIAccessibility.isReduceMotionEnabled ? 0.4 : 0
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            camera.position = SCNVector3(target.x + offset.x, target.y + offset.y, target.z + offset.z)
            camera.look(at: target, up: SCNVector3(Float(0), Float(1), Float(0)), localFront: SCNVector3(Float(0), Float(0), Float(-1)))
            SCNTransaction.commit()
            view.defaultCameraController.target = target
        }

        // MARK: Picking

        @objc private func tapped(_ g: UITapGestureRecognizer) {
            guard let view else { return }
            lastHit = nil
            let p = pick(at: g.location(in: view), in: view)
            onPick(p, lastHit)
        }

        private func scenePoint(_ x: Float, _ y: Float, _ z: Float) -> SCNVector3 {
            world.convertPosition(SCNVector3(x, y, z), to: nil)
        }

        private func pick(at p: CGPoint, in view: SCNView) -> CadPick? {
            var mask = 0
            if !filter.isDisjoint(with: [.faces, .edges, .bodies, .planarFaces]) { mask |= Self.bodyCategory }
            if filter.contains(.regions) { mask |= Self.regionCategory }
            if filter.contains(.datums) { mask |= Self.datumCategory }
            let hits = mask == 0 ? [] : view.hitTest(p, options: [
                .searchMode: SCNHitTestSearchMode.all.rawValue,
                .ignoreHiddenNodes: true,
                .categoryBitMask: mask,
            ])
            let camPos = camera.presentation.worldPosition
            func dist(_ v: SCNVector3) -> Float {
                simd_length(SIMD3<Float>(v.x - camPos.x, v.y - camPos.y, v.z - camPos.z))
            }
            // Regions lie flat on their plane; they win over the body behind them.
            if filter.contains(.regions), let r = hits.first(where: { $0.node.name?.hasPrefix("region:") == true }),
               let parts = r.node.name?.split(separator: ":"), parts.count == 3,
               let id = UUID(uuidString: String(parts[1])), let k = Int(parts[2]),
               let sk = scene.sketches.first(where: { $0.id == id }), sk.regions.indices.contains(k) {
                let bodyHit = hits.first { $0.node.name?.hasPrefix("body:") == true }
                if bodyHit.map({ dist($0.worldCoordinates) + 0.01 >= dist(r.worldCoordinates) }) ?? true {
                    return .region(sketch: id, point: sk.regions[k].region.labelPoint)
                }
            }
            let bodyHit = hits.first { $0.node.name?.hasPrefix("body:") == true }
            // A construction plane wins where it's the only thing hit, or, when
            // faces aren't wanted, where it's in front of the body.
            if filter.contains(.datums), let d = hits.first(where: { $0.node.name?.hasPrefix("datum:") == true }),
               let id = d.node.name.flatMap({ UUID(uuidString: String($0.dropFirst(6))) }),
               bodyHit.map({ !filter.contains(.faces) && dist($0.worldCoordinates) + 0.01 >= dist(d.worldCoordinates) }) ?? true {
                return .datum(id)
            }
            var bodyIndex: Int?
            if let name = bodyHit?.node.name, let i = Int(name.dropFirst(5)) { bodyIndex = i }

            if filter.contains(.sketchLines), let line = nearestSketchLine(p, in: view) { return line }

            if filter.contains(.edges) {
                let limit = bodyHit.map { dist($0.worldCoordinates) } ?? .infinity
                if let e = nearestEdge(p, in: view, body: bodyIndex, depthLimit: limit, slack: Float(scene.bounds.map { simd_length($0.max - $0.min) } ?? 100) * 0.01) {
                    return e
                }
            }
            guard let hit = bodyHit, let b = bodyIndex, scene.bodies.indices.contains(b) else { return nil }
            if filter.contains(.bodies) && !filter.contains(.faces) { return .body(b) }
            let tri = hit.faceIndex
            let m = scene.bodies[b].mesh
            guard tri >= 0, tri < m.triangleFace.count else { return filter.contains(.bodies) ? .body(b) : nil }
            let face = Int(m.triangleFace[tri])
            let local = world.convertPosition(hit.worldCoordinates, from: nil)
            lastHit = V3(Double(local.x), Double(local.y), Double(local.z))
            if filter.contains(.planarFaces), scene.bodies[b].faces.indices.contains(face - 1), !scene.bodies[b].faces[face - 1].planar {
                return nil
            }
            if filter.contains(.faces) || filter.contains(.planarFaces) { return .face(body: b, face: face) }
            return filter.contains(.bodies) ? .body(b) : nil
        }

        private func nearestEdge(_ p: CGPoint, in view: SCNView, body: Int?, depthLimit: Float, slack: Float) -> CadPick? {
            var best: (CGFloat, Int, Int)?
            let camPos = camera.presentation.worldPosition
            let candidates = body.map { [$0] } ?? Array(scene.bodies.indices)
            for b in candidates where scene.bodies.indices.contains(b) && !scene.bodies[b].hidden {
                let m = scene.bodies[b].mesh
                for e in 0..<m.edgeCount {
                    if scene.bodies[b].edges.indices.contains(e), scene.bodies[b].edges[e].seam { continue }
                    let s = Int(m.edgeStarts[e]), t = Int(m.edgeStarts[e + 1])
                    guard t - s >= 2 else { continue }
                    var prev: CGPoint?
                    for k in s..<t {
                        let w = scenePoint(m.edgePoints[k * 3], m.edgePoints[k * 3 + 1], m.edgePoints[k * 3 + 2])
                        let d = simd_length(SIMD3<Float>(w.x - camPos.x, w.y - camPos.y, w.z - camPos.z))
                        let sp = view.projectPoint(w)
                        let q = CGPoint(x: CGFloat(sp.x), y: CGFloat(sp.y))
                        defer { prev = q }
                        guard d <= depthLimit + slack, let a = prev else { continue }
                        let dist = Self.segmentDistance(p, a, q)
                        if dist < 14, dist < (best?.0 ?? .infinity) { best = (dist, b, e + 1) }
                    }
                }
            }
            guard let best else { return nil }
            return .edge(body: best.1, edge: best.2)
        }

        private func nearestSketchLine(_ p: CGPoint, in view: SCNView) -> CadPick? {
            var best: (CGFloat, UUID, Int)?
            for sk in scene.sketches {
                for curve in sk.curves where curve.points.count >= 2 {
                    var prev: CGPoint?
                    for v in curve.points {
                        let sp = view.projectPoint(scenePoint(Float(v.x), Float(v.y), Float(v.z)))
                        let q = CGPoint(x: CGFloat(sp.x), y: CGFloat(sp.y))
                        if let a = prev {
                            let d = Self.segmentDistance(p, a, q)
                            if d < 14, d < (best?.0 ?? .infinity) { best = (d, sk.id, curve.entity) }
                        }
                        prev = q
                    }
                }
            }
            return best.map { .sketchLine(sketch: $0.1, entity: $0.2) }
        }

        private static func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = b.x - a.x, dy = b.y - a.y
            let l2 = dx * dx + dy * dy
            guard l2 > 1e-9 else { return hypot(p.x - a.x, p.y - a.y) }
            let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
            return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
        }

        // MARK: Geometry helpers

        static func triangles(_ positions: [Float], _ normals: [Float], _ indices: [UInt32]) -> SCNGeometry {
            let n = positions.count / 3
            let pos = positions.withUnsafeBufferPointer { Data(buffer: $0) }
            let nor = normals.withUnsafeBufferPointer { Data(buffer: $0) }
            let idx = indices.withUnsafeBufferPointer { Data(buffer: $0) }
            let vs = SCNGeometrySource(data: pos, semantic: .vertex, vectorCount: n, usesFloatComponents: true,
                                       componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
            let ns = SCNGeometrySource(data: nor, semantic: .normal, vectorCount: normals.count / 3, usesFloatComponents: true,
                                       componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
            let el = SCNGeometryElement(data: idx, primitiveType: .triangles, primitiveCount: indices.count / 3, bytesPerIndex: 4)
            return SCNGeometry(sources: [vs, ns], elements: [el])
        }

        static func lines(_ positions: [Float], _ indices: [UInt32]) -> SCNGeometry {
            let pos = positions.withUnsafeBufferPointer { Data(buffer: $0) }
            let idx = indices.withUnsafeBufferPointer { Data(buffer: $0) }
            let vs = SCNGeometrySource(data: pos, semantic: .vertex, vectorCount: positions.count / 3, usesFloatComponents: true,
                                       componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
            let el = SCNGeometryElement(data: idx, primitiveType: .line, primitiveCount: indices.count / 2, bytesPerIndex: 4)
            return SCNGeometry(sources: [vs], elements: [el])
        }

        /// Sketches are drawn in one colour everywhere, apart from bodies
        /// (grey) and the selection (orange).
        /// Colours from Settings › Appearance › CAD.
        static var sketchColor: UIColor {
            switch SettingsRegistry.string(SettingKey.cadSketchColor) {
            case "accent": accentUIColor
            case "purple": .systemPurple
            case "teal": .systemTeal
            default: .systemBlue
            }
        }

        static var edgeColor: UIColor {
            switch SettingsRegistry.string(SettingKey.cadEdgeColor) {
            case "light": UIColor(white: 0.92, alpha: 0.95)
            case "accent": accentUIColor
            default: UIColor(white: 0.12, alpha: 0.9)
            }
        }

        static var selectionColor: UIColor {
            switch SettingsRegistry.string(SettingKey.cadSelectionColor) {
            case "accent": accentUIColor
            case "green": .systemGreen
            case "pink": .systemPink
            default: .systemOrange
            }
        }

        private static var accentUIColor: UIColor {
            let raw = UserDefaults.standard.string(forKey: PrefKey.accent) ?? ""
            return UIColor((AccentChoice(rawValue: raw) ?? .blue).color)
        }

        /// Line segments as thin ribbons that a shader widens to a fixed
        /// width on screen, since Metal draws lines one pixel wide. Each
        /// segment is four corners: both ends, each with the other end
        /// (in the normal) and a side (+1 or -1).
        static func wideLines(_ positions: [Float], _ indices: [UInt32]) -> SCNGeometry {
            let segments = indices.count / 2
            var pos = [Float](), other = [Float](), side = [Float](), tri = [UInt32]()
            pos.reserveCapacity(segments * 12); other.reserveCapacity(segments * 12)
            side.reserveCapacity(segments * 8); tri.reserveCapacity(segments * 6)
            func point(_ i: UInt32) -> [Float] {
                let k = Int(i) * 3
                return [positions[k], positions[k + 1], positions[k + 2]]
            }
            for s in 0..<segments {
                let a = point(indices[s * 2]), b = point(indices[s * 2 + 1])
                let base = UInt32(pos.count / 3)
                // a+, a-, b- (same side as a+), b+ (same side as a-).
                pos += a + a + b + b
                other += b + b + a + a
                side += [1, 0, -1, 0, -1, 0, 1, 0]
                tri += [base, base + 1, base + 3, base, base + 3, base + 2]
            }
            let data = { (v: [Float]) in v.withUnsafeBufferPointer { Data(buffer: $0) } }
            let vs = SCNGeometrySource(data: data(pos), semantic: .vertex, vectorCount: pos.count / 3, usesFloatComponents: true,
                                       componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
            let ns = SCNGeometrySource(data: data(other), semantic: .normal, vectorCount: other.count / 3, usesFloatComponents: true,
                                       componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
            let ts = SCNGeometrySource(data: data(side), semantic: .texcoord, vectorCount: side.count / 2, usesFloatComponents: true,
                                       componentsPerVector: 2, bytesPerComponent: 4, dataOffset: 0, dataStride: 8)
            let idx = tri.withUnsafeBufferPointer { Data(buffer: $0) }
            let el = SCNGeometryElement(data: idx, primitiveType: .triangles, primitiveCount: tri.count / 3, bytesPerIndex: 4)
            return SCNGeometry(sources: [vs, ns, ts], elements: [el])
        }

        /// The material for `wideLines`: a flat colour, `width` points wide on
        /// screen at any distance, cut by the section plane like the bodies.
        static func lineMaterial(_ color: UIColor, width: CGFloat) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = color
            m.isDoubleSided = true
            m.shaderModifiers = [.geometry: wideLineShader, .fragment: lineSectionShader]
            m.setValue(NSNumber(value: Float(width * UIScreen.main.scale)), forKey: "lineWidth")
            return m
        }

        static let wideLineShader = """
        #pragma arguments
        float lineWidth;
        #pragma body
        float4 a = scn_node.modelViewProjectionTransform * _geometry.position;
        float4 b = scn_node.modelViewProjectionTransform * float4(_geometry.normal, 1.0);
        float2 vp = 1.0 / scn_frame.inverseResolution;
        float2 d = (b.xy / max(b.w, 1e-6) - a.xy / max(a.w, 1e-6)) * vp;
        float len = length(d);
        float2 dir = len > 1e-5 ? d / len : float2(1.0, 0.0);
        float2 n = float2(-dir.y, dir.x);
        a.xy += n * _geometry.texcoords[0].x * lineWidth / vp * a.w;
        // About 0.1% of the distance toward the camera, so edges don't sink
        // into their faces. The view uses reversed depth (near is 1, far
        // is 0), so a larger z is nearer.
        a.z *= 1.001;
        _geometry.position = scn_node.inverseModelViewProjectionTransform * a;
        """

        static let lineSectionShader = """
        #pragma arguments
        float4 cutPlane;
        #pragma body
        float4 wp = scn_frame.inverseViewTransform * float4(_surface.position, 1.0);
        if (dot(wp.xyz, cutPlane.xyz) > cutPlane.w) {
            discard_fragment();
        }
        """

        static func color(hex: String?) -> UIColor? {
            guard let hex, hex.count == 6, let v = UInt32(hex, radix: 16) else { return nil }
            return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
    }
}

import SceneKit
import SwiftUI
import UIKit

// The 3D preview: the model on a 256 mm P1S plate, turned with one finger,
// moved with two and zoomed with a pinch.
//
// Rust hands over two buffers (corner positions and triangle corners) that
// go to the GPU as they are. Meshes are simplified to at most 600,000
// triangles first, and SceneKit draws only while something moves, so the
// preview costs nothing when it sits still.

/// The camera positions the view menu offers.
enum ViewerAngle: String, CaseIterable, Identifiable {
    case standard, front, side, top, bottom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "Standard"
        case .front: "Front"
        case .side: "Right side"
        case .top: "Top"
        case .bottom: "Underside"
        }
    }
    var symbol: String {
        switch self {
        case .standard: "cube"
        case .front: "square"
        case .side: "square.righthalf.filled"
        case .top: "square.topthird.inset.filled"
        case .bottom: "square.bottomthird.inset.filled"
        }
    }
    /// Turn around the up axis and lift above the plate, in degrees.
    var angles: (azimuth: Float, elevation: Float) {
        switch self {
        case .standard: (-35, 28)
        case .front: (0, 4)
        case .side: (90, 4)
        case .top: (0, 89)
        case .bottom: (0, -60)
        }
    }
}

/// A request to move the camera. A new `id` moves it again, even to the same angle.
struct ViewerCommand: Equatable {
    var angle: ViewerAngle = .standard
    var id = 0
}

/// The SceneKit view. Use `ModelPreview`, which loads the shape and adds the controls.
struct ModelViewer: UIViewRepresentable {
    let shape: ModelShape
    let color: UIColor
    let command: ViewerCommand
    /// Lighter anti-aliasing, for Low Power Mode.
    let lowPower: Bool
    /// A new value takes a picture and passes it to `onSnapshot`.
    var snapshotID = 0
    var onSnapshot: ((UIImage) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        Diagnostics.shared.note("3D view: created, \(shape.triangleCount) triangles")
        let view = SizedSCNView(frame: .zero)
        let t0 = CACurrentMediaTime()
        context.coordinator.build(in: view, shape: shape, color: color, lowPower: lowPower)
        Perf.shared.add("viewer.build", (CACurrentMediaTime() - t0) * 1000)
        FrameWatch.mark("open", "viewMade")
        if Perf.enabled { view.delegate = context.coordinator }
        context.coordinator.lastCommand = command
        context.coordinator.lastSnapshot = snapshotID
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        (view as? SizedSCNView)?.lowPower = lowPower
        view.preferredFramesPerSecond = lowPower ? 30 : 60
        // The colour follows light and dark mode, which can change while the
        // preview is open.
        if c.material?.diffuse.contents as? UIColor != color {
            c.material?.diffuse.contents = color
        }
        c.snapshotIfNeeded(snapshotID, deliver: onSnapshot)
        if c.lastCommand != command {
            c.lastCommand = command
            c.move(to: command.angle, animated: true)
        }
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        // Let go of the GPU buffers as soon as the preview closes.
        Diagnostics.shared.note("3D view: closed")
        view.scene = nil
    }

    final class Coordinator: PlateStage, SCNSceneRendererDelegate {
        private(set) var material: SCNMaterial?
        private var firstFrameSeen = false

        /// The first frame on screen ends the open timing (speed tests only).
        func renderer(_ renderer: SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
            guard !firstFrameSeen else { return }
            firstFrameSeen = true
            Task { @MainActor in
                Perf.shared.end(prefix: "open.")
                FrameWatch.mark("open", "firstFrame")
            }
        }

        func build(in view: SCNView, shape: ModelShape, color: UIColor, lowPower: Bool) {
            setUp(in: view, lowPower: lowPower)
            let geometry = Self.geometry(shape, color: color)
            material = geometry.firstMaterial
            let model = SCNNode(geometry: geometry)
            // Keep the model where the file puts it when it lies on a P1S
            // plate; files with another origin (often centred on 0) go in
            // the middle.
            let onPlate = shape.centerXMm - shape.widthMm / 2 >= 0 && shape.centerXMm + shape.widthMm / 2 <= 256
                && shape.centerYMm - shape.depthMm / 2 >= 0 && shape.centerYMm + shape.depthMm / 2 <= 256
            let x: Float = onPlate ? shape.centerXMm : 128
            let y: Float = onPlate ? shape.centerYMm : 128
            model.position = SCNVector3(x, y, Float(0))
            frame(centerX: x, centerY: y, width: shape.widthMm, depth: shape.depthMm, height: shape.heightMm)
            // Send the mesh to the GPU on SceneKit's own thread first, then
            // show it: a large model added straight away was uploaded during
            // the first frame, which held up the sheet opening.
            let world = world
            view.prepare([model]) { _ in
                DispatchQueue.main.async { world.addChildNode(model) }
            }
        }

        static func geometry(_ shape: ModelShape, color: UIColor) -> SCNGeometry {
            let vertices = SCNGeometrySource(
                data: shape.positions, semantic: .vertex, vectorCount: Int(shape.vertexCount),
                usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                dataOffset: 0, dataStride: 12)
            let triangles = SCNGeometryElement(
                data: shape.indices, primitiveType: .triangles,
                primitiveCount: Int(shape.triangleCount), bytesPerIndex: 4)
            let geometry = SCNGeometry(sources: [vertices], elements: [triangles])
            let m = SCNMaterial()
            m.lightingModel = .blinn
            m.diffuse.contents = color
            m.specular.contents = UIColor(white: 0.18, alpha: 1)
            m.shininess = 0.25
            m.isDoubleSided = true
            // No normals are sent. Work out a flat one for each pixel from how
            // the surface moves across the screen, facing the camera: printed
            // edges stay sharp, faces whose triangles point inwards still
            // light, and the buffers are a third smaller.
            m.shaderModifiers = [.surface: """
            float3 n = normalize(cross(dfdx(_surface.position), dfdy(_surface.position)));
            _surface.normal = n.z < 0.0 ? -n : n;
            """]
            geometry.firstMaterial = m
            return geometry
        }
    }
}

/// What both 3D views share: the 256 mm plate, a camera that orbits a
/// target, lights, gestures and the camera moves. Subclasses add what sits
/// on the plate to `world`, in the file's Z-up millimetres, then call
/// `frame`.
class PlateStage: NSObject {
    var lastCommand = ViewerCommand()
    var lastSnapshot = 0
    private(set) weak var view: SCNView?
    let camera = SCNNode()
    /// Z up, millimetres, plate corner at the origin.
    let world = SCNNode()
    private var target = SCNVector3Zero
    private var distance: Float = 200

    /// The plate's top, a 256 mm square with a line every 32 mm (unless
    /// Settings › Appearance turns the grid off), drawn once each.
    private static let plateTexture = plateImage(grid: true)
    private static let plainPlateTexture = plateImage(grid: false)

    private static func plateImage(grid: Bool) -> UIImage {
        let size = CGSize(width: 512, height: 512)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(white: 0.17, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            if grid {
                UIColor(white: 0.25, alpha: 1).setStroke()
                let path = UIBezierPath()
                for i in 1..<8 {
                    let p = CGFloat(i) * 64
                    path.move(to: CGPoint(x: p, y: 0)); path.addLine(to: CGPoint(x: p, y: 512))
                    path.move(to: CGPoint(x: 0, y: p)); path.addLine(to: CGPoint(x: 512, y: p))
                }
                path.lineWidth = 1.5
                path.stroke()
            }
            UIColor(white: 0.32, alpha: 1).setStroke()
            let edge = UIBezierPath(rect: CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2))
            edge.lineWidth = 4
            edge.stroke()
        }
    }

    func setUp(in view: SCNView, lowPower: Bool) {
        self.view = view
        let scene = SCNScene()
        scene.background.contents = UIColor.clear
        switch SettingsRegistry.string(SettingKey.viewerBackground) {
        case "dark": view.backgroundColor = UIColor(white: 0.09, alpha: 1)
        case "light": view.backgroundColor = UIColor(white: 0.93, alpha: 1)
        default: view.backgroundColor = .clear
        }
        view.scene = scene
        (view as? SizedSCNView)?.lowPower = lowPower
        // 30 frames a second in Low Power Mode or the app's battery saver:
        // an orbit still looks smooth and the GPU works half as often.
        view.preferredFramesPerSecond = lowPower ? 30 : 60
        view.rendersContinuously = false
        view.isJitteringEnabled = false

        // The file is Z up in millimetres; SceneKit is Y up.
        world.eulerAngles.x = -Float.pi / 2
        scene.rootNode.addChildNode(world)

        let plate = SCNNode(geometry: Self.plateGeometry())
        plate.position = SCNVector3(Float(128), Float(128), Float(-1))
        world.addChildNode(plate)

        // Camera: a narrow lens keeps parts from looking stretched.
        let cam = SCNCamera()
        cam.fieldOfView = 30
        cam.zNear = 1
        cam.zFar = 10_000
        camera.camera = cam
        scene.rootNode.addChildNode(camera)
        view.pointOfView = camera

        // A key light that follows the camera, a fill from below the far
        // side, and soft ambient light so shadowed sides keep their shape.
        let key = SCNNode()
        key.light = Self.light(.directional, intensity: 900)
        key.eulerAngles = SCNVector3(Float(-0.35), Float(-0.45), Float(0))
        camera.addChildNode(key)
        let fill = SCNNode()
        fill.light = Self.light(.directional, intensity: 260)
        fill.eulerAngles = SCNVector3(Float(0.5), Float.pi * 0.8, Float(0))
        scene.rootNode.addChildNode(fill)
        let ambient = SCNNode()
        ambient.light = Self.light(.ambient, intensity: 250)
        scene.rootNode.addChildNode(ambient)

        view.allowsCameraControl = true
        let controller = view.defaultCameraController
        controller.interactionMode = .orbitTurntable
        controller.inertiaEnabled = true
        controller.maximumVerticalAngle = 89
        controller.minimumVerticalAngle = -80

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(reset))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)
    }

    /// Point the camera at a box standing on the plate, its footprint
    /// centred on (`centerX`, `centerY`) in plate millimetres.
    func frame(centerX: Float, centerY: Float, width: Float, depth: Float, height: Float) {
        // In SceneKit's Y-up space the box's centre is (x, height/2, -y).
        target = SCNVector3(centerX, height / 2, -centerY)
        var radius = 0.5 * (width * width + depth * depth + height * height).squareRoot()
        // A broken file can give NaN or infinite sizes; frame the plate instead.
        if !radius.isFinite { radius = 180 }
        if !target.x.isFinite || !target.y.isFinite || !target.z.isFinite { target = SCNVector3(Float(128), Float(20), Float(-128)) }
        // The lens angle is vertical; in a tall view the side-to-side angle
        // is the narrower one, so fit to whichever is smaller.
        let fov = Float(camera.camera?.fieldOfView ?? 30) * Float.pi / 180
        var half = fov / 2
        if let b = view?.bounds, b.width > 0, b.height > 0, b.width < b.height {
            half = atan(tan(half) * Float(b.width / b.height))
        }
        distance = max(radius, 5) / sin(half) * 1.22
        move(to: .standard, animated: false)
    }

    @objc private func reset() { move(to: .standard, animated: true) }

    /// Take a picture when `id` is new, on a solid background so it reads
    /// anywhere it's shared, and hand it over on the next turn of the run
    /// loop (SwiftUI state can't change during an update).
    func snapshotIfNeeded(_ id: Int, deliver: ((UIImage) -> Void)?) {
        guard id != lastSnapshot else { return }
        lastSnapshot = id
        guard id > 0, let view, let deliver else { return }
        let shot = view.snapshot()
        let format = UIGraphicsImageRendererFormat()
        format.scale = shot.scale
        format.opaque = true
        let dark = view.traitCollection.userInterfaceStyle == .dark
        let image = UIGraphicsImageRenderer(size: shot.size, format: format).image { ctx in
            UIColor(white: dark ? 0.08 : 0.94, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: shot.size))
            shot.draw(at: .zero)
        }
        DispatchQueue.main.async { deliver(image) }
    }

    func move(to angle: ViewerAngle, animated: Bool) {
        guard let view else { return }
        let (az, el) = angle.angles
        let a = az * Float.pi / 180, e = el * Float.pi / 180
        let offset = SCNVector3(distance * cos(e) * sin(a), distance * sin(e), distance * cos(e) * cos(a))
        let position = SCNVector3(target.x + offset.x, target.y + offset.y, target.z + offset.z)
        view.defaultCameraController.stopInertia()
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated && !UIAccessibility.isReduceMotionEnabled ? 0.45 : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        camera.position = position
        camera.look(at: target, up: SCNVector3(Float(0), Float(1), Float(0)), localFront: SCNVector3(Float(0), Float(0), Float(-1)))
        SCNTransaction.commit()
        view.defaultCameraController.target = target
    }

    private static func light(_ type: SCNLight.LightType, intensity: CGFloat) -> SCNLight {
        let light = SCNLight()
        light.type = type
        light.intensity = intensity
        light.color = UIColor.white
        return light
    }

    private static func plateGeometry() -> SCNGeometry {
        let box = SCNBox(width: 256, height: 256, length: 2, chamferRadius: 0)
        let top = SCNMaterial()
        top.lightingModel = .lambert
        top.diffuse.contents = SettingsRegistry.bool(SettingKey.viewerGrid) ? plateTexture : plainPlateTexture
        top.diffuse.mipFilter = .linear
        let side = SCNMaterial()
        side.lightingModel = .lambert
        side.diffuse.contents = UIColor(white: 0.12, alpha: 1)
        // SCNBox faces: front, right, back, left, top, bottom. Our box is
        // turned Z up, so the plate's top is the box's front.
        box.materials = [top, side, side, side, side, side]
        return box
    }
}

/// A SceneKit view that drops to 2× multisampling once it covers more than
/// about two million pixels, and in Low Power Mode. 4× on a page-sized
/// preview or the full-screen CAD view costs tens of megabytes and slows
/// the first frame on an iPad's A14, for edges that look the same at that
/// size.
final class SizedSCNView: SCNView {
    var lowPower = false {
        didSet { if lowPower != oldValue { pickAntialiasing() } }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pickAntialiasing()
    }

    private func pickAntialiasing() {
        let scale = contentScaleFactor
        let pixels = bounds.width * scale * bounds.height * scale
        let mode: SCNAntialiasingMode = lowPower || pixels > 2_000_000 ? .multisampling2X : .multisampling4X
        if antialiasingMode != mode { antialiasingMode = mode }
    }
}

/// Draws one tiny model, nearly invisible, a couple of seconds after launch,
/// so the GPU programs for the 3D views are built while nothing else is
/// going on. The first model opened then shows without that wait.
@MainActor
enum ViewerWarmup {
    private static var started = false
    private static var holder: (SCNView, ModelViewer.Coordinator)?

    static func run() {
        guard !started, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        started = true
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) else { return }
        let view = SizedSCNView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        view.alpha = 0.02
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        let coordinator = ModelViewer.Coordinator()
        coordinator.build(in: view, shape: tinyShape, color: .gray, lowPower: false)
        window.addSubview(view)
        holder = (view, coordinator)
        guard let scene = view.scene else { finish(); return }
        view.prepare([scene]) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { finish() }
        }
        // In case preparing never reports back, take the view away anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { finish() }
    }

    private static func finish() {
        holder?.0.scene = nil
        holder?.0.removeFromSuperview()
        holder = nil
    }

    /// One triangle, 10 mm across, in the middle of the plate.
    private static var tinyShape: ModelShape {
        let points: [Float] = [-5, -5, 0, 5, -5, 0, 0, 5, 5]
        let corners: [UInt32] = [0, 1, 2]
        return ModelShape(
            positions: points.withUnsafeBufferPointer { Data(buffer: $0) },
            indices: corners.withUnsafeBufferPointer { Data(buffer: $0) },
            vertexCount: 3, triangleCount: 1, sourceTriangles: 1,
            widthMm: 10, depthMm: 10, heightMm: 5,
            centerXMm: 128, centerYMm: 128,
            fitsBuildVolume: true, colorHex: nil)
    }
}

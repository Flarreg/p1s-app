import SceneKit
import SwiftUI
import UIKit

// The layer view: the print path of a sliced file drawn as coloured lines
// on the plate, up to a chosen layer and a chosen point in that layer.
//
// Rust hands over the corners, three colour buffers (by line type, by
// filament and by speed, RGBA8) and the segments in print order, at most
// 700,000 of them. Everything goes to the GPU once. Moving through the
// layers only changes which run of segments is drawn (`primitiveRange`),
// so scrubbing and playing cost nothing but the draw itself. Hiding line
// types builds one filtered copy of the index buffer, a few milliseconds.

enum PathColoring: String, CaseIterable, Identifiable {
    case features, filaments, speed
    var id: String { rawValue }
    var title: String {
        switch self {
        case .features: "Line type"
        case .filaments: "Filament"
        case .speed: "Speed"
        }
    }
}

/// Where the layer view stops drawing.
struct PathCursor: Equatable {
    /// Index into `PrintPath.layers`.
    var layer: Int
    /// How much of that layer is drawn, 0 to 1.
    var progress: Double = 1
}

extension PrintPath {
    func firstSegment(ofLayer i: Int) -> Int { i <= 0 ? 0 : Int(layers[min(i, layers.count) - 1].endSegment) }
    func endSegment(ofLayer i: Int) -> Int { layers.isEmpty ? 0 : Int(layers[min(max(i, 0), layers.count - 1)].endSegment) }

    /// The segment the nozzle is on at `cursor`, and how many of the layer's
    /// segments are drawn.
    func drawn(at cursor: PathCursor) -> (start: Int, count: Int) {
        let start = firstSegment(ofLayer: cursor.layer)
        let total = endSegment(ofLayer: cursor.layer) - start
        let count = Int((Double(total) * min(max(cursor.progress, 0), 1)).rounded())
        return (start, max(count, cursor.progress > 0 && total > 0 ? 1 : 0))
    }

    /// The corner at the end of `segment`, in plate millimetres.
    func endPoint(ofSegment segment: Int) -> SIMD3<Float>? {
        guard segment >= 0, segment < Int(segmentCount), segment * 8 + 8 <= indices.count else { return nil }
        let index: UInt32 = indices.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: segment * 8 + 4, as: UInt32.self) }
        let offset = Int(index) * 12
        guard offset + 12 <= positions.count else { return nil }
        return positions.withUnsafeBytes { raw in
            SIMD3(raw.loadUnaligned(fromByteOffset: offset, as: Float.self),
                  raw.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                  raw.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
        }
    }

    /// Where the path sits on the plate: where the file puts it when it lies
    /// on a P1S plate, otherwise moved to the middle.
    var plateOffset: SIMD2<Float> {
        let onPlate = minXMm >= -2 && maxXMm <= 258 && minYMm >= -2 && maxYMm <= 258
        if onPlate { return .zero }
        return SIMD2(128 - (minXMm + maxXMm) / 2, 128 - (minYMm + maxYMm) / 2)
    }
}

/// The SceneKit view for the layer view. Use `ModelPreview`, which loads
/// the path and adds the layer controls.
struct PrintPathViewer: UIViewRepresentable {
    let path: PrintPath
    let coloring: PathColoring
    let cursor: PathCursor
    /// Draw only the current layer, not the ones under it.
    let singleLayer: Bool
    /// Line types not drawn (`PathLegend.code`).
    var hidden: Set<UInt8> = []
    let command: ViewerCommand
    let lowPower: Bool
    var snapshotID = 0
    var onSnapshot: ((UIImage) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView(frame: .zero)
        let c = context.coordinator
        c.build(in: view, path: path, coloring: coloring, lowPower: lowPower)
        c.lastCommand = command
        c.lastSnapshot = snapshotID
        c.setHidden(hidden)
        c.show(cursor: cursor, singleLayer: singleLayer)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        view.antialiasingMode = lowPower ? .multisampling2X : .multisampling4X
        // Half the frame rate in Low Power Mode or the app's battery saver.
        view.preferredFramesPerSecond = lowPower ? 30 : 60
        if c.coloring != coloring { c.recolor(coloring) }
        c.setHidden(hidden)
        c.show(cursor: cursor, singleLayer: singleLayer)
        c.snapshotIfNeeded(snapshotID, deliver: onSnapshot)
        if c.lastCommand != command {
            c.lastCommand = command
            c.move(to: command.angle, animated: true)
        }
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Coordinator) {
        coordinator.settle?.cancel()
        view.scene = nil
    }

    final class Coordinator: PlateStage {
        private(set) var coloring: PathColoring = .features
        private var path: PrintPath?
        private var vertices: SCNGeometrySource?
        private var featureColors: SCNGeometrySource?
        private var filamentColors: SCNGeometrySource?
        private var speedColors: SCNGeometrySource?
        private var hidden: Set<UInt8> = []
        /// With line types hidden: for each segment, how many kept segments
        /// come before it, so layer ranges map onto the filtered buffer.
        private var remap: [UInt32]?
        private var lastCursor = PathCursor(layer: 0)
        private var lastSingle = false
        /// Two elements over the same index buffer: the layers under the
        /// current one, and the current one up to the nozzle.
        private var below: SCNGeometryElement?
        private var current: SCNGeometryElement?
        private let belowNode = SCNNode()
        private let currentNode = SCNNode()
        private let nozzle = SCNNode()
        private var shown: (below: NSRange, current: NSRange, single: Bool)?
        var settle: DispatchWorkItem?

        func build(in view: SCNView, path: PrintPath, coloring: PathColoring, lowPower: Bool) {
            setUp(in: view, lowPower: lowPower)
            self.path = path
            self.coloring = coloring
            let count = Int(path.vertexCount)
            vertices = SCNGeometrySource(
                data: path.positions, semantic: .vertex, vectorCount: count,
                usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4,
                dataOffset: 0, dataStride: 12)
            featureColors = Self.colorSource(path.featureColors, count: count)
            filamentColors = Self.colorSource(path.filamentColors, count: count)
            if path.speedColors.count == count * 4 {
                speedColors = Self.colorSource(path.speedColors, count: count)
            }
            makeElements(path.indices, count: Int(path.segmentCount))

            let holder = SCNNode()
            let offset = path.plateOffset
            holder.position = SCNVector3(offset.x, offset.y, Float(0))
            holder.addChildNode(belowNode)
            holder.addChildNode(currentNode)
            holder.addChildNode(nozzle)
            world.addChildNode(holder)
            attachGeometry()

            // The nozzle: a small bright bead where printing has got to.
            let bead = SCNSphere(radius: 0.9)
            bead.segmentCount = 16
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = UIColor.white
            bead.firstMaterial = m
            nozzle.geometry = bead

            let w = path.maxXMm - path.minXMm, d = path.maxYMm - path.minYMm
            frame(centerX: (path.minXMm + path.maxXMm) / 2 + offset.x,
                  centerY: (path.minYMm + path.maxYMm) / 2 + offset.y,
                  width: w, depth: d, height: max(path.maxZMm, 1))
        }

        private static func colorSource(_ data: Data, count: Int) -> SCNGeometrySource {
            SCNGeometrySource(
                data: data, semantic: .color, vectorCount: count,
                usesFloatComponents: false, componentsPerVector: 4, bytesPerComponent: 1,
                dataOffset: 0, dataStride: 4)
        }

        private func makeElements(_ data: Data, count: Int) {
            below = SCNGeometryElement(data: data, primitiveType: .line, primitiveCount: count, bytesPerIndex: 4)
            current = SCNGeometryElement(data: data, primitiveType: .line, primitiveCount: count, bytesPerIndex: 4)
        }

        private var colors: SCNGeometrySource? {
            switch coloring {
            case .features: featureColors
            case .filaments: filamentColors
            case .speed: speedColors ?? featureColors
            }
        }

        private func attachGeometry() {
            guard let vertices, let below, let current, let colors else { return }
            belowNode.geometry = Self.lines(vertices, colors, below, brightness: 0.62)
            currentNode.geometry = Self.lines(vertices, colors, current, brightness: 1)
        }

        /// Lines lit by nothing but their own colour, so every layer reads
        /// the same from any angle. The layers under the current one are
        /// drawn dimmer.
        private static func lines(_ v: SCNGeometrySource, _ c: SCNGeometrySource, _ e: SCNGeometryElement,
                                  brightness: CGFloat) -> SCNGeometry {
            let g = SCNGeometry(sources: [v, c], elements: [e])
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = UIColor(white: brightness, alpha: 1)
            m.isDoubleSided = true
            g.firstMaterial = m
            return g
        }

        func recolor(_ coloring: PathColoring) {
            self.coloring = coloring
            attachGeometry()
            redraw()
        }

        /// Leave out the line types in `hidden`. Copies the kept segments'
        /// indices into a new buffer (8 bytes each) and keeps a running
        /// count per segment to map layer ranges onto it.
        func setHidden(_ hidden: Set<UInt8>) {
            guard let path, hidden != self.hidden else { return }
            let all = Int(path.segmentCount)
            guard path.segmentFeatures.count == all, path.indices.count >= all * 8 else { return }
            self.hidden = hidden
            if hidden.isEmpty {
                remap = nil
                makeElements(path.indices, count: all)
            } else {
                var keep = [Bool](repeating: true, count: 256)
                for code in hidden { keep[Int(code)] = false }
                var map = [UInt32](repeating: 0, count: all + 1)
                var out = Data(count: all * 8)
                var kept = 0
                path.segmentFeatures.withUnsafeBytes { features in
                    path.indices.withUnsafeBytes { src in
                        out.withUnsafeMutableBytes { dst in
                            guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                            for i in 0..<all {
                                map[i] = UInt32(kept)
                                if keep[Int(features[i])] {
                                    (d + kept * 8).copyMemory(from: s + i * 8, byteCount: 8)
                                    kept += 1
                                }
                            }
                        }
                    }
                }
                map[all] = UInt32(kept)
                out.count = max(kept, 1) * 8
                remap = map
                makeElements(out, count: kept)
            }
            shown = nil
            attachGeometry()
            show(cursor: lastCursor, singleLayer: lastSingle)
        }

        func show(cursor: PathCursor, singleLayer: Bool) {
            lastCursor = cursor
            lastSingle = singleLayer
            guard let path, !path.layers.isEmpty, let below, let current else { return }
            let layer = min(max(cursor.layer, 0), path.layers.count - 1)
            let (start, count) = path.drawn(at: PathCursor(layer: layer, progress: cursor.progress))
            let remap = remap
            let mapped = { (i: Int) -> Int in
                guard let remap else { return i }
                return Int(remap[min(max(i, 0), remap.count - 1)])
            }
            let first = mapped(start)
            let belowRange = NSRange(location: 0, length: singleLayer ? 0 : first)
            let currentRange = NSRange(location: first, length: mapped(start + count) - first)
            if let shown, shown.below == belowRange, shown.current == currentRange, shown.single == singleLayer { return }
            shown = (belowRange, currentRange, singleLayer)
            below.primitiveRange = belowRange
            current.primitiveRange = currentRange
            belowNode.isHidden = belowRange.length == 0
            currentNode.isHidden = currentRange.length == 0
            if count > 0, let p = path.endPoint(ofSegment: start + count - 1) {
                nozzle.isHidden = false
                nozzle.position = SCNVector3(p.x, p.y, p.z + 0.4)
            } else {
                nozzle.isHidden = true
            }
            redraw()
        }

        /// SceneKit draws only when something moves. A changed range isn't a
        /// move it notices, so draw for a moment after each change.
        private func redraw() {
            guard let view else { return }
            view.rendersContinuously = true
            settle?.cancel()
            let item = DispatchWorkItem { [weak view] in view?.rendersContinuously = false }
            settle = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
        }
    }
}

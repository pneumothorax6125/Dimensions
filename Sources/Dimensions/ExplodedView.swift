// The Exploded View (View menu): the bodies slide apart in equal steps, a little or a lot, to show
// how it is built up. A view setting like the section analysis: it reads the model without changing it, so no
// feature, no undo step, nothing saved. The renderer draws each body shifted by its offset (see Renderer.setScene).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import simd
import SwiftUI

/// Which way the bodies move apart.
enum ExplodeDirection: String, CaseIterable, Identifiable {
    /// A stack lifts straight up off its bottom body; bodies side by side spread every way (see ExplodedView.offsets).
    case auto, all, x, y, z

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Auto"
        case .all: return "All"
        case .x: return "X"
        case .y: return "Y"
        case .z: return "Z"
        }
    }

    /// The axis a body moves along; nil: away from the middle in every direction.
    var axis: SIMD3<Float>? {
        switch self {
        case .auto, .all: return nil
        case .x: return SIMD3(1, 0, 0)
        case .y: return SIMD3(0, 1, 0)
        case .z: return SIMD3(0, 0, 1)
        }
    }
}

enum ExplodedView {
    /// The meshes themselves moved apart, for a picture that is not the view's.
    static func apart(_ meshes: [BodyMesh], amount: Double, fasteners: [FeatureID: SIMD3<Double>] = [:]) -> [BodyMesh] {
        let boxes = meshes.map { m -> (min: SIMD3<Float>, max: SIMD3<Float>) in
            var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
            let p = m.mesh.positions
            for i in stride(from: 0, to: p.count, by: 3) {
                let v = SIMD3(p[i], p[i + 1], p[i + 2])
                lo = simd_min(lo, v); hi = simd_max(hi, v)
            }
            return p.isEmpty ? (.zero, .zero) : (lo, hi)
        }
        return zip(meshes, offsets(boxes: boxes, amount: amount, fasteners: meshes.map { fasteners[$0.id].map { SIMD3<Float>($0) } })).map { m, d in
            var m = m
            for i in m.mesh.positions.indices { m.mesh.positions[i] += d[i % 3] }
            for i in m.mesh.segments.indices { m.mesh.segments[i] += d[i % 3] }
            return m
        }
    }

    /// As Auto, but with the way each bolt, washer and nut comes off (nil: a part). The parts move apart without them, then each one
    /// goes its own way until it is clear of everything in front of it, the smaller washers and nuts before the bolts.
    static func offsets(boxes: [(min: SIMD3<Float>, max: SIMD3<Float>)], amount: Double, fasteners: [SIMD3<Float>?]) -> [SIMD3<Float>] {
        let parts = boxes.indices.filter { fasteners[$0] == nil }
        guard parts.count < boxes.count, !parts.isEmpty, amount > 0 else { return offsets(boxes: boxes, amount: amount, direction: .auto) }
        var out = [SIMD3<Float>](repeating: .zero, count: boxes.count)
        for (i, d) in zip(parts, offsets(boxes: parts.map { boxes[$0] }, amount: amount, direction: .auto)) { out[i] = d }
        /// How far a box reaches along a way, from the origin.
        func reach(_ b: (min: SIMD3<Float>, max: SIMD3<Float>), _ way: SIMD3<Float>) -> Float {
            (0..<3).reduce(0) { $0 + max(b.min[$1] * way[$1], b.max[$1] * way[$1]) }
        }
        let lo = parts.map { boxes[$0].min }.reduce(boxes[parts[0]].min) { simd_min($0, $1) }, hi = parts.map { boxes[$0].max }.reduce(boxes[parts[0]].max) { simd_max($0, $1) }
        let gap = Float(amount) * simd_reduce_max(hi - lo) * 0.15
        func length(_ i: Int) -> Float { let w = fasteners[i]!; return reach(boxes[i], w) + reach(boxes[i], -w) }
        var placed = parts
        for i in boxes.indices.filter({ fasteners[$0] != nil }).sorted(by: { length($0) < length($1) }) {
            let way = fasteners[i]!, low = -reach(boxes[i], -way)
            // What is in front of it: seen along its way, the two boxes overlap.
            let front = placed.filter { j in
                let (a, b) = (boxes[i], boxes[j])
                let shift = out[j] - simd_dot(out[j], way) * way
                return (0..<3).allSatisfy { abs(way[$0]) > 0.7 || (a.min[$0] < b.max[$0] + shift[$0] && b.min[$0] + shift[$0] < a.max[$0]) }
            }
            let clear = front.map { reach((boxes[$0].min + out[$0], boxes[$0].max + out[$0]), way) }.max() ?? low
            out[i] = max(0, clear + gap - low) * way
            placed.append(i)
        }
        return out
    }

    /// Bodies whose middles lie this close along an axis (as a share of the part's length on it) are one layer.
    static let layerTolerance: Float = 0.02
    /// How long the bodies take to slide apart or back together.
    static let slide: Duration = .milliseconds(500)

    /// How far each body moves, given the box around each one. Along an axis the bodies are sorted into layers by
    /// the middle of their boxes (bodies side by side at one level share a layer), and each layer moves one equal
    /// step further from the next: the part grows by `amount` times its own length on that axis, the middle layer
    /// stays, and every gap between layers opens by the same distance. "All" does this on X, Y and Z at once.
    static func offsets(boxes: [(min: SIMD3<Float>, max: SIMD3<Float>)], amount: Double, direction: ExplodeDirection) -> [SIMD3<Float>] {
        guard boxes.count > 1, amount > 0 else { return boxes.map { _ in .zero } }
        if direction == .auto {
            guard isStack(boxes), !hasSideBySide(boxes) else { return offsets(boxes: boxes, amount: amount, direction: .all) }
            // Lifted off the bottom: the lowest layer stays on the floor, and each one above rises until it clears the one
            // under it by a gap. A shell (a tray holding parts) comes after everything it holds, so it lifts off them.
            let (layerOf, top) = Self.stackLayers(boxes)
            let span = boxes.map(\.max.z).max()! - boxes.map(\.min.z).min()!
            let gap = Float(amount) * span / Float(max(top, 1))
            var out = [SIMD3<Float>](repeating: .zero, count: boxes.count)
            var below: Float?  // the top of the layer under, as lifted
            for layer in 0...top {
                let members = boxes.indices.filter { layerOf[$0] == layer }
                guard !members.isEmpty else { continue }
                let bottom = members.map { boxes[$0].min.z }.min()!
                let lift = below.map { max(0, $0 + gap - bottom) } ?? 0
                for i in members { out[i].z = lift }
                below = members.map { boxes[$0].max.z }.max()! + lift
            }
            return out
        }
        let axes: [Int] = direction.axis.map { [$0.x != 0 ? 0 : $0.y != 0 ? 1 : 2] } ?? [0, 1, 2]
        var out = [SIMD3<Float>](repeating: .zero, count: boxes.count)
        for axis in axes {
            let span = boxes.map(\.max[axis]).max()! - boxes.map(\.min[axis]).min()!
            guard span > 1e-6 else { continue }
            let (layerOf, layers) = Self.layers(boxes, axis: axis)
            guard layers > 0 else { continue }
            let step = Float(amount) * span / Float(layers)
            for i in boxes.indices { out[i][axis] = (Float(layerOf[i]) - Float(layers) / 2) * step }
        }
        return out
    }

    /// Each body's layer along `axis`, from 0 at the low end, and the highest layer: bodies are sorted by the middle of their
    /// boxes, and a body joins the last layer when its middle is near that layer's first.
    static func layers(_ boxes: [(min: SIMD3<Float>, max: SIMD3<Float>)], axis: Int) -> (layerOf: [Int], top: Int) {
        let span = boxes.map(\.max[axis]).max()! - boxes.map(\.min[axis]).min()!
        let centers = boxes.map { ($0.min[axis] + $0.max[axis]) / 2 }
        let order = centers.indices.sorted { centers[$0] < centers[$1] }
        var layerOf = [Int](repeating: 0, count: boxes.count)
        var top = 0, layerStart = centers[order[0]]
        for (n, i) in order.enumerated() {
            if n > 0, centers[i] - layerStart > layerTolerance * span { top += 1; layerStart = centers[i] }
            layerOf[i] = top
        }
        return (layerOf, top)
    }

    /// Whether `outer` holds `inner`: the inner footprint lies within the outer's (to a millimetre), their heights overlap,
    /// and the outer is the bigger.
    static func holds(_ outer: (min: SIMD3<Float>, max: SIMD3<Float>), _ inner: (min: SIMD3<Float>, max: SIMD3<Float>)) -> Bool {
        let t: Float = 1
        let size = { (b: (min: SIMD3<Float>, max: SIMD3<Float>)) in (b.max.x - b.min.x) * (b.max.y - b.min.y) }
        return inner.min.x >= outer.min.x - t && inner.max.x <= outer.max.x + t
            && inner.min.y >= outer.min.y - t && inner.max.y <= outer.max.y + t
            && inner.min.z < outer.max.z - t && inner.max.z > outer.min.z + t
            && size(outer) > size(inner)
    }

    /// Layers for lifting a stack, from 0 at the bottom: a body that holds others (its nesting level, 1 + the deepest of the
    /// ones it holds) comes after all of them; bodies at one level are layered by their middles, as `layers` does.
    static func stackLayers(_ boxes: [(min: SIMD3<Float>, max: SIMD3<Float>)]) -> (layerOf: [Int], top: Int) {
        var level = [Int](repeating: 0, count: boxes.count)
        // Settles within as many rounds as there are bodies (a level is at most the body count).
        for _ in boxes.indices {
            var changed = false
            for i in boxes.indices {
                let deepest = boxes.indices.filter { $0 != i && holds(boxes[i], boxes[$0]) }.map { level[$0] + 1 }.max() ?? 0
                if deepest != level[i] { level[i] = deepest; changed = true }
            }
            if !changed { break }
        }
        var layerOf = [Int](repeating: 0, count: boxes.count)
        var next = 0
        for l in Set(level).sorted() {
            let members = boxes.indices.filter { level[$0] == l }
            let (inner, top) = layers(members.map { boxes[$0] }, axis: 2)
            for (k, i) in members.enumerated() { layerOf[i] = next + inner[k] }
            next += top + 1
        }
        return (layerOf, next - 1)
    }

    /// Whether two bodies sit beside each other at one height (tiles on a cube's sides, two parts next to each other), so lifting
    /// would not part them. Bodies held inside a shell are left out: what a tray holds lies side by side inside it, and the tray
    /// lifting off is what shows them. Overlaps under a millimetre (a tile set into its pocket) do not count.
    static func hasSideBySide(_ boxes: [(min: SIMD3<Float>, max: SIMD3<Float>)]) -> Bool {
        let held = Set(boxes.indices.filter { i in boxes.indices.contains { $0 != i && holds(boxes[$0], boxes[i]) } })
        let free = boxes.indices.filter { !held.contains($0) }
        func overlap(_ a: Int, _ b: Int, _ axis: Int) -> Float {
            min(boxes[a].max[axis], boxes[b].max[axis]) - max(boxes[a].min[axis], boxes[b].min[axis])
        }
        for (n, a) in free.enumerated() {
            for b in free[(n + 1)...] where overlap(a, b, 2) > 1 && (overlap(a, b, 0) < 1 || overlap(a, b, 1) < 1) { return true }
        }
        return false
    }

    /// Whether some body sits over another: on different layers up Z, with their footprints overlapping.
    static func isStack(_ boxes: [(min: SIMD3<Float>, max: SIMD3<Float>)]) -> Bool {
        let (layerOf, top) = layers(boxes, axis: 2)
        guard top > 0 else { return false }
        for i in boxes.indices {
            for j in boxes.indices where j > i && layerOf[i] != layerOf[j] {
                let a = boxes[i], b = boxes[j]
                if a.min.x < b.max.x, b.min.x < a.max.x, a.min.y < b.max.y, b.min.y < a.max.y { return true }
            }
        }
        return false
    }
}

extension DocumentModel {
    /// The box around each shown body, in the order of `visibleMeshes`. Kept until the scene or what is shown changes.
    var bodyBoxes: [(min: SIMD3<Float>, max: SIMD3<Float>)] {
        let hidden = document.hidden
        if let cached = bodyBoxesCache, cached.revision == sceneRevision, cached.hidden == hidden { return cached.value }
        let value = visibleMeshes.map { m -> (min: SIMD3<Float>, max: SIMD3<Float>) in
            var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
            let p = m.mesh.positions
            for i in stride(from: 0, to: p.count, by: 3) {
                let v = SIMD3(p[i], p[i + 1], p[i + 2])
                lo = simd_min(lo, v); hi = simd_max(hi, v)
            }
            return p.isEmpty ? (.zero, .zero) : (lo, hi)
        }
        bodyBoxesCache = (sceneRevision, hidden, value)
        return value
    }

    /// The way each bolt, washer and nut comes off, kept until the bodies change: it is asked for on every frame of the slide.
    var fastenerWays: [FeatureID: SIMD3<Double>] {
        guard let result else { return [:] }
        let key = result.bodies.filter { result.boltBodies.contains($0.id) }.map { ObjectIdentifier($0.body) }
        if let kept = fastenerWaysCache, kept.key == key { return kept.value }
        let value = result.fastenerWays
        fastenerWaysCache = (key, value)
        return value
    }

    /// Whether there is anything to pull apart.
    var canExplode: Bool { visibleMeshes.count > 1 }

    /// What the viewport shifts each shown body by now. Zero while the view is off, and while a sketch or a tool is
    /// at work: their handles and previews are drawn where the bodies really are.
    var explodeOffsets: [SIMD3<Float>] {
        if workspace == .mold { return moldOpenOffsets }
        if workspace == .split { return splitOpenOffsets }
        #if os(macOS)
        if workspace == .print, let drag = plateDrag, !printShownMeshes.isEmpty, let parts = printMeshCache?.parts {  // what is being dragged over the plate
            let by = SIMD3<Float>(Float(drag.by.x), Float(drag.by.y), 0)
            return parts.map { drag.moving.contains($0.placed) ? by : .zero }
        }
        #endif
        guard explodeOn, sketchSession == nil, pendingTool == nil else { return [] }
        let ways = explodeDirection == .auto && result?.boltBodies.isEmpty == false ? fastenerWays : [:]
        let full = ways.isEmpty ? ExplodedView.offsets(boxes: bodyBoxes, amount: explodeAmount, direction: explodeDirection)
            : ExplodedView.offsets(boxes: bodyBoxes, amount: explodeAmount, fasteners: visibleMeshes.map { ways[$0.id].map { SIMD3<Float>($0) } })
        guard explodeProgress < 1 else { return full }
        let t = Float(max(0, explodeProgress)), eased = t * t * (3 - 2 * t)  // slow out of the start, slow into the end
        return full.map { $0 * eased }
    }

    /// What the bodies take up as drawn now, shifted apart; nil for an empty scene.
    var explodedSceneBounds: (min: SIMD3<Float>, max: SIMD3<Float>)? {
        let shifts = explodeOffsets
        guard !shifts.isEmpty else { return sceneBounds }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for (box, shift) in zip(bodyBoxes, shifts) {
            lo = simd_min(lo, box.min + shift); hi = simd_max(hi, box.max + shift)
        }
        return lo.x <= hi.x ? (lo, hi) : nil
    }

    /// Turns the exploded view on or off; on, it opens its panel. The bodies slide apart, and back together before it is
    /// off, over `ExplodedView.slide` (at once with Reduce Motion).
    func setExplodedView(_ on: Bool) {
        explodeSlide?.cancel()
        if on {
            showExplodeOptions = true
            if !explodeOn { explodeProgress = 0; explodeOn = true }
        }
        guard explodeOn else { return }
        let from = explodeProgress, to: Double = on ? 1 : 0
        let slide = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .zero : ExplodedView.slide
        explodeSlide = Task { @MainActor [weak self] in
            let start = ContinuousClock.now
            while !Task.isCancelled, let self {
                let t = slide == .zero ? 1 : min(1, (ContinuousClock.now - start) / slide)
                self.explodeProgress = from + (to - from) * t
                if t >= 1 {
                    if !on { self.explodeOn = false; self.explodeProgress = 1 }
                    return
                }
                await FramePace.next()
            }
        }
    }
}

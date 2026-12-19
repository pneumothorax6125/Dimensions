// The Exploded View (View menu): the bodies slide apart in equal steps, a little or a lot, to show
// how it is built up. A view setting like the section analysis: it reads the model without changing it, so no
// feature, no undo step, nothing saved. The renderer draws each body shifted by its offset (see Renderer.setScene).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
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
            guard isStack(boxes) else { return offsets(boxes: boxes, amount: amount, direction: .all) }
            // Lifted off the bottom: the lowest layer stays on the floor and each one above goes one step higher.
            let (layerOf, layers) = Self.layers(boxes, axis: 2)
            let span = boxes.map(\.max.z).max()! - boxes.map(\.min.z).min()!
            let step = Float(amount) * span / Float(max(layers, 1))
            return boxes.indices.map { SIMD3(0, 0, Float(layerOf[$0]) * step) }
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

    /// Whether there is anything to pull apart.
    var canExplode: Bool { visibleMeshes.count > 1 }

    /// What the viewport shifts each shown body by now. Zero while the view is off, and while a sketch or a tool is
    /// at work: their handles and previews are drawn where the bodies really are.
    var explodeOffsets: [SIMD3<Float>] {
        if workspace == .mold { return moldOpenOffsets }
        if workspace == .split { return splitOpenOffsets }
        guard explodeOn, sketchSession == nil, pendingTool == nil else { return [] }
        let full = ExplodedView.offsets(boxes: bodyBoxes, amount: explodeAmount, direction: explodeDirection)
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
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }
}

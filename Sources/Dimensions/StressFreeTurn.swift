// Parts that turn freely on a pin while the loads on them balance.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADStress
import Foundation
import simd

extension StressRun {
    /// The least a part has to have turned, at its far end and as a share of the tested bodies' size, before it is put back.
    static let freeTurnShare = 0.01

    /// `result` without the turning of parts that nothing sets the angle of: they sit on one pin, touch nothing that would stop them, and their
    /// loads balance. What the mesh rounds off then turned them, by up to a metre in a nutcracker's handles. That is no movement of the part, and
    /// it changes no stress and no force, so only the movement is put right. Nil when there is no such part.
    static func keptAtItsAngle(_ result: StressResult, _ prepared: Prepared) -> StressResult? {
        let model = prepared.model, parts = prepared.parts
        guard prepared.jointed, !prepared.onBalls, result.tieForces.count == model.ties.count, prepared.tieBodies.count == model.ties.count else { return nil }
        // Parts that are fast to each other turn as one.
        var groups: [Set<FeatureID>] = parts.map { [$0.id] }
        for (tie, ids) in zip(model.ties, prepared.tieBodies) where tie.contact == nil {
            guard let a = groups.firstIndex(where: { $0.contains(ids.body) }), let b = groups.firstIndex(where: { $0.contains(ids.onto) }), a != b else { continue }
            groups[a].formUnion(groups[b])
            groups.remove(at: b)
        }
        let most = result.tieForces.map { simd_length($0.values.reduce(.zero, +)) }.max() ?? 0
        var out = result, turned = false
        for group in groups {
            let mine = parts.indices.filter { group.contains(parts[$0].id) }
            guard mine.allSatisfy({ prepared.holdOf[$0] == nil }) else { continue }
            var pin: (at: SIMD3<Double>, axis: SIMD3<Double>)?, free = true
            for (k, tie) in model.ties.enumerated() where group.contains(prepared.tieBodies[k].body) != group.contains(prepared.tieBodies[k].onto) {
                guard let contact = tie.contact else { continue }
                // What hardly presses doesn't set the angle.
                guard result.tieForces[k].values.reduce(0, { $0 + simd_length($1) }) > 1e-3 * most else { continue }
                switch contact {
                case .round(let at, let axis, _):
                    let way = simd_normalize(axis)
                    if let pin {
                        let off = at - pin.at
                        if abs(simd_dot(way, pin.axis)) < 0.9999 || simd_length(off - simd_dot(off, pin.axis) * pin.axis) > 0.1 { free = false }
                    } else {
                        pin = (at, way)
                    }
                default: break
                }
            }
            guard free, let pin else { continue }
            // Flat faces square to the pin let it turn; any other one that presses is a stop.
            for (k, tie) in model.ties.enumerated() where group.contains(prepared.tieBodies[k].body) != group.contains(prepared.tieBodies[k].onto) {
                guard case .flat(let normal) = tie.contact, result.tieForces[k].values.reduce(0, { $0 + simd_length($1) }) > 1e-3 * most else { continue }
                if abs(simd_dot(simd_normalize(normal), pin.axis)) < 0.999 { free = false }
            }
            guard free else { continue }
            let nodes = mine.flatMap { Array(parts[$0].nodes) }
            var with = 0.0, size = 0.0, far = 0.0
            for n in nodes {
                let way = simd_cross(pin.axis, model.mesh.nodes[n] - pin.at)
                with += simd_dot(result.displacement[n], way); size += simd_length_squared(way); far = max(far, simd_length(way))
            }
            guard size > 0, abs(with / size) * far > freeTurnShare * prepared.diagonal else { continue }
            for n in nodes { out.displacement[n] -= with / size * simd_cross(pin.axis, model.mesh.nodes[n] - pin.at) }
            turned = true
        }
        guard turned else { return nil }
        out.maxDisplacement = out.displacement.map(simd_length).max() ?? 0
        return out
    }
}

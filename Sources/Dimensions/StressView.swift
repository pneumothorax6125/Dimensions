// The stress test drawn on the part: the tet mesh's outer surface, each spot coloured by how hard it is worked against the
// filament's strength (blue barely, red at its strength), and moved by its bend when "Show the bend" is on.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADStress
import simd

/// A corner of a coloured triangle (the layout of StressVertex in the shader).
struct StressVertex {
    var px, py, pz: Float
    var nx, ny, nz: Float
    /// How far the spot moves under the load, mm.
    var dx, dy, dz: Float
    /// How hard the spot is worked (StressView.work): 0 barely, 1 at the filament's strength, in the solid or across the layers.
    var value: Float
    /// The face it lies on, as a click finds it (PickID raw).
    var id: UInt32
}

/// What the renderer draws in place of the tested bodies.
struct StressOverlay {
    var vertices: [StressVertex]
    /// The tested bodies' indices among the meshes (BodyMesh.index): the renderer hides their own faces.
    var bodyIndices: Set<Int>
    /// The bend drawn this many times bigger than it is (0: not drawn).
    var bendScale: Float
    /// Which run the vertices are from, and whether the weight stays on; new ones are uploaded again.
    var run: Int
}

enum StressView {
    /// The colours from barely worked to at its limit (red, green, blue: 0 to 1), for the part and for the scale in the panel.
    static let ramp: [SIMD3<Float>] = [SIMD3(0.15, 0.42, 1), SIMD3(0.2, 0.8, 0.95), SIMD3(0.2, 0.8, 0.35), SIMD3(1, 0.82, 0.1),
                                       SIMD3(1, 0.22, 0.18)]

    /// The outer triangles, each split at its midpoints into four so the stress, which varies across an element, shows.
    /// `pick` gives a boundary face's click id (its body's mesh and face there); each spot is worked against its own body's
    /// filament.
    /// With the weight left on (`longTerm`) that is against the share of its strength the filament keeps, as the verdict goes.
    /// A face `pick` has no id for (its body is hidden) is left out.
    static func vertices(_ o: StressOutcome, longTerm: Bool, pick: (UInt32) -> UInt32?) -> [StressVertex] {
        let nodes = o.mesh.nodes
        var out: [StressVertex] = []
        out.reserveCapacity(o.mesh.boundary.count * 12)
        for tri in o.mesh.boundary {
            guard let id = pick(tri.face) else { continue }
            let n = tri.n.map(Int.init)
            let part = o.parts.first { $0.faces.contains(tri.face) } ?? o.parts[0]
            let material = part.material, kept = StressPanel.heldFraction(longTerm: longTerm, material: material)
            // Corners 0 1 2, midpoints 3 (0-1), 4 (1-2), 5 (2-0); all four keep the outward winding.
            for (a, b, c) in [(n[0], n[3], n[5]), (n[3], n[1], n[4]), (n[5], n[4], n[2]), (n[3], n[4], n[5])] {
                let normal = simd_normalize(simd_cross(nodes[b] - nodes[a], nodes[c] - nodes[a]))
                for k in [a, b, c] {
                    let p = nodes[k], d = o.result.displacement[k]
                    out.append(StressVertex(px: Float(p.x), py: Float(p.y), pz: Float(p.z),
                                            nx: Float(normal.x), ny: Float(normal.y), nz: Float(normal.z),
                                            dx: Float(d.x), dy: Float(d.y), dz: Float(d.z),
                                            value: Float(work(o.result.nodeStress[k], material, up: part.layersUp) / kept), id: id))
                }
            }
        }
        return out
    }

    /// How hard a spot is worked, 0 barely to 1 at the filament's strength: the worse of the stress in the solid against
    /// its strength and the work on the print layers (normal `up`; see `StressRun.layerDemand`) against the weaker
    /// strength there, so where the layers split shows.
    static func work(_ s: StressTensor, _ material: PrintMaterial, up: SIMD3<Double> = SIMD3(0, 0, 1)) -> Double {
        max(material.equivalent(s) / material.strength, StressRun.layerDemand(s, up: up) / (material.strength * material.layerFactor))
    }

    /// How much a bend is blown up by: its largest move then shows as 6 to 15 % of the part's size (a round scale, so the
    /// label reads well; it used to aim at 5 %, which the rounding could halve to a bend too small to notice).
    static func bendScale(_ o: StressOutcome) -> Double {
        bendScale(maxBend: o.result.maxDisplacement, diagonal: o.diagonal)
    }

    static func bendScale(maxBend: Double, diagonal: Double) -> Double {
        readableScale(0.15 * diagonal / max(maxBend, 1e-12))
    }

    /// A scale one can read off a label: 1, 2 or 5 times a power of ten, at most `s`, and never below 1.
    static func readableScale(_ s: Double) -> Double {
        guard s > 1 else { return 1 }
        let power = pow(10, (log10(s)).rounded(.down))
        return [5, 2, 1].map { $0 * power }.first { $0 <= s } ?? power
    }
}

/// What the drawn colours of a test depend on.
struct StressDrawKey: Equatable {
    var number: Int
    var longTerm: Bool
    /// The shown bodies of the test, by their place in the part.
    var bodies: [Int]
}

extension DocumentModel {
    /// The active test's colours to draw, or nil: not in Strength, it has not run, or the part changed since.
    func stressOverlay() -> StressOverlay? {
        guard strengthOpen, let test = activeStressTest, let o = stressOutcomes[test.id], !stressStale(test.id),
              let number = stressRunNumbers[test.id] else { return nil }
        let tested = o.parts.compactMap { part in meshes.first { $0.id == part.id }.map { (part, $0) } }
        guard tested.count == o.parts.count else { return nil }
        let shown = tested.filter { !isHidden($0.1.id) }
        guard !shown.isEmpty else { return nil }
        // The same run is coloured anew when the weight is said to stay on (or not to), when one of its bodies is hidden or shown,
        // and when a body's place in the part changes, which its click ids are made from.
        let key = StressDrawKey(number: number, longTerm: test.longTerm, bodies: shown.map(\.1.index))
        let vertices: [StressVertex], run: Int
        if let cache = stressVertexCache, cache.key == key {
            (run, vertices) = (cache.run, cache.vertices)
        } else {
            // Each body's face names to its face index in the drawn mesh.
            let names = shown.map { _, mesh in Dictionary(mesh.mesh.faceNames.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a }) }
            vertices = StressView.vertices(o, longTerm: test.longTerm) { f in
                guard let k = shown.firstIndex(where: { $0.0.faces.contains(f) }) else {
                    return tested.contains { $0.0.faces.contains(f) } ? nil : 0
                }
                let face = o.mesh.faceNames[safe: Int(f)].flatMap { names[k][$0] } ?? 0
                return PickID(body: shown[k].1.index, face: face).raw
            }
            run = (stressVertexCache?.run ?? 0) + 1
            stressVertexCache = (key, run, vertices)
        }
        return StressOverlay(vertices: vertices, bodyIndices: Set(shown.map(\.1.index)),
                             bendScale: showStressBend ? Float(StressView.bendScale(o)) : 0, run: run)
    }
}

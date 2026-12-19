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
    /// Von Mises stress ÷ the filament's strength: 0 barely worked, 1 at its strength.
    var value: Float
    /// The face it lies on, as a click finds it (PickID raw).
    var id: UInt32
}

/// What the renderer draws in place of the tested body.
struct StressOverlay {
    var vertices: [StressVertex]
    /// The tested body's index among the meshes (BodyMesh.index): the renderer hides its own faces.
    var bodyIndex: Int
    /// The bend drawn this many times bigger than it is (0: not drawn).
    var bendScale: Float
    /// Which run the vertices are from; a new one is uploaded again.
    var run: Int
}

enum StressView {
    /// The outer triangles, each split at its midpoints into four so the stress, which varies across an element, shows.
    static func vertices(_ o: StressOutcome, bodyIndex: Int, faceIndex: (UInt32) -> Int?) -> [StressVertex] {
        let nodes = o.mesh.nodes, strength = o.material.strength
        var out: [StressVertex] = []
        out.reserveCapacity(o.mesh.boundary.count * 12)
        for tri in o.mesh.boundary {
            let n = tri.n.map(Int.init)
            let id = PickID(body: bodyIndex, face: faceIndex(tri.face) ?? 0).raw
            // Corners 0 1 2, midpoints 3 (0-1), 4 (1-2), 5 (2-0); all four keep the outward winding.
            for (a, b, c) in [(n[0], n[3], n[5]), (n[3], n[1], n[4]), (n[5], n[4], n[2]), (n[3], n[4], n[5])] {
                let normal = simd_normalize(simd_cross(nodes[b] - nodes[a], nodes[c] - nodes[a]))
                for k in [a, b, c] {
                    let p = nodes[k], d = o.result.displacement[k]
                    out.append(StressVertex(px: Float(p.x), py: Float(p.y), pz: Float(p.z),
                                            nx: Float(normal.x), ny: Float(normal.y), nz: Float(normal.z),
                                            dx: Float(d.x), dy: Float(d.y), dz: Float(d.z),
                                            value: Float(o.result.nodeStress[k].vonMises / strength), id: id))
                }
            }
        }
        return out
    }

    /// The most a bend is blown up by: its largest move then shows as 5 % of the part's size.
    static func bendScale(_ o: StressOutcome) -> Double {
        readableScale(0.05 * o.diagonal / max(o.result.maxDisplacement, 1e-12))
    }

    /// A scale one can read off a label: 1, 2 or 5 times a power of ten, at most `s`, and never below 1.
    static func readableScale(_ s: Double) -> Double {
        guard s > 1 else { return 1 }
        let power = pow(10, (log10(s)).rounded(.down))
        return [5, 2, 1].map { $0 * power }.first { $0 <= s } ?? power
    }
}

extension DocumentModel {
    /// The active test's colours to draw, or nil: not in Strength, it has not run, or the part changed since.
    func stressOverlay() -> StressOverlay? {
        guard workspace == .strength, let test = activeStressTest, let o = stressOutcomes[test.id], !stressStale(test.id),
              let ran = stressRanOn[test.id], let run = stressRunNumbers[test.id],
              let mesh = meshes.first(where: { $0.id == ran.setup.body }) else { return nil }
        let vertices: [StressVertex]
        if let cache = stressVertexCache, cache.run == run {
            vertices = cache.vertices
        } else {
            let names = Dictionary(mesh.mesh.faceNames.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
            vertices = StressView.vertices(o, bodyIndex: mesh.index) { f in o.mesh.faceNames[safe: Int(f)].flatMap { names[$0] } }
            stressVertexCache = (run, vertices)
        }
        return StressOverlay(vertices: vertices, bodyIndex: mesh.index,
                             bendScale: showStressBend ? Float(StressView.bendScale(o)) : 0, run: run)
    }
}

// The proof: the solver against answers worked out by hand (a cantilever, a plate with a hole), against NAFEMS LE10 (the
// benchmark commercial solvers are checked with), and settling as the mesh gets finer. Each prints formula, solver, and how
// far apart they are.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import simd
import CADCore
@testable import CADStress

@Suite struct VerificationTests {
    static func report(_ what: String, formula: Double, solver: Double) -> Double {
        let off = abs(solver - formula) / abs(formula)
        print("VERIFY \(what): formula \(String(format: "%.5g", formula)), solver \(String(format: "%.5g", solver)), off \(String(format: "%.2f", off * 100)) %")
        return off
    }

    // MARK: A cantilever

    /// Tip deflection of a 100 × 10 × 10 steel bar held at x = 0, 100 N down on its end: Euler–Bernoulli F L³ / (3 E I) =
    /// 0.19048 mm, plus Timoshenko's shear F L / (κ G A) = 0.00149 mm (κ = 5/6).
    static let cantileverTip = 0.1920

    static func cantilever(size: Double) throws -> (TetMesh, StressResult) {
        let (surface, names) = TestShapes.box(SIMD3(100, 10, 10))
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: size)
        let face = { (n: String) in UInt32(m.faceNames.firstIndex(of: n)!) }
        let model = StressModel(mesh: m, material: .steelForTests, holds: [Hold(nodes: .faces([face("x-")]), axes: .all)],
                                pushes: [.force(faces: [face("x+")], total: SIMD3(0, 0, -100))])
        return (m, try StressSolver.solve(model))
    }

    static func tip(_ m: TetMesh, _ r: StressResult) -> Double {
        let end = m.nodes.indices.filter { m.nodes[$0].x > 100 - 1e-9 }
        return -end.map { r.displacement[$0].z }.reduce(0, +) / Double(end.count)
    }

    @Test func aCantileverBendsByTheFormula() throws {
        let (m, r) = try Self.cantilever(size: 2.5)
        #expect(Self.report("cantilever tip deflection, mm", formula: Self.cantileverTip, solver: Self.tip(m, r)) < 0.02)
        // σxx on the top face halfway along: M c / I = (100 · 50) · 5 / 833.33 = 30 MPa (tension on top).
        let top = m.nodes.indices.filter { abs(m.nodes[$0].z - 10) < 1e-9 && abs(m.nodes[$0].x - 50) < 1.5 }
        let sigma = top.map { r.nodeStress[$0].xx }.reduce(0, +) / Double(top.count)
        #expect(Self.report("cantilever σxx at mid-length, MPa", formula: 30, solver: sigma) < 0.03)
    }

    @Test func theCantileverSettlesAsTheMeshGetsFiner() throws {
        var errors: [Double] = []
        for size in [5.0, 2.5, 1.25] {
            let (m, r) = try Self.cantilever(size: size)
            errors.append(Self.report("cantilever tip at size \(size)", formula: Self.cantileverTip, solver: Self.tip(m, r)))
        }
        #expect(errors[1] <= errors[0] && errors[2] <= errors[1], "errors \(errors)")
        #expect(errors[2] < 0.01)
    }

    /// The cantilever as the app meshes it: finer (a third of the size) along the held face.
    static func heldCantilever(size: Double) throws -> (StressModel, StressResult) {
        let (surface, names) = TestShapes.box(SIMD3(100, 10, 10))
        var refine: [(point: SIMD3<Double>, size: Double)] = []
        for y in stride(from: 0.5, to: 10, by: 1.0) { for z in stride(from: 0.5, to: 10, by: 1.0) { refine.append((SIMD3(0, y, z), size / 3)) } }
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: size, refine: refine)
        let face = { (n: String) in UInt32(m.faceNames.firstIndex(of: n)!) }
        let model = StressModel(mesh: m, material: .steelForTests, holds: [Hold(nodes: .faces([face("x-")]), axes: .all)],
                                pushes: [.force(faces: [face("x+")], total: SIMD3(0, 0, -100))])
        return (model, try StressSolver.solve(model))
    }

    /// The margin goes by the largest stress. At the edges of a face held fast the stress grows without limit as the mesh
    /// gets finer, so that spot is left out, with one layer of elements round it: what is left settles on the beam's 60 MPa
    /// at the root (M c / I = 100 · 100 · 5 / 833.33).
    @Test func theRootStressSettlesAsTheMeshGetsFiner() throws {
        var peaks: [Double] = []
        for size in [5.0, 2.5, 1.25] {
            let (model, r) = try Self.heldCantilever(size: size)
            let p = r.peak(\.vonMises, nodes: 0..<model.mesh.nodes.count, outside: model.heldZone())
            print("VERIFY cantilever root at size \(size): everywhere \(String(format: "%.1f", r.maxVonMises)) MPa, "
                  + "where held \(String(format: "%.1f", p.held)) MPa")
            peaks.append(p.away)
            #expect(Self.report("cantilever largest von Mises away from the hold at size \(size), MPa", formula: 60, solver: p.away) < 0.10)
        }
        let spread = (peaks.max()! - peaks.min()!) / peaks.min()!
        print("VERIFY cantilever root peaks \(peaks.map { String(format: "%.1f", $0) }): spread \(String(format: "%.1f", spread * 100)) %")
        #expect(spread < 0.10)
    }

    // MARK: A plate with a hole

    @Test func aHoleTriplesTheStress() throws {
        let (surface, names) = try TestShapes.plateWithHole()
        let ring = (0..<16).map { k -> (point: SIMD3<Double>, size: Double) in
            let a = Double(k) / 16 * 2 * .pi
            return (SIMD3(5 * cos(a), 5 * sin(a), 1), 0.5)
        }
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 3, refine: ring)
        let pull = TestShapes.faces(of: surface) { $0.x > 100 - 1e-4 }
        let end = TestShapes.faces(of: surface) { $0.x < -100 + 1e-4 }
        func nearest(_ p: SIMD3<Double>) -> UInt32 {
            UInt32(m.nodes.indices.min { simd_distance(m.nodes[$0], p) < simd_distance(m.nodes[$1], p) }!)
        }
        let model = StressModel(mesh: m, material: .steelForTests,
                                holds: [Hold(nodes: .faces(end), axes: .x),
                                        Hold(nodes: .nodes([nearest(SIMD3(-100, -50, 0))]), axes: [.y, .z]),
                                        Hold(nodes: .nodes([nearest(SIMD3(-100, 50, 0))]), axes: .z)],
                                pushes: [.pressure(faces: pull, mpa: -10)])
        let r = try StressSolver.solve(model)
        // Heywood: Ktn = 2 + (1 − d/W)³ = 2.729 on the net section; on the gross, Ktn / (1 − d/W) = 3.03.
        let edge = m.nodes.indices.filter { i in
            let p = m.nodes[i]
            return abs(p.x) < 0.4 && abs(simd_length(SIMD2(p.x, p.y)) - 5) < 1e-3
        }
        let peak = edge.map { r.nodeStress[$0].xx }.reduce(0, +) / Double(edge.count)
        #expect(Self.report("plate with a hole, σxx at the hole's edge, MPa", formula: 30.3, solver: peak) < 0.05)
        let far = m.nodes.indices.filter { abs(abs(m.nodes[$0].x) - 80) < 2 && abs(m.nodes[$0].y) < 10 }
        let nominal = far.map { r.nodeStress[$0].xx }.reduce(0, +) / Double(far.count)
        #expect(Self.report("plate with a hole, σxx far from it, MPa", formula: 10, solver: nominal) < 0.02)
    }

    // MARK: NAFEMS LE10

    @Test func nafemsLE10() throws {
        let (surface, names) = TestShapes.le10Quarter()
        let d = SIMD3<Double>(2000, 0, 300)
        let refine = [(point: d, size: 60.0), (point: SIMD3(2000, 0, 0), size: 60), (point: SIMD3(2000, 0, -300), size: 60)]
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 150, refine: refine)
        let face = { (n: String) in UInt32(m.faceNames.firstIndex(of: n)!) }
        let model = StressModel(mesh: m, material: .steelForTests,
                                holds: [Hold(nodes: .faces([face("y0")]), axes: .y),
                                        Hold(nodes: .faces([face("x0")]), axes: .x),
                                        Hold(nodes: .faces([face("outer"), face("outer-low")]), axes: [.x, .y]),
                                        Hold(nodes: .points { p in
                                            abs(p.z) < 1e-6 && abs((p.x / 3250) * (p.x / 3250) + (p.y / 2750) * (p.y / 2750) - 1) < 1e-4
                                        }, axes: .z)],
                                pushes: [.pressure(faces: [face("top")], mpa: 1)])
        let r = try StressSolver.solve(model)
        let atD = m.nodes.indices.min { simd_distance(m.nodes[$0], d) < simd_distance(m.nodes[$1], d) }!
        #expect(simd_distance(m.nodes[atD], d) < 1e-6, "a node at D")
        #expect(Self.report("NAFEMS LE10 σyy at D, MPa", formula: -5.38, solver: r.nodeStress[atD].yy) < 0.02)
    }
}

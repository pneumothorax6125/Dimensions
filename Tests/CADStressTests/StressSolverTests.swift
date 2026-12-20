// The solver on a steel bar: pulled, it stretches by the formula; the reactions balance the load; a part not held, or held
// so it can still move, is refused.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
import simd
import CADCore
@testable import CADStress

@Suite struct StressSolverTests {
    /// A 100 × 10 × 10 bar along x, steel, elements about 4 mm.
    static func bar() throws -> TetMesh {
        let (surface, names) = TestShapes.box(SIMD3(100, 10, 10))
        return try VolumeMesher.mesh(surface, faceNames: names, size: 4)
    }
    static func face(_ name: String, _ m: TetMesh) -> UInt32 { UInt32(m.faceNames.firstIndex(of: name)!) }
    static func nearest(_ p: SIMD3<Double>, _ m: TetMesh) -> UInt32 {
        UInt32(m.nodes.indices.min { simd_distance(m.nodes[$0], p) < simd_distance(m.nodes[$1], p) }!)
    }
    /// The x = 0 end held along x only, and two of its corners held enough that the bar cannot slide or spin.
    static func rollerHolds(_ m: TetMesh) -> [Hold] {
        [Hold(nodes: .faces([face("x-", m)]), axes: .x),
         Hold(nodes: .nodes([nearest(.zero, m)]), axes: [.y, .z]),
         Hold(nodes: .nodes([nearest(SIMD3(0, 10, 0), m)]), axes: .z)]
    }

    /// A part the size of a real one (~17 000 elements, a MacBook-holder bracket) solves in seconds even in a Debug build,
    /// the way the app is run from Xcode. Unoptimised, the assembly alone took over half a minute.
    @Test func aRealSizedPartSolvesInSeconds() throws {
        let (surface, names) = TestShapes.box(SIMD3(100, 20, 20))
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 2.4)
        #expect(m.elements.count > 12_000, "\(m.elements.count) elements")
        let model = StressModel(mesh: m, material: .steelForTests, holds: [Hold(nodes: .faces([Self.face("x-", m)]), axes: .all)],
                                pushes: [.force(faces: [Self.face("x+", m)], total: SIMD3(0, 0, -100))])
        let start = ContinuousClock.now
        _ = try StressSolver.solve(model)
        #expect(ContinuousClock.now - start < .seconds(5), "the solve took \(ContinuousClock.now - start)")
    }

    @Test func aBarPulledStretchesByTheFormula() throws {
        let m = try Self.bar()
        let model = StressModel(mesh: m, material: .steelForTests, holds: Self.rollerHolds(m),
                                pushes: [.force(faces: [Self.face("x+", m)], total: SIMD3(1000, 0, 0))])
        let r = try StressSolver.solve(model)
        let tip = m.nodes.indices.filter { m.nodes[$0].x > 100 - 1e-9 }
        let stretch = tip.map { r.displacement[$0].x }.reduce(0, +) / Double(tip.count)
        let formula = 1000.0 * 100 / (210_000 * 100)
        #expect(abs(stretch - formula) < 0.005 * formula, "formula \(formula), solver \(stretch)")
        for i in m.nodes.indices where m.nodes[i].x > 10 && m.nodes[i].x < 90 {
            #expect(abs(r.nodeStress[i].xx - 10) < 0.05, "σxx \(r.nodeStress[i].xx) at \(m.nodes[i])")
        }
    }

    @Test func theReactionsBalanceTheLoad() throws {
        let m = try Self.bar()
        let model = StressModel(mesh: m, material: .steelForTests, holds: [Hold(nodes: .faces([Self.face("x-", m)]), axes: .all)],
                                pushes: [.force(faces: [Self.face("x+", m)], total: SIMD3(0, 0, -100))])
        let r = try StressSolver.solve(model)
        #expect(simd_length(r.reaction + r.applied) < 1e-6 * simd_length(r.applied), "reaction \(r.reaction)")
        #expect(simd_distance(r.applied, SIMD3(0, 0, -100)) < 1e-9)
    }

    @Test func nothingHeldIsRefused() throws {
        let m = try Self.bar()
        let model = StressModel(mesh: m, material: .steelForTests, holds: [],
                                pushes: [.force(faces: [Self.face("x+", m)], total: SIMD3(1000, 0, 0))])
        #expect(throws: StressError.notHeld) { try StressSolver.solve(model) }
    }

    @Test func heldOnlyAlongOneAxisIsUnstable() throws {
        let m = try Self.bar()
        let model = StressModel(mesh: m, material: .steelForTests, holds: [Hold(nodes: .faces([Self.face("x-", m)]), axes: .x)],
                                pushes: [.force(faces: [Self.face("x+", m)], total: SIMD3(1000, 0, 0))])
        #expect(throws: StressError.unstable) { try StressSolver.solve(model) }
    }

    @Test func noPushIsRefused() throws {
        let m = try Self.bar()
        let model = StressModel(mesh: m, material: .steelForTests, holds: Self.rollerHolds(m), pushes: [])
        #expect(throws: StressError.noLoad) { try StressSolver.solve(model) }
    }

    @Test func aPressureOnAFaceIsItsAreaTimesThePressure() throws {
        let m = try Self.bar()
        let model = StressModel(mesh: m, material: .steelForTests, holds: [Hold(nodes: .faces([Self.face("x-", m)]), axes: .all)],
                                pushes: [.pressure(faces: [Self.face("x+", m)], mpa: 2)])
        let r = try StressSolver.solve(model)
        #expect(simd_distance(r.applied, SIMD3(-200, 0, 0)) < 1e-9, "applied \(r.applied)")
    }
}

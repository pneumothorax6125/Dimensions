// Several bodies in one test: a load shared through a stiff object resting on them, and bodies glued face to face. Each
// against an answer worked by hand, and against CalculiX where it is built.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
import simd
@testable import CADStress

@Suite struct AssemblyTests {
    static let pla = PrintMaterial(name: "PLA", youngsModulus: 2680, poisson: 0.36, strength: 39, layerFactor: 1)
    // TestShapes.box faces: x-, x+, y-, y+, bottom, top.
    static let xMinus: UInt32 = 0, xPlus: UInt32 = 1, bottom: UInt32 = 4, top: UInt32 = 5

    static func box(_ size: SIMD3<Double>, at origin: SIMD3<Double>, h: Double) throws -> TetMesh {
        var (s, names) = TestShapes.box(size)
        s.positions = s.positions.map { $0 + origin }
        return try VolumeMesher.mesh(s, faceNames: names, size: h)
    }

    /// Posts standing on the floor, each held at its foot (one hold each, so each carries its own share).
    static func posts(_ boxes: [(size: SIMD3<Double>, at: SIMD3<Double>)], h: Double = 3)
        throws -> (mesh: TetMesh, holds: [Hold], tops: [UInt32]) {
        let joined = TetMesh.merged(try boxes.map { try box($0.size, at: $0.at, h: h) })
        return (joined.mesh, joined.faceStart.map { Hold(nodes: .faces([$0 + bottom]), axes: .all) }, joined.faceStart.map { $0 + top })
    }

    /// A stiff plate on two posts, the load nearer the first: statics alone gives the split, F₁ = F (x₂ − x_L) / (x₂ − x₁).
    @Test func aSharedLoadSplitsByWhereItSits() throws {
        let p = try Self.posts([(SIMD3(10, 10, 50), SIMD3(0, 0, 0)), (SIMD3(10, 10, 50), SIMD3(40, 0, 0))])
        let model = StressModel(mesh: p.mesh, material: Self.pla, holds: p.holds,
                                pushes: [.stiff(faces: p.tops, total: SIMD3(0, 0, -100), at: SIMD3(20, 5, 50))])
        let r = try StressSolver.solve(model)
        let first = 100 * (45 - 20) / (45 - 5.0)
        // A hold pushes back up: its reaction is +z.
        print("VERIFY shared load by position, N: post 1 \(r.holdReactions[0].z) (hand \(first)), post 2 \(r.holdReactions[1].z)")
        #expect(abs(r.holdReactions[0].z - first) < 1.5)
        #expect(abs(r.reaction.z - 100) < 0.1)
    }

    /// Three posts in a row under a stiff plate, the load in the middle, the middle post twice as wide: statics cannot say
    /// the split, stiffness does. The middle takes k₂ / (2 k₁ + k₂) = half, each outer a quarter.
    @Test func aSharedLoadSplitsByStiffness() throws {
        let p = try Self.posts([(SIMD3(10, 10, 50), SIMD3(0, 0, 0)), (SIMD3(20, 10, 50), SIMD3(30, 0, 0)),
                                (SIMD3(10, 10, 50), SIMD3(70, 0, 0))])
        let model = StressModel(mesh: p.mesh, material: Self.pla, holds: p.holds,
                                pushes: [.stiff(faces: p.tops, total: SIMD3(0, 0, -100), at: SIMD3(40, 5, 50))])
        let r = try StressSolver.solve(model)
        let shares = r.holdReactions.map(\.z)
        print("VERIFY shared load by stiffness, N: \(shares) (hand 25, 50, 25)")
        #expect(abs(shares[1] - 50) < 1.5)
        #expect(abs(shares[0] - shares[2]) < 0.5)
    }

    /// Two 10 × 10 × 20 blocks glued one on the other, meshed differently, squeezed: they shorten as one 40 mm block, σ L / E.
    @Test func gluedBlocksActAsOne() throws {
        let joined = TetMesh.merged([try Self.box(SIMD3(10, 10, 20), at: .zero, h: 2.5),
                                     try Self.box(SIMD3(10, 10, 20), at: SIMD3(0, 0, 20), h: 3.3)])
        let upper = joined.faceStart[1]
        let model = StressModel(mesh: joined.mesh, materials: [Self.pla], elementMaterial: [],
                                holds: [Hold(nodes: .faces([Self.bottom]), axes: .z),
                                        Hold(nodes: .points { simd_length($0) < 1e-9 }, axes: [.x, .y]),
                                        Hold(nodes: .points { simd_distance($0, SIMD3(10, 0, 0)) < 1e-9 }, axes: .y)],
                                pushes: [.pressure(faces: [upper + Self.top], mpa: 1)],
                                ties: [Tie(faces: [upper + Self.bottom], onto: [Self.top])])
        let r = try StressSolver.solve(model)
        let tops = StressSolver.faceNodes(joined.mesh, [upper + Self.top]).map { r.displacement[Int($0)].z }
        let mean = tops.reduce(0, +) / Double(tops.count), hand = -40 / 2680.0
        print("VERIFY glued blocks, mm: \(mean) (hand \(hand))")
        #expect(abs(mean / hand - 1) < 0.01)
    }

    /// A 100 mm cantilever of two glued halves bends as the one piece: Timoshenko, F L³ / 3EI plus its shear.
    @Test func aGluedCantileverBendsAsOne() throws {
        let joined = TetMesh.merged([try Self.box(SIMD3(50, 10, 10), at: .zero, h: 2),
                                     try Self.box(SIMD3(50, 10, 10), at: SIMD3(50, 0, 0), h: 2.6)])
        let tip = joined.faceStart[1] + Self.xPlus
        let model = StressModel(mesh: joined.mesh, materials: [Self.pla], elementMaterial: [],
                                holds: [Hold(nodes: .faces([Self.xMinus]), axes: .all)],
                                pushes: [.force(faces: [tip], total: SIMD3(0, 0, -10))],
                                ties: [Tie(faces: [joined.faceStart[1] + Self.xMinus], onto: [Self.xPlus])])
        let r = try StressSolver.solve(model)
        let z = StressSolver.faceNodes(joined.mesh, [tip]).map { r.displacement[Int($0)].z }
        let mean = z.reduce(0, +) / Double(z.count)
        let e = 2680.0, i = 10.0 * 1000 / 12, g = e / (2 * 1.36)
        let hand = -(10 * 1e6 / (3 * e * i) + 10 * 100 / (5.0 / 6 * 100 * g))
        print("VERIFY glued cantilever tip, mm: \(mean) (hand \(hand))")
        #expect(abs(mean / hand - 1) < 0.03)
    }

    /// Faces that only partly overlap glue only where they meet: a node past the other face's edge is left free.
    @Test func onlyTheTouchingPartIsGlued() throws {
        let joined = TetMesh.merged([try Self.box(SIMD3(10, 10, 10), at: .zero, h: 2),
                                     try Self.box(SIMD3(20, 10, 10), at: SIMD3(0, 0, 10), h: 2)])
        let model = StressModel(mesh: joined.mesh, materials: [Self.pla], elementMaterial: [], holds: [], pushes: [],
                                ties: [Tie(faces: [joined.faceStart[1] + Self.bottom], onto: [Self.top])])
        let glued = Set(StressSolver.tieLinks(joined.mesh, model.ties[0]).map { $0[0].dof / 3 })
        let positions = glued.map { joined.mesh.nodes[$0] }
        #expect(!positions.isEmpty)
        #expect(positions.allSatisfy { $0.x <= 10 + model.ties[0].gap }, "\(positions.map(\.x).max() ?? 0)")
        let free = StressSolver.faceNodes(joined.mesh, [joined.faceStart[1] + Self.bottom]).filter { joined.mesh.nodes[Int($0)].x > 10.5 }
        #expect(!free.isEmpty && free.allSatisfy { !glued.contains(Int($0)) })
    }

    /// Two bodies of different filaments: each element takes its own body's stiffness. A soft bar on a stiff one, squeezed,
    /// shortens by the sum of the two, σ (L₁ / E₁ + L₂ / E₂).
    @Test func eachBodyHasItsOwnMaterial() throws {
        let soft = PrintMaterial(name: "Soft", youngsModulus: 1000, poisson: 0.36, strength: 30, layerFactor: 1)
        let joined = TetMesh.merged([try Self.box(SIMD3(10, 10, 20), at: .zero, h: 2.5),
                                     try Self.box(SIMD3(10, 10, 20), at: SIMD3(0, 0, 20), h: 2.5)])
        let upper = joined.faceStart[1]
        let model = StressModel(mesh: joined.mesh, materials: [Self.pla, soft],
                                elementMaterial: joined.mesh.elements.indices.map { $0 < joined.elementStart[1] ? 0 : 1 },
                                holds: [Hold(nodes: .faces([Self.bottom]), axes: .z),
                                        Hold(nodes: .points { simd_length($0) < 1e-9 }, axes: [.x, .y]),
                                        Hold(nodes: .points { simd_distance($0, SIMD3(10, 0, 0)) < 1e-9 }, axes: .y)],
                                pushes: [.pressure(faces: [upper + Self.top], mpa: 1)],
                                ties: [Tie(faces: [upper + Self.bottom], onto: [Self.top])])
        let r = try StressSolver.solve(model)
        let tops = StressSolver.faceNodes(joined.mesh, [upper + Self.top]).map { r.displacement[Int($0)].z }
        let mean = tops.reduce(0, +) / Double(tops.count), hand = -(20 / 2680.0 + 20 / 1000.0)
        print("VERIFY two filaments, mm: \(mean) (hand \(hand))")
        #expect(abs(mean / hand - 1) < 0.01)
    }

    /// A body glued to nothing that holds it, under a load, can still fly off: that is an unstable test, not an answer.
    @Test func aBodyNotHeldOrGluedIsUnstable() throws {
        let p = try Self.posts([(SIMD3(10, 10, 50), SIMD3(0, 0, 0)), (SIMD3(10, 10, 50), SIMD3(40, 0, 0))])
        let model = StressModel(mesh: p.mesh, material: Self.pla, holds: [p.holds[0]],
                                pushes: [.force(faces: [p.tops[1]], total: SIMD3(0, 0, -10))])
        #expect(throws: StressError.self) { try StressSolver.solve(model) }
    }

    @Test(.enabled(if: CalculixRefereeTests.hasCalculix)) func calculixAgreesOnASharedLoad() throws {
        let p = try Self.posts([(SIMD3(10, 10, 50), SIMD3(0, 0, 0)), (SIMD3(20, 10, 50), SIMD3(30, 0, 0)),
                                (SIMD3(10, 10, 50), SIMD3(70, 0, 0))], h: 4)
        try CalculixRefereeTests.compare("shared load", StressModel(
            mesh: p.mesh, material: .steelForTests, holds: p.holds,
            pushes: [.stiff(faces: p.tops, total: SIMD3(30, 0, -100), at: SIMD3(25, 5, 60))]))
    }

    @Test(.enabled(if: CalculixRefereeTests.hasCalculix)) func calculixAgreesOnGluedBodies() throws {
        let soft = PrintMaterial(name: "Soft", youngsModulus: 1000, poisson: 0.36, strength: 30, layerFactor: 1)
        let joined = TetMesh.merged([try Self.box(SIMD3(50, 10, 10), at: .zero, h: 2.5),
                                     try Self.box(SIMD3(50, 10, 10), at: SIMD3(50, 0, 0), h: 3.2)])
        let start = joined.faceStart[1]
        try CalculixRefereeTests.compare("glued", StressModel(
            mesh: joined.mesh, materials: [Self.pla, soft],
            elementMaterial: joined.mesh.elements.indices.map { $0 < joined.elementStart[1] ? 0 : 1 },
            holds: [Hold(nodes: .faces([Self.xMinus]), axes: .all)],
            pushes: [.force(faces: [start + Self.xPlus], total: SIMD3(0, 3, -10))],
            ties: [Tie(faces: [start + Self.xMinus], onto: [Self.xPlus])]), tolerance: 0.01)
    }
}

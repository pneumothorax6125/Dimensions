// Parts that bend far and thin parts that fold, against the formulas for both: the elastica (an arm bent far by a weight on its end) and Euler's
// load for a post.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
import simd
@testable import CADStress

@Suite struct BigBendTests {
    static let pla = PrintMaterial.forFilament(line: "PLA Basic")!

    /// A box held at one face and pushed on the one across from it.
    static func model(_ size: SIMD3<Double>, held: String, pushed: String, _ force: SIMD3<Double>, mesh: Double = 2) throws -> StressModel {
        let (surface, names) = TestShapes.box(size)
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: mesh)
        func face(_ n: String) -> UInt32 { UInt32(m.faceNames.firstIndex(of: n)!) }
        return StressModel(mesh: m, material: pla, holds: [Hold(nodes: .faces([face(held)]), axes: .all)],
                           pushes: [.force(faces: [face(pushed)], total: force)])
    }

    /// An arm 100 × 6 × 2 with a weight F on its end, F L² / (E I) = k. The elastica (Bisshopp and Drucker, 1945) gives how far the end goes down and
    /// how much nearer the wall it comes, as shares of the length. The straight-line answer is k / 3 down and no nearer.
    @Test(arguments: [(1.0, 0.3017, 0.0564), (2, 0.4935, 0.1606), (5, 0.7138, 0.3876)])
    func aThinArmBentFarFollowsTheElastica(_ k: Double, _ down: Double, _ nearer: Double) throws {
        let load = k * Self.pla.youngsModulus * 6 * 8 / 12 / 10_000
        let model = try Self.model(SIMD3(100, 6, 2), held: "x-", pushed: "x+", SIMD3(0, 0, -load))
        let r = try #require(try StressSolver.solveBending(model))
        let end = model.mesh.nodes.indices.filter { model.mesh.nodes[$0].x > 100 - 1e-6 }
        let tip = end.reduce(SIMD3<Double>.zero) { $0 + r.displacement[$1] } / Double(end.count) / 100
        #expect(VerificationTests.report("arm bent far, k \(k), down", formula: down, solver: -tip.z) < 0.02)
        #expect(VerificationTests.report("arm bent far, k \(k), nearer", formula: nearer, solver: -tip.x) < 0.03)
        #expect(abs(r.reaction.z - load) < 1e-3 * load, "the hold carries the weight")

        // The stress on top, 30 mm out: what the weight's real lever there makes, on the bent arm.
        let near = model.mesh.nodes.indices.filter { abs(model.mesh.nodes[$0].x - 30) < 1.2 && model.mesh.nodes[$0].z > 2 - 1e-6 }
        let stress = near.reduce(0) { $0 + r.nodeStress[$1].xx } / Double(near.count)
        let there = near.reduce(0) { $0 + r.displacement[$1].x } / Double(near.count)
        #expect(VerificationTests.report("its stress", formula: load * (70 + tip.x * 100 - there) / 4, solver: stress) < 0.03)
    }

    /// Hardly bent, both ways of solving say the same.
    @Test func aSmallBendIsTheSameEitherWay() throws {
        let model = try Self.model(SIMD3(100, 6, 2), held: "x-", pushed: "x+", SIMD3(0, 0, -0.01))
        let plain = try StressSolver.solve(model), followed = try #require(try StressSolver.solveBending(model))
        #expect(abs(plain.maxDisplacement - followed.maxDisplacement) < 1e-3 * plain.maxDisplacement)
        #expect(abs(plain.maxVonMises - followed.maxVonMises) < 0.01 * plain.maxVonMises)
    }

    /// A post fixed at its foot and free on top folds at π² E I / (4 L²).
    @Test(arguments: [SIMD3(6, 4, 100.0), SIMD3(10, 2, 60)]) func aSlenderPostFoldsAtEulersLoad(_ size: SIMD3<Double>) throws {
        let euler = Double.pi * Double.pi * Self.pla.youngsModulus * size.x * size.y * size.y * size.y / 12 / (4 * size.z * size.z)
        let squeezed = try StressSolver.solve(Self.model(size, held: "bottom", pushed: "top", SIMD3(0, 0, -10)))
        let folds = try #require(try StressSolver.foldingLoad(squeezed))
        #expect(VerificationTests.report("post \(size)", formula: euler, solver: folds * 10) < 0.03)
        // Pulled, it never does.
        #expect(try StressSolver.foldingLoad(StressSolver.solve(Self.model(size, held: "bottom", pushed: "top", SIMD3(0, 0, 10)))) == nil)
    }

    /// Followed step by step with a slight nudge, the same post stands a little under that load and can't be followed past it.
    @Test func aPostFollowedPastItsLoadFolds() throws {
        let euler = Double.pi * Double.pi * Self.pla.youngsModulus * 10 * 8 / 12 / (4 * 3600)
        func followed(_ share: Double) throws -> StressResult? {
            try StressSolver.solveBending(Self.model(SIMD3(10, 2, 60), held: "bottom", pushed: "top", euler * share * SIMD3(0, 0.001, -1)))
        }
        #expect(try followed(0.9) != nil)
        #expect(try followed(1.1) == nil)
    }

    /// A post printed with a light inside and stood on end: its own stiffness, measured by bending it, says when it folds. Upright infill
    /// walls carry a good part of the squeeze, and what they carry counts too.
    @Test(arguments: [0.15, 0.3]) func aPostWithUprightInfillFoldsAtEulersLoad(_ infill: Double) throws {
        let size = SIMD3(20, 14, 300.0), up = SIMD3(0.0, 0, 1)
        var fill = PrintFill(wallLoops: 2, lineWidth: 0.42, top: 1, bottom: 0.6, infill: infill)
        fill.uprightInfill = true
        func post(_ force: SIMD3<Double>) throws -> StressModel {
            var m = try Self.model(size, held: "bottom", pushed: "top", force, mesh: 6)
            m.fill = fill.moments(m.mesh, up: up)
            m.ribs[0] = fill.ribs(up: up)
            return m
        }
        let side = try post(SIMD3(0, 1, 0)), bent = try StressSolver.solve(side)
        let end = side.mesh.nodes.indices.filter { side.mesh.nodes[$0].z > size.z - 1e-6 }
        let stiffness = size.z * size.z * size.z / 3 / (end.reduce(0) { $0 + bent.displacement[$1].y } / Double(end.count))
        let euler = Double.pi * Double.pi * stiffness / (4 * size.z * size.z)
        let folds = try #require(try StressSolver.foldingLoad(StressSolver.solve(post(SIMD3(0, 0, -euler / 2)))))
        #expect(VerificationTests.report("post with \(infill) grid", formula: euler, solver: folds * euler / 2) < 0.06)
    }

    /// A stiff object on top of a post leans over with it: the higher its middle, the sooner the post folds, at k tan(k L) = 1 / height.
    @Test(arguments: [0.0, 50, 100]) func aTallObjectFoldsAPostSooner(_ height: Double) throws {
        let size = SIMD3(10, 4, 100.0)
        var model = try Self.model(size, held: "bottom", pushed: "top", .zero, mesh: 2.5)
        guard case .force(let top, _, _, _) = model.pushes[0] else { return }
        model.pushes = [.stiff(faces: top, total: SIMD3(0, 0, -10), at: SIMD3(size.x / 2, size.y / 2, size.z + height))]
        var low = 1e-9, high = Double.pi / 2 / size.z
        for _ in 0..<100 { let k = (low + high) / 2; if k * tan(k * size.z) * height < 1 { low = k } else { high = k } }
        let exact = Self.pla.youngsModulus * size.x * size.y * size.y * size.y / 12 * low * low
        let folds = try #require(try StressSolver.foldingLoad(StressSolver.solve(model)))
        #expect(VerificationTests.report("object \(height) mm up", formula: exact, solver: folds * 10) < 0.03)
    }

    /// The forces that make a twist keep their direction while the part turns, and so lose some of their twist: such a part isn't followed.
    @Test func aTwistIsNotFollowed() throws {
        var model = try Self.model(SIMD3(5, 5, 60), held: "bottom", pushed: "top", .zero)
        guard case .force(let top, _, _, _) = model.pushes[0] else { return }
        model.pushes = [.torque(faces: top, moment: 300, axis: SIMD3(0, 0, 1))]
        #expect(!StressSolver.canFollowBend(model))
        #expect(try StressSolver.solveBending(model) == nil)
    }
}

// A sharp inner corner no longer decides a strength test by itself, the advice fits the spot, holes are meshed round, and bodies beside a
// tested one go along with its bend.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import CKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct SharpCornerTests {
    typealias Help = StressRunTests

    /// An arm 40 × 10 × 8 out of a plate 6 × 60 × 60, in one piece, with a sharp corner all round its root.
    static func bracket() throws -> (body: BodyResult, setup: StressSetup) {
        let plate = try Help.block("plate", SIMD3(6, 60, 60), at: SIMD3(3, 0, 0)).body
        let arm = try Help.block("arm", SIMD3(40, 10, 8), at: SIMD3(26, 0, 26)).body
        let body = BodyResult(id: "a", name: "Bracket", body: try plate.boolean(arm, SK_FUSE))
        let setup = StressSetup(body: "a", held: [try Help.face(body) { $0.x < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(body) { $0.x > 46 - 1e-4 }], amount: 20, unit: .newtons, direction: .down)])
        return (body, setup)
    }

    @Test func onlyInnerCornersAreFound() throws {
        let box = StressRun.surface(from: try Help.block("b", SIMD3(20, 20, 20), at: .zero).body.tessellate())
        #expect(box.surface.sharpInnerEdges().isEmpty, "a block has outer corners only")
        let (body, _) = try Self.bracket()
        let edges = StressRun.surface(from: try body.body.tessellate()).surface.sharpInnerEdges()
        #expect(abs(edges.reduce(0) { $0 + simd_distance($1.a, $1.b) } - 36) < 1e-3, "once round the arm's root")
        #expect(edges.allSatisfy { abs($0.a.x - 6) < 1e-6 && abs($0.b.x - 6) < 1e-6 })
    }

    /// Bending at the root: 6 F L / b h² = 6 · 20 · 40 / (10 · 64) = 7.5 MPa. Read right in the corner it was over twice that and grew with
    /// every finer mesh, so the same part "held" half as much on Fine as on Normal.
    @Test func aSharpCornerGivesTheSameAnswerOnEveryMesh() throws {
        var margins: [Double] = []
        for size in [MeshSizeChoice.normal, .fine] {
            var (body, setup) = try Self.bracket()
            setup.size = size
            let o = try StressRun.run(setup, bodies: [(body, nil)])
            let part = o.parts[0], stress = part.material.strength / part.margin
            print("VERIFY sharp corner, \(size): judged at \(stress) MPa (hand 7.5 and a little more), in the corner \(part.cornerStress) MPa, \(o.mesh.elements.count) elements")
            #expect(stress > 7 && stress < 13, "\(stress)")
            #expect(part.cornerStress > stress)
            #expect(o.weakestInCorner)
            #expect(StressPanel.cornerLine(cornerStress: 2 * stress, awayStress: stress)?.contains("sharp inner corner") == true)
            margins.append(o.margin)
        }
        #expect(abs(margins[0] / margins[1] - 1) < 0.12, "\(margins)")
    }

    /// Weakest in the middle of a plain bar: there is no corner to round.
    @Test func theAdviceFitsTheSpot() {
        #expect(StressPanel.advice(1, layersFirst: false, inCorner: true).contains("fillet"))
        #expect(!StressPanel.advice(1, layersFirst: false, inCorner: false).contains("fillet"))
        #expect(!StressPanel.nothingHelpsLine(inCorner: false).contains("corner"))
        #expect(StressPanel.advice(1, layersFirst: false, inCorner: false, inInfill: true).contains("infill"))
    }

    /// The middle of a printed block is infill; its walls, a solid spot in it and a block printed solid are not.
    @Test func theInfillIsToldFromTheWalls() throws {
        let block = try Help.block("a", SIMD3(30, 30, 30), at: .zero)
        let setup = StressSetup(body: "a", held: [try Help.face(block) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(block) { $0.z > 30 - 1e-4 }], amount: 10, unit: .newtons, direction: .down)], size: .coarse)
        let p = try StressRun.prepare(setup, bodies: [(block, nil)]), up = SIMD3<Double>(0, 0, 1)
        func inside(_ fill: PrintFill, _ at: SIMD3<Double>) -> Bool {
            var mesh = p.model.mesh
            mesh.nodes.append(at)
            return !fill.infillNodes(mesh, nodes: mesh.nodes.count - 1..<mesh.nodes.count, faces: p.parts[0].faces, up: up, body: "a").isEmpty
        }
        var fill = PrintFill(wallLoops: 2, lineWidth: 0.42, top: 1, bottom: 0.6, infill: 0.15)
        #expect(inside(fill, SIMD3(0, 0, 15)))
        #expect(!inside(fill, SIMD3(14.5, 0, 15)), "in the walls")
        #expect(!inside(fill, SIMD3(0, 0, 29.5)), "under the top")
        fill.solidSpots = [SolidSpot(body: "a", at: SIMD3(0, 0, 15), radius: 5, walls: 2)]
        #expect(!inside(fill, SIMD3(0, 0, 15)))
        #expect(!inside(PrintFill(wallLoops: 2, lineWidth: 0.42, top: 1, bottom: 0.6, infill: 1), SIMD3(0, 0, 15)))
    }

    /// A 5 mm hole in a 120 mm plate is drawn with twelve sides or so, not six.
    @Test func aSmallHoleIsMeshedRound() throws {
        let plate = try Help.block("p", SIMD3(120, 60, 6), at: .zero).body
        let hole = try JointStrengthTests.rod("h", 5, from: SIMD3(30, 0, -1), along: SIMD3(0, 0, 1), 8)
        let body = BodyResult(id: "a", name: "Plate", body: try plate.boolean(hole, SK_CUT))
        let setup = StressSetup(body: "a", held: [try Help.face(body) { $0.x < -60 + 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(body) { $0.x > 60 - 1e-4 }], amount: 5, unit: .newtons, direction: .down)])
        let mesh = try StressRun.prepare(setup, bodies: [(body, nil)]).model.mesh
        let face = try #require(mesh.faceNames.firstIndex { (try? body.body.faceCylinder($0)) != nil })
        let rim = Set(mesh.boundary.filter { $0.face == UInt32(face) }.flatMap { $0.n.prefix(3) }).filter { mesh.nodes[Int($0)].z < 1e-4 }
        print("VERIFY hole of 5 mm: \(rim.count) sides, \(mesh.elements.count) elements")
        #expect(rim.count >= 11, "\(rim.count)")
    }

    /// A cover lying beside a bending arm moves as the arm does next to it.
    @Test func aCoverGoesAlongWithTheBend() throws {
        let arm = try Help.block("a", SIMD3(100, 10, 6), at: SIMD3(50, 0, 0))
        let setup = StressSetup(body: "a", held: [try Help.face(arm) { $0.x < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(arm) { $0.x > 100 - 1e-4 }], amount: 5, unit: .newtons, direction: .down)], size: .coarse)
        let o = try StressRun.run(setup, bodies: [(arm, nil)])
        let carry = try #require(StressCarry(o, lo: SIMD3(20, -4, 6.2), hi: SIMD3(100, 4, 8)))
        for x in [20.0, 60, 100] {
            let k = o.mesh.nodes.indices.min { simd_distance(o.mesh.nodes[$0], SIMD3(x, 0, 6)) < simd_distance(o.mesh.nodes[$1], SIMD3(x, 0, 6)) }!
            let want = o.result.displacement[k], got = carry.move(o.mesh.nodes[k])
            #expect(simd_distance(want, got) < 0.04 * o.result.maxDisplacement, "at \(x): \(want) \(got)")
        }
        #expect(StressCarry(o, lo: SIMD3(20, 40, 0), hi: SIMD3(100, 60, 8)) == nil, "far away")
    }
}

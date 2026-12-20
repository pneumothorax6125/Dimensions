// A body from the kernel, its held faces and its weights become a stress model, and the answer is the beam formula's in
// the body's own filament.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
import simd
import CADCore
import CADKernel
import CADStress
@testable import Dimensions

@Suite struct StressRunTests {
    /// A box centred on the origin in x and y, standing on z = 0, and the names of its faces at x = min and x = max.
    static func bar(_ length: Double, _ width: Double, _ height: Double) throws -> (body: KBody, held: String, pushed: String) {
        let body = try KBody.primitive(.box(width: length, length: width, height: height), on: .xy, featureID: "bar")
        let m = try body.tessellate()
        func face(atX x: Double) -> String {
            let index = (0..<m.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in abs(Double(m.positions[Int(m.indices[3 * t + k]) * 3]) - x) < 1e-4 }
            }!
            return m.faceNames[Int(m.triangleFace[index])]
        }
        return (body, face(atX: -length / 2), face(atX: length / 2))
    }

    static func setup(_ held: String, _ pushed: String, kg: Double) -> StressSetup {
        StressSetup(body: "bar", held: [FaceRef(body: "bar", face: held)],
                    pushes: [StressPush(faces: [FaceRef(body: "bar", face: pushed)], amount: kg, unit: .kilograms, direction: .down)])
    }

    static func tip(_ o: StressOutcome, atX x: Double) -> Double {
        let end = o.mesh.nodes.indices.filter { abs(o.mesh.nodes[$0].x - x) < 1e-6 }
        return -end.map { o.result.displacement[$0].z }.reduce(0, +) / Double(end.count)
    }

    @Test func aBoxBodyBendsByTheFormula() throws {
        let (body, held, pushed) = try Self.bar(100, 10, 10)
        let o = try StressRun.run(Self.setup(held, pushed, kg: 1), body: body, filament: "PLA Basic")
        // PLA Basic: E 2680 MPa, ν 0.36. F L³ / (3 E I) = 1.46418 mm, plus shear F L / (κ G A) = 0.01195 mm.
        let formula = 1.47613
        let solver = Self.tip(o, atX: 50)
        print("VERIFY PLA cantilever in the app: formula \(formula), solver \(solver)")
        #expect(abs(solver - formula) < 0.03 * formula)
        #expect(o.material.name == "PLA")
    }

    @Test func aThinPlateIsNotTooStiff() throws {
        let (body, held, pushed) = try Self.bar(80, 20, 1.6)
        let o = try StressRun.run(Self.setup(held, pushed, kg: 0.02), body: body, filament: nil)
        // 0.1962 N on a 1.6 mm plate, 80 long: F L³ / (3 E I), I = 20 · 1.6³ / 12.
        let formula = 0.1962 * 80 * 80 * 80 / (3 * 2680 * (20 * 1.6 * 1.6 * 1.6 / 12))
        let solver = Self.tip(o, atX: 40)
        print("VERIFY thin plate in the app: formula \(formula), solver \(solver)")
        #expect(abs(solver - formula) < 0.05 * formula)
    }

    @Test func tpuIsRefused() throws {
        let (body, held, pushed) = try Self.bar(100, 10, 10)
        #expect(throws: StressError.unsupportedMaterial("TPU 95A")) {
            try StressRun.run(Self.setup(held, pushed, kg: 1), body: body, filament: "TPU 95A")
        }
    }

    /// A weight on a held face goes straight into the hold: the part feels nothing and the margin came out in the trillions.
    @Test func aPushOnAHeldFaceIsRefused() throws {
        let (body, held, _) = try Self.bar(100, 10, 10)
        #expect(throws: StressError.pushOnHeld) {
            try StressRun.run(Self.setup(held, held, kg: 2), body: body, filament: "PLA Basic")
        }
    }

    /// On Coarse, Netgen's surface cuts the curves short by more than the fill check allowed, so a rounded part was refused
    /// with "only 100 % of the part could be filled".
    @Test(arguments: [MeshSizeChoice.coarse, .normal])
    func aRoundPartMeshesAtEveryDetail(size: MeshSizeChoice) throws {
        let body = try KBody.primitive(.cylinder(diameter: 20, height: 40), on: .xy, featureID: "bar")
        let m = try body.tessellate()
        func face(atZ z: Double) -> String {
            let t = (0..<m.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in abs(Double(m.positions[Int(m.indices[3 * t + k]) * 3 + 2]) - z) < 1e-4 }
            }!
            return m.faceNames[Int(m.triangleFace[t])]
        }
        var setup = Self.setup(face(atZ: 0), face(atZ: 40), kg: 1)
        setup.pushes[0].direction = .plusX
        setup.size = size
        let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
        #expect(o.margin > 1)
    }

    @Test func aMissingFaceIsCounted() throws {
        let (body, held, pushed) = try Self.bar(100, 10, 10)
        var setup = Self.setup(held, pushed, kg: 1)
        setup.held.append(FaceRef(body: "bar", face: "bar.gone"))
        let o = try StressRun.run(setup, body: body, filament: nil)
        #expect(o.missingFaces == 1)
    }

    @Test func theMarginsComeFromTheMaterial() throws {
        let (body, held, pushed) = try Self.bar(100, 10, 10)
        let o = try StressRun.run(Self.setup(held, pushed, kg: 1), body: body, filament: "PLA Basic")
        #expect(abs(o.margin - 39 / o.result.maxVonMises) < 1e-12)
        let tension = o.result.nodeStress.map(\.zz).max()!
        #expect(tension > 0)
        #expect(abs(o.layerMargin - 35 / tension) < 1e-9)
        #expect(!o.bendsTooFar)
    }

    @Test func aBigBendIsFlagged() throws {
        let (body, held, pushed) = try Self.bar(100, 10, 10)
        let o = try StressRun.run(Self.setup(held, pushed, kg: 5), body: body, filament: nil)
        #expect(o.bendsTooFar, "7 mm on a 101 mm part")
    }

    // MARK: several bodies

    /// A box `size` with its bottom face's middle at `at`, standing up from there.
    static func block(_ id: String, _ size: SIMD3<Double>, at: SIMD3<Double>) throws -> BodyResult {
        let body = try KBody.primitive(.box(width: size.x, length: size.y, height: size.z), on: .xy, featureID: id).translated(at)
        return BodyResult(id: id, name: id.capitalized, body: body)
    }

    /// The face of `b` all of whose points pass `test`.
    static func face(_ b: BodyResult, _ test: (SIMD3<Double>) -> Bool) throws -> FaceRef {
        let m = try b.body.tessellate()
        var ok: [UInt32: Bool] = [:]
        for t in 0..<m.triangleFace.count {
            let all = (0..<3).allSatisfy { k in
                let i = Int(m.indices[3 * t + k]) * 3
                return test(SIMD3(Double(m.positions[i]), Double(m.positions[i + 1]), Double(m.positions[i + 2])))
            }
            ok[m.triangleFace[t]] = (ok[m.triangleFace[t]] ?? true) && all
        }
        let f = try #require(ok.first { $0.value }?.key)
        return FaceRef(body: b.id, face: m.faceNames[Int(f)])
    }

    /// A stiff object (a laptop) resting on a thin and a wide post: it sits at the middle of where it rests, nearer the
    /// wide one, and by statics the thin one takes a third. Each post's own holds carry its share.
    @Test func aStiffWeightIsSharedByTheBodiesUnderIt() throws {
        let thin = try Self.block("thin", SIMD3(10, 10, 50), at: .zero)
        let wide = try Self.block("wide", SIMD3(20, 10, 50), at: SIMD3(40, 0, 0))
        let tops = [try Self.face(thin) { $0.z > 50 - 1e-4 }, try Self.face(wide) { $0.z > 50 - 1e-4 }]
        let setup = StressSetup(body: "thin", held: [try Self.face(thin) { $0.z < 1e-4 }, try Self.face(wide) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: tops, amount: 10, unit: .kilograms, direction: .down, spread: .stiff)])
        let o = try StressRun.run(setup, bodies: [(thin, "PLA Basic"), (wide, "PETG Basic")])
        let shares = o.parts.map { $0.carried?.z ?? 0 }
        print("VERIFY laptop on two posts, N: \(shares) (statics \(98.1 / 3), \(98.1 * 2 / 3))")
        #expect(o.parts.map(\.id) == ["thin", "wide"])
        #expect(abs(shares[0] - 98.1 / 3) < 0.03 * 98.1)
        #expect(o.parts.map(\.material.name) == ["PLA", "PETG"])
    }

    /// A block standing on another, held at the bottom, pushed at the top: the two touch, so they are glued, and the push
    /// reaches the hold through the joint.
    @Test func bodiesThatTouchAreGlued() throws {
        let lower = try Self.block("lower", SIMD3(20, 20, 20), at: .zero)
        let upper = try Self.block("upper", SIMD3(20, 20, 20), at: SIMD3(0, 0, 20))
        let setup = StressSetup(body: "lower", held: [try Self.face(lower) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Self.face(upper) { $0.z > 40 - 1e-4 }], amount: 1, unit: .kilograms,
                                                    direction: .plusX)])
        let o = try StressRun.run(setup, bodies: [(lower, nil), (upper, nil)])
        #expect(o.parts.count == 2)
        #expect(o.glued >= 1)
        #expect(abs((o.parts[0].carried?.x ?? 0) + 9.81) < 0.05)
        #expect(o.margin.isFinite)
    }

    /// A body only touching what is held, with glue turned off, has nothing stopping it: the panel names it.
    @Test func withoutGlueAnUnheldBodyIsLoose() throws {
        let lower = try Self.block("lower", SIMD3(20, 20, 20), at: .zero)
        let upper = try Self.block("upper", SIMD3(20, 20, 20), at: SIMD3(0, 0, 20))
        var setup = StressSetup(body: "lower", held: [try Self.face(lower) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Self.face(upper) { $0.z > 40 - 1e-4 }], amount: 1, unit: .kilograms,
                                                    direction: .down)])
        setup.glueTouching = false
        #expect(throws: StressError.looseBody("Upper")) { try StressRun.run(setup, bodies: [(lower, nil), (upper, nil)]) }
    }

    /// Faces 0.15 mm apart (a printed clearance) do not touch: they are not glued.
    @Test func aClearanceGapIsNotGlued() throws {
        let lower = try Self.block("lower", SIMD3(20, 20, 20), at: .zero)
        let upper = try Self.block("upper", SIMD3(20, 20, 20), at: SIMD3(0, 0, 20.15))
        let setup = StressSetup(body: "lower", held: [try Self.face(lower) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Self.face(upper) { $0.z > 40.15 - 1e-4 }], amount: 1,
                                                    unit: .kilograms, direction: .down)])
        #expect(throws: StressError.looseBody("Upper")) { try StressRun.run(setup, bodies: [(lower, nil), (upper, nil)]) }
    }

    /// A body nobody named, glued to the tested one, joins the test (it may be what breaks); one apart stays out.
    @Test func aGluedBodyJoinsTheTest() throws {
        let lower = try Self.block("lower", SIMD3(20, 20, 20), at: .zero)
        let upper = try Self.block("upper", SIMD3(20, 20, 20), at: SIMD3(0, 0, 20))
        let apart = try Self.block("apart", SIMD3(10, 10, 10), at: SIMD3(100, 0, 0))
        let setup = StressSetup(body: "upper", held: [try Self.face(upper) { $0.z > 40 - 1e-4 }],
                                pushes: [StressPush(faces: [try Self.face(upper) { $0.x > 10 - 1e-4 }], amount: 1, unit: .kilograms,
                                                    direction: .down)])
        let o = try StressRun.run(setup, bodies: [(lower, nil), (upper, nil), (apart, nil)])
        #expect(Set(o.parts.map(\.id)) == ["upper", "lower"])
    }
}

extension StressRun {
    /// One body on its own, as the single-body tests above set it up.
    static func run(_ setup: StressSetup, body: KBody, filament: String?) throws -> StressOutcome {
        try run(setup, bodies: [(BodyResult(id: setup.body, name: setup.body, body: body), filament)])
    }
}

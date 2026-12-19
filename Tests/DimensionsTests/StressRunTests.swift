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
}

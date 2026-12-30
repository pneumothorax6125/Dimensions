// A body from the kernel, its held faces and its weights become a stress model, and the answer is the beam formula's in
// the body's own filament.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import simd
import CADCore
import CADKernel
import CADStress
import CKernel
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
        // PLA Basic V3.0: E 2580 MPa, ν 0.36. F L³ / (3 E I) = 1.52093 mm, plus shear F L / (κ G A) = 0.01241 mm.
        let formula = 1.53334
        let solver = Self.tip(o, atX: 50)
        print("VERIFY PLA cantilever in the app: formula \(formula), solver \(solver)")
        #expect(abs(solver - formula) < 0.03 * formula)
        #expect(o.material.name == "PLA")
    }

    /// A weight on one place of a long face ("3 kg, 100 mm from the wall") could not be said: it was spread over all of the face.
    static func spotted(at x: Double, width: Double = 8) throws -> (setup: StressSetup, body: KBody) {
        let (body, held, _) = try bar(100, 10, 10)
        let m = try body.tessellate()
        let top = (0..<m.triangleFace.count).first { t in
            (0..<3).allSatisfy { k in abs(Double(m.positions[Int(m.indices[3 * t + k]) * 3 + 2]) - 10) < 1e-4 }
        }!
        var setup = setup(held, m.faceNames[Int(m.triangleFace[top])], kg: 1)
        setup.pushes[0].spread = .spot
        setup.pushes[0].at = SIMD3(x, 0, 10)
        setup.pushes[0].width = width
        return (setup, body)
    }

    @Test func aWeightAtOnePlaceBendsByTheFormula() throws {
        for reach in [40.0, 60, 90] {
            let (setup, body) = try Self.spotted(at: reach - 50)
            let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
            // F a² (3 L − a) / (6 E I), plus the shear up to the weight, F a / (κ G A).
            let formula = 9.81 * reach * reach * (300 - reach) / (6 * 2580 * 833.333) + 9.81 * reach / (0.87 * 948.5 * 100)
            let solver = Self.tip(o, atX: 50)
            print("VERIFY a weight \(reach) mm from the wall: formula \(formula), solver \(solver)")
            #expect(abs(solver - formula) < 0.03 * formula, "\(solver) mm, \(formula) mm by hand")
        }
    }

    /// Pushed 1 mm at a place, that place moves 1 mm, not the middle of the whole face.
    @Test func aPushByADistanceAtOnePlaceMovesThatPlace() throws {
        var (setup, body) = try Self.spotted(at: 40)
        setup.pushes[0].unit = .millimeters
        setup.pushes[0].amount = 1
        let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
        let there = o.mesh.nodes.indices.filter { abs(o.mesh.nodes[$0].x - 40) < 2 && abs(o.mesh.nodes[$0].z - 10) < 1e-6 }
        let moved = -there.map { o.result.displacement[$0].z }.reduce(0, +) / Double(there.count)
        #expect(abs(moved - 1) < 0.04, "\(moved) mm")
    }

    @Test func aWeightBesideItsFaceIsSaid() throws {
        let (setup, body) = try Self.spotted(at: 80)
        #expect(throws: StressError.besideItsFace) { try StressRun.run(setup, body: body, filament: nil) }
    }

    @Test func aThinPlateIsNotTooStiff() throws {
        let (body, held, pushed) = try Self.bar(80, 20, 1.6)
        let o = try StressRun.run(Self.setup(held, pushed, kg: 0.02), body: body, filament: nil)
        // 0.1962 N on a 1.6 mm plate, 80 long: F L³ / (3 E I), I = 20 · 1.6³ / 12.
        let formula = 0.1962 * 80 * 80 * 80 / (3 * 2580 * (20 * 1.6 * 1.6 * 1.6 / 12))
        let solver = Self.tip(o, atX: 40)
        print("VERIFY thin plate in the app: formula \(formula), solver \(solver)")
        #expect(abs(solver - formula) < 0.05 * formula)
    }

    /// Fine gave a smaller margin than Normal for the same part: the margin went by the stress at the held face's edges,
    /// which grows as the mesh does. Away from the hold, both agree with the beam: 9.81 N · 100 mm · 5 / 833.33 = 5.89 MPa,
    /// PLA's 35 MPa over that 5.9×.
    @Test func theMarginIsTheSameOnNormalAndFine() throws {
        let (body, held, pushed) = try Self.bar(100, 10, 10)
        var margins: [Double] = []
        for size in [MeshSizeChoice.normal, .fine] {
            var setup = Self.setup(held, pushed, kg: 1)
            setup.size = size
            let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
            print("VERIFY PLA cantilever margin on \(size): \(o.margin), stress where held \(o.parts[0].heldStress) MPa")
            margins.append(o.margin)
            // The spike at the hold is kept apart, above what the margin goes by.
            #expect(o.parts[0].heldStress > 35 / o.margin)
        }
        let beam = 35 / (9.80665 * 100 * 5 / (10.0 * 1000 / 12))
        #expect(abs(margins[1] - margins[0]) < 0.10 * margins[0], "\(margins)")
        #expect(margins.allSatisfy { abs($0 - beam) < 0.12 * beam }, "\(margins) against \(beam)")
    }

    /// The same for the layers: an upright column pushed sideways pulls its layers apart at the root, 5.89 MPa by the beam,
    /// PLA's 31 MPa across the layers over that 5.3×.
    @Test func theLayerMarginIsTheSameOnNormalAndFine() throws {
        let body = try KBody.primitive(.box(width: 10, length: 10, height: 100), on: .xy, featureID: "bar")
        let m = try body.tessellate()
        func face(atZ z: Double) -> String {
            let t = (0..<m.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in abs(Double(m.positions[Int(m.indices[3 * t + k]) * 3 + 2]) - z) < 1e-4 }
            }!
            return m.faceNames[Int(m.triangleFace[t])]
        }
        var margins: [Double] = []
        for size in [MeshSizeChoice.normal, .fine] {
            var setup = StressSetup(body: "bar", held: [FaceRef(body: "bar", face: face(atZ: 0))],
                                    pushes: [StressPush(faces: [FaceRef(body: "bar", face: face(atZ: 100))], amount: 1,
                                                        unit: .kilograms, direction: .plusX)])
            setup.size = size
            // Printed standing up, as modelled (the export would lay it down).
            let o = try StressRun.run(setup, body: body, filament: "PLA Basic", up: SIMD3(0, 0, 1))
            print("VERIFY PLA column layer margin on \(size): \(o.layerMargin)")
            margins.append(o.layerMargin)
        }
        let beam = 31 / (9.80665 * 100 * 5 / (10.0 * 1000 / 12))
        #expect(abs(margins[1] - margins[0]) < 0.10 * margins[0], "\(margins)")
        #expect(margins.allSatisfy { abs($0 - beam) < 0.12 * beam }, "\(margins) against \(beam)")
    }

    /// A wall hook lying on its back pulls the plate's infill along the way it is built up. Bambu Studio's usual infill, a grid, is
    /// upright walls: pulled that way it carries with all of its 15 %, where the test counted 2 % and said a sound hook may break.
    @Test func gridInfillPulledUpwardsCarriesWithAllOfIt() throws {
        let body = try KBody.primitive(.box(width: 20, length: 20, height: 40), on: .xy, featureID: "bar")
        let m = try body.tessellate()
        func face(atZ z: Double) -> String {
            let t = (0..<m.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in abs(Double(m.positions[Int(m.indices[3 * t + k]) * 3 + 2]) - z) < 1e-4 }
            }!
            return m.faceNames[Int(m.triangleFace[t])]
        }
        let setup = StressSetup(body: "bar", held: [FaceRef(body: "bar", face: face(atZ: 0))],
                                pushes: [StressPush(faces: [FaceRef(body: "bar", face: face(atZ: 40))], amount: 100, unit: .newtons, direction: .up)])
        let o = try StressRun.run(setup, bodies: [(BodyResult(id: "bar", name: "bar", body: body), "PLA Basic")],
                                  layersUp: ["bar": SIMD3(0, 0, 1)], bed: SIMD3(180, 180, 180), fill: PrintFill(nil))
        // How fast it stretches along its middle, away from the ends (the line of best fit through the nodes there).
        let middle = o.mesh.nodes.indices.filter { (12...28).contains(o.mesh.nodes[$0].z) }
        let z = middle.map { o.mesh.nodes[$0].z }, u = middle.map { o.result.displacement[$0].z }, n = Double(middle.count)
        let (mz, mu) = (z.reduce(0, +) / n, u.reduce(0, +) / n)
        let strain = zip(z, u).reduce(0) { $0 + ($1.0 - mz) * ($1.1 - mu) } / z.reduce(0) { $0 + ($1 - mz) * ($1 - mz) }
        // Two walls of 0.42 mm round it and 15 % inside: F / (E A share).
        let inside = 18.32 * 18.32 / 400, share = 1 - inside + 0.15 * inside
        let formula = 100 / (2580 * 400 * share)
        print("VERIFY infill pulled upwards: formula \(formula), solver \(strain)")
        #expect(abs(strain - formula) < 0.05 * formula)
    }

    /// TPU gives an answer about bending: right by the beam formula while it bends little, and owning up when it bends a lot.
    @Test func tpuBendsByTheFormulaAndSaysWhenItCantTell() throws {
        let (body, held, pushed) = try Self.bar(60, 10, 10)
        let o = try StressRun.run(Self.setup(held, pushed, kg: 0.05), body: body, filament: "TPU 95A")
        // F L³ / (3 E I) + F L / (κ G A), with E 67 MPa and ν 0.45.
        let f = 0.05 * 9.80665, formula = f * 216_000 / (3 * 67 * 10_000 / 12) + f * 60 / (5.0 / 6 * 67 / 2.9 * 100)
        #expect(abs(Self.tip(o, atX: 30) - formula) < 0.04 * formula, "\(Self.tip(o, atX: 30)) against \(formula)")
        let light = StressPanel.answer(o, longTerm: false)
        #expect(light.verdict == "Keeps its shape" && light.value == "0.6 mm" && light.tone == .good, "\(light)")
        #expect(StressPanel.estimateLine(o).contains("TPU differs a lot between makes"))

        let heavy = try StressPanel.answer(StressRun.run(Self.setup(held, pushed, kg: 1), body: body, filament: "TPU 95A"), longTerm: false)
        // Followed as it bends, so it says how far. (The straight line says 12.4 mm.)
        #expect(heavy.verdict == "Bends a lot" && heavy.value == "12 mm" && heavy.tone == .caution, "\(heavy)")
        #expect(!heavy.line.contains("further than this test can work out"))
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
        // Both by the stress away from where it is held fast (the face at x = -50; see `StressModel.heldZone`).
        let zone = StressModel(mesh: o.mesh, material: o.material, holds: [Hold(nodes: .points { $0.x < -50 + 1e-9 }, axes: .all)],
                               pushes: []).heldZone()
        let all = 0..<o.mesh.nodes.count
        #expect(abs(o.margin - 35 / o.result.peak({ o.material.equivalent($0) }, nodes: all, outside: zone).away) < 1e-12)
        let up = o.parts[0].layersUp
        let demand = o.result.peak({ StressRun.layerDemand($0, up: up) }, nodes: all, outside: zone).away
        #expect(demand > 0)
        #expect(abs(o.layerMargin - 31 / demand) < 1e-9)
        #expect(!o.bendsTooFar)
    }

    // MARK: the layers, as the part will print (DIM-16)

    /// A face of `body` all of whose points have coordinate `axis` at `value`.
    static func face(of body: KBody, axis: Int, at value: Double) throws -> String {
        let m = try body.tessellate()
        let t = (0..<m.triangleFace.count).first { t in
            (0..<3).allSatisfy { k in abs(Double(m.positions[Int(m.indices[3 * t + k]) * 3 + axis]) - value) < 1e-4 }
        }!
        return m.faceNames[Int(m.triangleFace[t])]
    }

    /// Tension across the layers and sliding along them both count: √(σn⁺² + τ²), with n the layers' normal.
    @Test func theLayerDemandTakesTensionAndSliding() {
        let z = SIMD3<Double>(0, 0, 1), x = SIMD3<Double>(1, 0, 0)
        let pull = StressTensor(xx: 0, yy: 0, zz: 5, xy: 0, yz: 0, zx: 0)
        #expect(abs(StressRun.layerDemand(pull, up: z) - 5) < 1e-12)
        #expect(StressRun.layerDemand(pull, up: x) < 1e-12, "pulled along the layers, not across them")
        let squeeze = StressTensor(xx: 0, yy: 0, zz: -5, xy: 0, yz: 0, zx: 0)
        #expect(StressRun.layerDemand(squeeze, up: z) < 1e-12, "pressing layers together doesn't split them")
        let slide = StressTensor(xx: 0, yy: 0, zz: 0, xy: 0, yz: 0, zx: 2)
        #expect(abs(StressRun.layerDemand(slide, up: z) - 2) < 1e-12)
        let both = StressTensor(xx: 0, yy: 0, zz: 3, xy: 0, yz: 4, zx: 0)
        #expect(abs(StressRun.layerDemand(both, up: z) - 5) < 1e-12)
    }

    /// The layers were always taken as model Z. A bar bent about Y, printed standing on its end (layers across its length),
    /// splits at the root by the beam stress; printed as modelled only sliding along the layers is left.
    @Test func theLayersFollowThePrintDirection() throws {
        let (body, held, pushed) = try Self.bar(100, 10, 10)
        let standing = try StressRun.run(Self.setup(held, pushed, kg: 1), body: body, filament: "PLA Basic", up: SIMD3(1, 0, 0))
        let flat = try StressRun.run(Self.setup(held, pushed, kg: 1), body: body, filament: "PLA Basic", up: SIMD3(0, 0, 1))
        let beam = 35 / (9.80665 * 100 * 5 / (10.0 * 1000 / 12))
        print("VERIFY layers across the bend: \(standing.layerMargin) against \(beam); along it: \(flat.layerMargin)")
        #expect(abs(standing.layerMargin - beam) < 0.12 * beam)
        #expect(flat.layerMargin > 10 * standing.layerMargin)
    }

    /// The export lays a plate thin in X on its big side, so it prints with its layers across X: pulled along X, the
    /// layers carry the whole pull, F / A. Taken as model Z, nothing pulled them apart (∞).
    @Test func theLayersAreTakenAsTheExportLaysThePart() throws {
        let body = try KBody.primitive(.box(width: 4, length: 40, height: 40), on: .xy, featureID: "bar")
        let setup = StressSetup(body: "bar", held: [FaceRef(body: "bar", face: try Self.face(of: body, axis: 0, at: -2))],
                                pushes: [StressPush(faces: [FaceRef(body: "bar", face: try Self.face(of: body, axis: 0, at: 2))],
                                                    amount: 10, unit: .kilograms, direction: .plusX)])
        let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
        let pull = 10 * 9.80665 / (40 * 40)
        print("VERIFY plate printed on its side: layer margin \(o.layerMargin) against \(31 / pull), up \(o.parts[0].layersUp)")
        #expect(abs(abs(o.parts[0].layersUp.x) - 1) < 1e-12)
        #expect(abs(o.layerMargin - 31 / pull) < 0.15 * 31 / pull)
        #expect(StressPanel.printWayLine(up: o.parts[0].layersUp).contains("on its side"))
    }

    /// A short tab printed flat and pushed down: only sliding along the layers works them, 1.5 F / A at the middle by the
    /// beam's shear. Only tension across the layers was checked, so its layer margin came out very large.
    @Test func aShortTabSlidesAlongItsLayers() throws {
        let body = try KBody.primitive(.box(width: 20, length: 20, height: 4), on: .xy, featureID: "bar")
        let setup = StressSetup(body: "bar", held: [FaceRef(body: "bar", face: try Self.face(of: body, axis: 0, at: -10))],
                                pushes: [StressPush(faces: [FaceRef(body: "bar", face: try Self.face(of: body, axis: 0, at: 10))],
                                                    amount: 10, unit: .kilograms, direction: .down)])
        let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
        let shear = 1.5 * 10 * 9.80665 / (20 * 4)
        print("VERIFY short tab: layer margin \(o.layerMargin) against \(35 / shear) by its shear, solid \(o.margin)")
        #expect(o.parts[0].layersUp == SIMD3(0, 0, 1))
        // Tension across the layers alone, as before: the slide must bring the margin down below it.
        let zone = StressModel(mesh: o.mesh, material: o.material, holds: [Hold(nodes: .points { $0.x < -10 + 1e-9 }, axes: .all)],
                               pushes: []).heldZone()
        let tensionOnly = 35 / o.result.peak({ max($0.zz, 0) }, nodes: 0..<o.mesh.nodes.count, outside: zone).away
        print("VERIFY short tab, tension across the layers alone: \(tensionOnly)")
        #expect(o.layerMargin < 0.9 * tensionOnly)
        #expect(o.layerMargin < 1.5 * 35 / shear)
        // Below the beam's shear figure: the peak sits near the ends, where the slide meets the local pull (7.5× here).
        #expect(o.layerMargin > 0.3 * 35 / shear)
    }

    // MARK: finer where the stress is high (DIM-17)

    /// A 200 × 100 × 2 plate with a 10 mm hole in its middle, held at one end and pulled at the other, 10 MPa on the gross
    /// section: the hole triples it at its edge (Heywood, 3.03 on the gross for d/W = 0.1). Neither held nor pushed, the
    /// hole got no finer mesh, and its peak came out low.
    @Test(arguments: [MeshSizeChoice.normal, .fine])
    func aHoleFarFromHoldAndLoadGetsItsPeak(size: MeshSizeChoice) throws {
        let plate = try KBody.primitive(.box(width: 200, length: 100, height: 2), on: .xy, featureID: "bar")
        let hole = try KBody.primitive(.cylinder(diameter: 10, height: 2), on: .xy, featureID: "hole")
        let body = try plate.boolean(hole, SK_CUT)
        var setup = StressSetup(body: "bar", held: [FaceRef(body: "bar", face: try Self.face(of: body, axis: 0, at: -100))],
                                pushes: [StressPush(faces: [FaceRef(body: "bar", face: try Self.face(of: body, axis: 0, at: 100))],
                                                    amount: 10 * 200 / 9.80665, unit: .kilograms, direction: .plusX)])
        setup.size = size
        let o = try StressRun.run(setup, body: body, filament: "PLA Basic", up: SIMD3(0, 0, 1))
        let peak = 35 / o.margin  // PLA Basic's strength along the layers
        print("VERIFY plate with a hole on \(size): peak \(peak) MPa against 30.3, \(o.mesh.elements.count) elements")
        #expect(abs(peak - 30.3) < 0.06 * 30.3)
    }

    @Test func thePrintWayIsSaidPlainly() {
        #expect(StressPanel.printWayLine(up: SIMD3(0, 0, 1)).contains("as modelled"))
        #expect(StressPanel.printWayLine(up: SIMD3(0, 0, -1)).contains("upside down"))
        #expect(StressPanel.printWayLine(up: SIMD3(0, -1, 0)).contains("on its side"))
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

    /// The glue holds touching faces every way, so a block resting on another and pulled up stayed on: a real resting joint
    /// lets go. The joint is now said to be pulled apart; pushed down onto it, it is not.
    @Test(arguments: [StressPush.Direction.up, .down])
    func aRestingJointPulledApartIsSaid(direction: StressPush.Direction) throws {
        let lower = try Self.block("lower", SIMD3(20, 20, 20), at: .zero)
        let upper = try Self.block("upper", SIMD3(20, 20, 10), at: SIMD3(0, 0, 20))
        let setup = StressSetup(body: "lower", held: [try Self.face(lower) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Self.face(upper) { $0.z > 30 - 1e-4 }], amount: 1, unit: .kilograms,
                                                    direction: direction)])
        let o = try StressRun.run(setup, bodies: [(lower, nil), (upper, nil)])
        print("VERIFY resting joint pushed \(direction): pulled apart \(o.pulledApart.map { "\($0.a)–\($0.b) \($0.newtons) N" })")
        if direction == .up {
            let joint = try #require(o.pulledApart.first)
            #expect(Set([joint.a, joint.b]) == ["Lower", "Upper"])
            #expect(abs(joint.newtons - 9.81) < 0.2 * 9.81, "the whole pull goes through the joint")
            #expect(StressPanel.pulledApartLine(joint.a, joint.b).contains("only holds if glued or screwed"))
        } else {
            #expect(o.pulledApart.isEmpty)
        }
    }

    // MARK: smaller refinements (DIM-19)

    /// Printed PLA is stronger squeezed than pulled; von Mises has no sign, so a squeezed spot was judged as if pulled.
    @Test func plaIsStrongerSqueezedThanPulled() {
        let pla = PrintMaterial.forFilament(line: "PLA Basic")!, petg = PrintMaterial.forFilament(line: "PETG Basic")!
        let pull = StressTensor(xx: 10, yy: 0, zz: 0, xy: 0, yz: 0, zx: 0)
        let squeeze = StressTensor(xx: -10, yy: 0, zz: 0, xy: 0, yz: 0, zx: 0)
        let both = StressTensor(xx: 10, yy: 10, zz: 0, xy: 0, yz: 0, zx: 0)
        #expect(abs(pla.equivalent(pull) - 10) < 1e-9)
        #expect(abs(pla.equivalent(squeeze) - 10 / 1.5) < 1e-9)
        #expect(pla.equivalent(both) > 10, "pulled two ways at a notch, brittle PLA is judged harder than von Mises does")
        #expect(abs(petg.equivalent(squeeze) - 10) < 1e-9, "PETG gives way the same either way: von Mises")
        #expect(abs(petg.equivalent(both) - both.vonMises) < 1e-9)
    }

    /// A short PLA column squeezed from the top lasts half as much again as pulled; in PETG the same.
    @Test(arguments: ["PLA Basic", "PETG Basic"])
    func aSqueezedColumnIsCredited(filament: String) throws {
        let body = try KBody.primitive(.box(width: 10, length: 10, height: 20), on: .xy, featureID: "bar")
        func run(_ direction: StressPush.Direction) throws -> Double {
            var setup = StressSetup(body: "bar", held: [FaceRef(body: "bar", face: try Self.face(of: body, axis: 2, at: 0))],
                                    pushes: [StressPush(faces: [FaceRef(body: "bar", face: try Self.face(of: body, axis: 2, at: 20))],
                                                        amount: 50, unit: .kilograms, direction: direction)])
            setup.size = .coarse  // one pass: the suite runs many tests side by side
            return try StressRun.run(setup, body: body, filament: filament, up: SIMD3(0, 0, 1)).margin
        }
        let squeezed = try run(.down), pulled = try run(.up)
        print("VERIFY \(filament) column: squeezed \(squeezed), pulled \(pulled)")
        #expect(abs(squeezed / pulled - (filament.hasPrefix("PLA") ? 1.5 : 1)) < 0.1)
    }

    /// "Bends a lot" went by all the bodies together: a thin arm on a big base could bend far past 5 % of its own size.
    @Test func aThinArmOnABigBaseThatBendsIsSaid() throws {
        let base = try Self.block("base", SIMD3(100, 100, 20), at: .zero)
        let arm = try Self.block("arm", SIMD3(4, 4, 60), at: SIMD3(0, 0, 20))
        var setup = StressSetup(body: "base", held: [try Self.face(base) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Self.face(arm) { $0.z > 80 - 1e-4 }], amount: 4, unit: .newtons,
                                                    direction: .plusX)])
        setup.size = .coarse
        let o = try StressRun.run(setup, bodies: [(base, "PLA Basic"), (arm, "PLA Basic")])
        print("VERIFY thin arm on a big base: moves \(o.result.maxDisplacement) mm, all together \(o.diagonal) mm")
        #expect(o.result.maxDisplacement < 0.05 * o.diagonal, "under 5 % of the two together")
        #expect(o.bendsTooFar)
    }

    /// A stiff weight on two posts nudged sideways: sitting `height` above where it rests, the nudge tips it, pressing the
    /// far post down and lifting the near one by F h / d (d = 40 mm between the posts' middles). Its height was ignored.
    @Test func aStiffWeightSetHighTipsOnASidewaysPush() throws {
        let thin = try Self.block("thin", SIMD3(10, 10, 50), at: .zero)
        let wide = try Self.block("wide", SIMD3(20, 10, 50), at: SIMD3(40, 0, 0))
        let tops = [try Self.face(thin) { $0.z > 50 - 1e-4 }, try Self.face(wide) { $0.z > 50 - 1e-4 }]
        func upward(height: Double) throws -> [Double] {
            var push = StressPush(faces: tops, amount: 1, unit: .kilograms, direction: .plusX, spread: .stiff)
            push.height = height
            var setup = StressSetup(body: "thin", held: [try Self.face(thin) { $0.z < 1e-4 }, try Self.face(wide) { $0.z < 1e-4 }],
                                    pushes: [push])
            setup.size = .coarse
            return try StressRun.run(setup, bodies: [(thin, "PLA Basic"), (wide, "PLA Basic")]).parts.map { $0.carried?.z ?? 0 }
        }
        // Set at the tops, the nudge already tips a little (the stiff top makes a frame of the posts). Raised 45 mm it tips by
        // F h more, taken mostly as push and pull in the posts (F h / 40 if they couldn't bend; by their stiffnesses, about
        // 78 % of the turn goes that way and the rest into bending them).
        let low = try upward(height: 0), high = try upward(height: 45)
        let extra = zip(high, low).map { $0 - $1 }
        let tip = 9.81 * 45 / 40
        print("VERIFY stiff weight nudged: posts push back \(low) N up at the tops, \(high) N 45 mm up; extra \(extra), by hand ∓\(tip) rigid")
        #expect(extra[1] > 0.6 * tip && extra[1] < 1.0 * tip, "the far post is pressed harder")
        #expect(extra[0] < -0.6 * tip && extra[0] > -1.0 * tip, "the near one lifted")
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

    /// Two blocks joined where they only meet edge to edge can't be meshed at any detail. The panel said "set Detail to Coarse", which never
    /// helped, and Print called the shape fine.
    @Test @MainActor func aBodyThatOnlyTouchesItselfAlongALineIsNamed() throws {
        func box(_ x: Double, _ y: Double) throws -> KBody {
            try KBody.primitive(.box(width: 20, length: 20, height: 20), on: .xy, featureID: "b\(Int(x))").translated(SIMD3(x, y, 0))
        }
        let edgeToEdge = try box(0, 0).boolean(try box(20, 20), SK_FUSE)
        let overlapping = try box(0, 0).boolean(try box(19, 19), SK_FUSE)
        #expect(try StressRun.surface(of: edgeToEdge).surface.pinch != nil)
        #expect(try StressRun.surface(of: overlapping).surface.pinch == nil)
        #expect(try StressRun.surface(of: try Self.bar(100, 10, 10).body).surface.pinch == nil)

        let body = BodyResult(id: "b", name: "Holder", body: edgeToEdge)
        let setup = StressSetup(body: "b", held: [try Self.face(body) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Self.face(body) { $0.z > 20 - 1e-4 }], amount: 1, unit: .kilograms, direction: .down)])
        #expect(throws: StressError.touchesItself("Holder")) { try StressRun.run(setup, bodies: [(body, nil)]) }
        #expect(!StressPanel.message(for: StressError.touchesItself("Holder")).contains("Coarse"))
        #expect(!DesignChecker.bodyData(id: "b", edgeToEdge, mesh: try edgeToEdge.tessellate()).valid)
        #expect(DesignChecker.bodyData(id: "b", overlapping, mesh: try overlapping.tessellate()).valid)
    }

    /// Faces 0.15 mm apart (a printed clearance) are not glued: pushed down the upper block comes to rest on the lower one, pulled up it is loose.
    @Test func aClearanceGapIsNotGlued() throws {
        let lower = try Self.block("lower", SIMD3(20, 20, 20), at: .zero)
        let upper = try Self.block("upper", SIMD3(20, 20, 20), at: SIMD3(0, 0, 20.15))
        func setup(_ direction: StressPush.Direction) throws -> StressSetup {
            StressSetup(body: "lower", held: [try Self.face(lower) { $0.z < 1e-4 }],
                        pushes: [StressPush(faces: [try Self.face(upper) { $0.z > 40.15 - 1e-4 }], amount: 1, unit: .kilograms, direction: direction)])
        }
        #expect(try StressRun.run(setup(.down), bodies: [(lower, nil), (upper, nil)]).glued == 0)
        #expect(throws: StressError.self) { try StressRun.run(setup(.up), bodies: [(lower, nil), (upper, nil)]) }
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

    // MARK: threads

    /// A screw in a nut, threaded as the paper towel holder's poles are: the screw an 11.2 mm circle 0.8 mm off the axis,
    /// twisted about it (`turns` over its 19 mm); the nut a 30 mm round with the same thread cut 0.3 mm larger
    /// (`threadedBore`) or a plain round hole 0.3 mm larger. The two touch nowhere. The screw is held at the bottom, the
    /// nut pushed down (1 kg) on its top.
    static func screwInNut(turns: Double, threadedBore: Bool = true, size: MeshSizeChoice = .normal)
        -> (doc: CADDocument, setup: StressSetup) {
        func circle(_ x: Double, _ r: Double) -> Sketch {
            var s = Sketch()
            _ = s.addCircle(center: SketchSnap(SIMD2(x, 0)), through: SketchSnap(SIMD2(x + r, 0)))
            return s
        }
        let whole = [ProfileRef(curves: [], hintU: 0, hintV: 0)]
        func twist(_ sketch: FeatureID, _ op: BodyOperation, _ target: FeatureID?) -> TwistSweepFeature {
            TwistSweepFeature(sketch: sketch, profiles: whole, distance: "19 mm", endAngle: "\(turns * 360) deg",
                              pivotU: "0 mm", pivotV: "0 mm", operation: op, target: target)
        }
        var d = CADDocument()
        d.bodyNames = ["screw": "Screw", "nut": "Nut"]
        d.features = [
            Feature(id: "rodSk", name: "Rod", .sketch(SketchFeature(plane: .xy, sketch: circle(0.8, 11.2)))),
            Feature(id: "screw", name: "Screw", .twistSweep(twist("rodSk", .newBody, nil))),
            Feature(id: "nutSk", name: "Nut outline", .sketch(SketchFeature(plane: .xy, sketch: circle(0, 15)))),
            Feature(id: "nut", name: "Nut", .extrude(ExtrudeFeature(sketch: "nutSk", profiles: whole, extent: .distance("19 mm")))),
            Feature(id: "boreSk", name: "Bore", .sketch(SketchFeature(plane: .xy, sketch: circle(threadedBore ? 0.8 : 0, 11.5)))),
            threadedBore ? Feature(id: "bore", name: "Thread", .twistSweep(twist("boreSk", .cut, "nut")))
                : Feature(id: "bore", name: "Hole", .extrude(ExtrudeFeature(sketch: "boreSk", profiles: whole, extent: .distance("19 mm"),
                                                                           operation: .cut, target: "nut"))),
        ]
        var setup = StressSetup(body: "screw", held: [FaceRef(body: "screw", face: "screw.start")],
                                pushes: [StressPush(faces: [FaceRef(body: "nut", face: "nut.end")], amount: 1, unit: .kilograms,
                                                    direction: .down)])
        setup.size = size
        return (d, setup)
    }

    static func built(_ doc: CADDocument) throws -> [(body: BodyResult, filament: String?)] {
        let r = Regenerator.regenerate(doc)
        #expect(r.errors.isEmpty, "\(r.errors)")
        return r.bodies.map { ($0, nil) }
    }

    /// A twisted thread is some 30,000 thin curved triangles: Netgen meshed on for minutes (the towel holder's lower pole) or
    /// gave up on the bore ("the surface is not closed"). The test untwists it and is done in seconds, and says so.
    @Test func aTwistedThreadIsMeshedStraightInSeconds() throws {
        let (doc, setup) = Self.screwInNut(turns: 3.8)
        let bodies = try Self.built(doc)
        let ticket = MeshTicket()
        // Twisted, it was still at it when stopped (minutes); straight, about 17 s on its own in a debug build, most of it
        // solving, but up to nearly 170 s when every test runs beside it. So the time says little: `threadsStraight` is what
        // shows it took the straight way, and the stop is only there so a twisted mesh ends the test instead of hanging it.
        DispatchQueue.global().asyncAfter(deadline: .now() + 400) { ticket.cancel() }
        let began = Date()
        let o = try StressRun.run(setup, document: doc, bodies: bodies, ticket: ticket)
        print("VERIFY twisted screw in nut at Normal: \(Date().timeIntervalSince(began)) s, \(o.mesh.elements.count) elements")
        #expect(o.threadsStraight)
        #expect(o.parts.map(\.id) == ["screw", "nut"])
        // The part itself keeps its twist.
        guard case .twistSweep(let t) = doc.features[1].kind else { Issue.record("not a twist sweep"); return }
        #expect(t.endAngle != t.startAngle)
    }

    /// The nut touches the screw nowhere: it sits 0.3 mm off it, on the thread. The thread holds it, so it is glued there
    /// and carries the weight to the screw's hold.
    @Test func aThreadIsGluedIntoItsBoreAcrossTheClearance() throws {
        let (doc, setup) = Self.screwInNut(turns: 0, size: .coarse)
        let o = try StressRun.run(setup, document: doc, bodies: try Self.built(doc))
        #expect(o.parts.map(\.id) == ["screw", "nut"])
        #expect(o.glued >= 1)
        #expect(abs((o.parts[0].carried?.z ?? 0) - 9.81) < 0.05, "\(String(describing: o.parts[0].carried))")
        #expect(!o.threadsStraight, "nothing twists")
    }

    /// "Into the face" on a face that goes all the way round (a whole shaft) took the sum of its normals, which is all but
    /// zero, and pushed the full weight along whatever was left of it: a direction made by the mesh, not the part.
    @Test func intoAFaceThatGoesAllTheWayRoundIsRefused() throws {
        let body = try KBody.primitive(.cylinder(diameter: 20, height: 40), on: .xy, featureID: "bar")
        let m = try body.tessellate()
        func face(_ test: ([SIMD3<Double>]) -> Bool) -> String {
            let t = (0..<m.triangleFace.count).first { t in
                test((0..<3).map { k in
                    let i = Int(m.indices[3 * t + k]) * 3
                    return SIMD3(Double(m.positions[i]), Double(m.positions[i + 1]), Double(m.positions[i + 2]))
                })
            }!
            return m.faceNames[Int(m.triangleFace[t])]
        }
        let bottom = face { $0.allSatisfy { abs($0.z) < 1e-4 } }
        let side = face { p in
            p.allSatisfy { abs(simd_length(SIMD2($0.x, $0.y)) - 10) < 1e-3 } && p.map(\.z).max()! - p.map(\.z).min()! > 1
        }
        var setup = Self.setup(bottom, side, kg: 1)
        setup.pushes[0].direction = .intoFace
        setup.size = .coarse
        #expect(throws: StressError.goesAllRound) { try StressRun.run(setup, body: body, filament: "PLA Basic") }
    }

    /// A lug: a 80 × 20 × 2 strip held at one end, a 10 mm hole 20 mm from the other, pulled through the hole with 100 N
    /// toward that end as a pin would. The pin presses only on the near half of the hole; spread over the whole hole (the
    /// far half pulled toward the load) the edge of the hole came out far too calm. Peterson's chart for a pin-loaded lug
    /// (close-fitting pin, d/W = 0.5, end h/d ≥ 1) gives about 2.2 × the net-section stress P / ((W − d) t) = 5 MPa.
    static func lug() throws -> (body: KBody, held: String, hole: String) {
        let strip = try KBody.primitive(.box(width: 80, length: 20, height: 2), on: .xy, featureID: "bar")
        let pin = try KBody.primitive(.cylinder(diameter: 10, height: 2), on: .xy, featureID: "pin").translated(SIMD3(20, 0, 0))
        let body = try strip.boolean(pin, SK_CUT)
        let m = try body.tessellate()
        func face(_ test: (SIMD3<Double>) -> Bool) -> String {
            let t = (0..<m.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in
                    let i = Int(m.indices[3 * t + k]) * 3
                    return test(SIMD3(Double(m.positions[i]), Double(m.positions[i + 1]), Double(m.positions[i + 2])))
                }
            }!
            return m.faceNames[Int(m.triangleFace[t])]
        }
        return (body, face { abs($0.x + 40) < 1e-4 }, face { abs(simd_length(SIMD2($0.x - 20, $0.y)) - 5) < 1e-3 })
    }

    @Test(arguments: [StressPush.Spread.even, .stiff])
    func aPinPressesOnTheNearSideOfItsHole(spread: StressPush.Spread) throws {
        let (body, held, hole) = try Self.lug()
        var setup = StressSetup(body: "bar", held: [FaceRef(body: "bar", face: held)],
                                pushes: [StressPush(faces: [FaceRef(body: "bar", face: hole)], amount: 100, unit: .newtons,
                                                    direction: .plusX, spread: spread)])
        setup.size = .fine
        let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
        // The pull along the strip at the hole's edge, beside the hole (where a lug breaks), over the net section's 5 MPa.
        let edge = o.mesh.nodes.indices.filter { abs(simd_length(SIMD2(o.mesh.nodes[$0].x - 20, o.mesh.nodes[$0].y)) - 5) < 0.02 }
        let peak = edge.map { o.result.nodeStress[$0].xx }.max() ?? 0
        let kt = peak / 5
        print("VERIFY pin-loaded lug, \(spread): hole-edge peak \(peak) MPa, Ktn \(kt) (Peterson about 2.2)")
        #expect(simd_distance(o.result.applied, SIMD3(100, 0, 0)) < 1e-6, "the whole 100 N, no more, no less")
        #expect(kt > 1.8 && kt < 2.8, "Ktn \(kt)")
    }

    /// A threaded screw in a plain hole 0.3 mm larger is not screwed in: only thread to thread counts.
    @Test func aThreadInAPlainHoleIsNotGlued() throws {
        let (doc, setup) = Self.screwInNut(turns: 0, threadedBore: false, size: .coarse)
        #expect(throws: StressError.looseBody("Nut")) { try StressRun.run(setup, document: doc, bodies: try Self.built(doc)) }
    }
}

extension StressRun {
    /// One body on its own, as the single-body tests above set it up.
    static func run(_ setup: StressSetup, body: KBody, filament: String?, up: SIMD3<Double>? = nil) throws -> StressOutcome {
        try run(setup, bodies: [(BodyResult(id: setup.body, name: setup.body, body: body), filament)],
                layersUp: up.map { [setup.body: $0] } ?? [:], bed: SIMD3(180, 180, 180))
    }
}

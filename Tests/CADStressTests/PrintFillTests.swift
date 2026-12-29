// A printed part tested as it prints: solid walls and top and bottom layers round a sparse infill. Checked against the beam
// formula for a hollow and a filled box beam, and against CalculiX on a beam really modelled hollow.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CKernel
import Testing
import simd
@testable import CADStress

@Suite struct PrintFillTests {
    private static let up = SIMD3<Double>(0, 0, 1)

    /// A box beam along x held at x-, pushed down at x+ with 10 N.
    private func beam(_ size: SIMD3<Double>, mesh h: Double, fill: PrintFill?) throws -> StressModel {
        let (surface, names) = TestShapes.box(size)
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: h)
        let face = { (n: String) in UInt32(m.faceNames.firstIndex(of: n)!) }
        var model = StressModel(mesh: m, material: .steelForTests, holds: [Hold(nodes: .faces([face("x-")]), axes: .all)],
                                pushes: [.force(faces: [face("x+")], total: SIMD3(0, 0, -10))])
        if let fill { model.fill = fill.moments(m, up: Self.up) }
        return model
    }

    /// How far a box beam's end goes down, by Timoshenko: walls and top and bottom of full plastic, `core` of it inside.
    private func sag(_ s: SIMD3<Double>, _ f: PrintFill, material m: PrintMaterial) -> Double {
        let (b, h) = (s.y, s.z), (bi, hi) = (b - 2 * f.walls, h - f.top - f.bottom)
        let inertia = b * h * h * h / 12 - (1 - f.core) * bi * hi * hi * hi / 12
        let web = 2 * f.walls * h + f.core * bi * h  // what carries the shear
        let g = m.youngsModulus / (2 * (1 + m.poisson))
        return 10 * s.x * s.x * s.x / (3 * m.youngsModulus * inertia) + 10 * s.x / (g * web)
    }

    @Test(arguments: [0, 0.2, 0.4, 0.6]) func aBoxBeamBendsAsTheFormulaSays(infill: Double) throws {
        let size = SIMD3<Double>(150, 20, 16)
        let fill = PrintFill(wallLoops: 4, lineWidth: 0.42, top: 1.2, bottom: 1.2, infill: infill)
        let model = try beam(size, mesh: 6, fill: fill)
        let bend = try StressSolver.solve(model).maxDisplacement
        let formula = sag(size, fill, material: model.material)
        print("FILL \(Int(infill * 100)) %: formula \(formula), solver \(bend), \((bend / formula - 1) * 100) % apart")
        #expect(abs(bend / formula - 1) < 0.05)
    }

    /// A grid's lines lie at 45° on the bed. A bar lying along one family of them is stretched by its walls and by that family's half of the
    /// infill, where the test counted 2 % and so called a hook printed on its side weaker than one on its back.
    @Test func aGridCarriesAlongItsLines() throws {
        let size = SIMD3<Double>(80, 20, 20)
        var fill = PrintFill(wallLoops: 2, lineWidth: 0.42, top: 0.84, bottom: 0.84, infill: 0.3)
        fill.uprightInfill = true
        /// How far its end moves, pulled along itself, lying at this angle on the bed.
        func stretch(at degrees: Double) throws -> Double {
            var model = try beam(size, mesh: 6, fill: nil)
            let turn = simd_quatd(angle: degrees * .pi / 180, axis: Self.up)
            model.mesh.nodes = model.mesh.nodes.map { turn.act($0) }
            guard case .force(let faces, _, _) = model.pushes[0] else { Issue.record("no force"); return 0 }
            model.pushes = [.force(faces: faces, total: turn.act(SIMD3(1000, 0, 0)))]
            model.fill = fill.moments(model.mesh, up: Self.up)
            model.ribs = fill.ribs(up: Self.up).map { [0: $0] } ?? [:]
            return try StressSolver.solve(model).maxDisplacement
        }
        let inside = 18.32 * 18.32 / 400, share = 1 - inside + 0.15 * inside
        let formula = 1000 * 80 / (PrintMaterial.steelForTests.youngsModulus * 400 * share)
        let along = try stretch(at: 45), across = try stretch(at: 0)
        print("GRID along its lines: formula \(formula), solver \(along); between them \(across)")
        #expect(abs(along / formula - 1) < 0.05)
        #expect(across > 1.05 * along, "pulled between its lines a grid folds")
    }

    /// Less infill bends more, and any print bends more than the solid part.
    @Test func lessInfillBendsMore() throws {
        let size = SIMD3<Double>(80, 20, 16)
        let bends = try [nil, 0.6, 0.15].map { infill -> Double in
            let fill = infill.map { PrintFill(wallLoops: 2, lineWidth: 0.42, top: 1, bottom: 0.6, infill: $0) }
            return try StressSolver.solve(try beam(size, mesh: 6, fill: fill)).maxDisplacement
        }
        #expect(bends[0] < bends[1] && bends[1] < bends[2], "\(bends)")
    }

    /// Printed full, or so thin that the walls meet: exactly the solid part.
    @Test func aSolidPrintIsTheSolidPart() throws {
        let size = SIMD3<Double>(80, 20, 16)
        let (surface, names) = TestShapes.box(size)
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 6)
        #expect(PrintFill(wallLoops: 2, lineWidth: 0.42, top: 1, bottom: 0.6, infill: 1).moments(m, up: Self.up).isEmpty)
        let (thin, thinNames) = TestShapes.box(SIMD3(40, 20, 1.4))
        let plate = try VolumeMesher.mesh(thin, faceNames: thinNames, size: 2)
        #expect(PrintFill(wallLoops: 2, lineWidth: 0.42, top: 1, bottom: 0.6, infill: 0.15).moments(plate, up: Self.up).isEmpty,
                "the top and bottom layers fill a 1.4 mm plate")
    }

    /// The element's stiffness worked out from its moments is the usual one when the plastic is the same all through.
    @Test func evenPlasticGivesTheUsualStiffness() throws {
        let (surface, names) = TestShapes.box(SIMD3(10, 10, 10))
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 6)
        let x = m.elements[0].n.map { m.nodes[Int($0)] }
        let usual = Tet10Element.stiffness(x, .steelForTests)
        for share in [1, 0.25] {
            let made = Tet10Element.stiffness(x, .steelForTests, moments: PrintFill.solidMoments * share)
            let largest = usual.map(abs).max()!
            #expect(zip(usual, made).allSatisfy { abs($0 * share - $1) < 1e-9 * largest })
        }
    }

    /// The skin is as deep as the walls on an upright side and as the layers on a flat top or bottom.
    @Test func theSkinGoesByTheWayAFaceLooks() {
        let f = PrintFill(wallLoops: 3, lineWidth: 0.4, top: 1, bottom: 0.6, infill: 0.15)
        #expect(abs(f.skin(SIMD3(1, 0, 0), up: Self.up) - 1.2) < 1e-12)
        #expect(f.skin(SIMD3(0, 0, 1), up: Self.up) == 1)
        #expect(f.skin(SIMD3(0, 0, -1), up: Self.up) == 0.6)
        #expect(f.skin(SIMD3(1, 0, 0), up: SIMD3(1, 0, 0)) == 1, "printed on its side")
    }

    /// The moments hold as much plastic as the walls, top and bottom really do.
    @Test func theSkinWeighsWhatItShould() throws {
        let size = SIMD3<Double>(80, 20, 16)
        let m = try beam(size, mesh: 4, fill: PrintFill(wallLoops: 4, lineWidth: 0.42, top: 1.2, bottom: 1.2, infill: 0))
        var plastic = 0.0
        for (e, t) in m.mesh.elements.enumerated() {
            let p = (0..<4).map { m.mesh.nodes[Int(t.n[$0])] }, moments = m.fill[e] ?? PrintFill.solidMoments
            let share = (0..<4).reduce(0.0) { sum, i in sum + simd_reduce_add(moments[i]) }
            plastic += share * abs(TestShapes.signedVolume(p[0], p[1], p[2], p[3]))
        }
        let real = 80.0 * 20 * 16 - (80 - 3.36) * 16.64 * 13.6
        #expect(abs(plastic / real - 1) < 0.02, "\(plastic) against \(real) mm³")
    }

    /// CalculiX on a beam that really is hollow, closed at its ends (every wall meshed), and the beam with no infill agree.
    @Test(.enabled(if: CalculixRefereeTests.hasCalculix)) func calculixAgreesOnAHollowBeam() throws {
        let size = SIMD3<Double>(80, 20, 16), wall = 1.68, skin = 1.2
        let outer = try KBody.primitive(.box(width: size.x, length: size.y, height: size.z), on: .xy, featureID: "o")
        let inner = try KBody.primitive(.box(width: size.x - 2 * wall, length: size.y - 2 * wall, height: size.z - 2 * skin), on:
            Frame(origin: SIMD3(0, 0, skin), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "i")
        let (surface, names) = try TestShapes.surface(of: outer.boolean(inner, SK_CUT))
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 3)
        let hollow = StressModel(mesh: m, material: .steelForTests,
                                 holds: [Hold(nodes: .faces(TestShapes.faces(of: surface) { $0.x < -size.x / 2 + 1e-4 }), axes: .all)],
                                 pushes: [.force(faces: TestShapes.faces(of: surface) { $0.x > size.x / 2 - 1e-4 }, total: SIMD3(0, 0, -10))])
        let theirs = try CalculixRefereeTests.calculix(hollow).displacement.map { -$0.z }.max() ?? 0
        let fill = PrintFill(wallLoops: 4, lineWidth: 0.42, top: skin, bottom: skin, infill: 0)
        let ours = try StressSolver.solve(try beam(size, mesh: 4, fill: fill)).displacement.map { -$0.z }.max() ?? 0
        print("REFEREE hollow beam: Dimensions \(ours), CalculiX on the real hollow \(theirs), \((ours / theirs - 1) * 100) % apart")
        #expect(abs(ours / theirs - 1) < 0.05)
    }
}

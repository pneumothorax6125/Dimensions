// A big part printed with infill: its elements are many skins across, and the skin must still count for no more than it is.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Testing
import simd
@testable import CADStress

@Suite struct BigPartFillTests {
    @Test(arguments: [16.0, 12]) func aBigPartIsNotTooStrong(mesh h: Double) throws {
        let s = SIMD3<Double>(240, 48, 48)
        let fill = PrintFill(wallLoops: 2, lineWidth: 0.42, top: 0.8, bottom: 0.8, infill: 0.15)
        let (surface, names) = TestShapes.box(s)
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: h)
        let face = { (n: String) in UInt32(m.faceNames.firstIndex(of: n)!) }
        var model = StressModel(mesh: m, material: .steelForTests, holds: [Hold(nodes: .faces([face("x-")]), axes: .all)],
                                pushes: [.force(faces: [face("x+")], total: SIMD3(0, 0, -10))])
        let clock = ContinuousClock.now
        model.fill = fill.moments(m, up: SIMD3(0, 0, 1))
        let took = ContinuousClock.now - clock

        // How much plastic the elements count, against what the walls, layers and infill really are.
        var plastic = 0.0
        for (e, t) in m.elements.enumerated() {
            let p = (0..<4).map { m.nodes[Int(t.n[$0])] }, moments = model.fill[e] ?? PrintFill.solidMoments
            plastic += (0..<4).reduce(0.0) { sum, i in sum + simd_reduce_add(moments[i]) }
                * abs(TestShapes.signedVolume(p[0], p[1], p[2], p[3]))
        }
        let real = s.x * s.y * s.z
            - (1 - fill.core) * (s.x - 2 * fill.walls) * (s.y - 2 * fill.walls) * (s.z - fill.top - fill.bottom)

        // Timoshenko's sag of the box beam.
        let (bi, hi) = (s.y - 2 * fill.walls, s.z - fill.top - fill.bottom), mat = model.material
        let inertia = s.y * s.z * s.z * s.z / 12 - (1 - fill.core) * bi * hi * hi * hi / 12
        let web = 2 * fill.walls * s.z + fill.core * bi * s.z
        let g = mat.youngsModulus / (2 * (1 + mat.poisson))
        let formula = 10 * s.x * s.x * s.x / (3 * mat.youngsModulus * inertia) + 10 * s.x / (g * web)
        let bend = try StressSolver.solve(model).maxDisplacement
        print("BIG \(h) mm: \(m.elements.count) elements in \(took), plastic \((plastic / real - 1) * 100) %, sag \((bend / formula - 1) * 100) %")
        #expect(abs(plastic / real - 1) < 0.02)
        #expect(abs(bend / formula - 1) < 0.08)
    }
}

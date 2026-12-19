// Netgen fills closed surfaces with tetrahedra that keep the volume and the surface.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
import simd
@testable import CADStress

@Suite struct VolumeMesherTests {
    @Test func aCubeBecomesTetrahedra() throws {
        let cube = TestShapes.box(SIMD3(10, 10, 10)).surface
        let m = try VolumeMesher.tetrahedra(of: cube, maxSize: 3)
        #expect(m.tets.count > 50, "\(m.tets.count) tetrahedra")
        var volume = 0.0
        var inverted = 0
        for t in m.tets {
            let v = TestShapes.signedVolume(m.positions[Int(t.x)], m.positions[Int(t.y)], m.positions[Int(t.z)], m.positions[Int(t.w)])
            if v <= 0 { inverted += 1 }
            volume += abs(v)
        }
        #expect(abs(volume - 1000) < 1e-6 * 1000, "volume \(volume)")
        #expect(inverted == 0)
        for tri in m.boundary {
            for i in [tri.x, tri.y, tri.z] {
                let p = m.positions[Int(i)]
                let onSurface = [p.x, p.y, p.z].contains { abs($0) < 1e-9 || abs($0 - 10) < 1e-9 }
                #expect(onSurface, "a boundary corner inside the cube: \(p)")
            }
        }
    }
}

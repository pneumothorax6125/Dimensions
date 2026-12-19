// Shapes for the Stress Test's tests, as closed triangulated surfaces with named faces.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import simd
@testable import CADStress

enum TestShapes {
    /// A box from the origin to `size`, two triangles per face. Faces: x-, x+, y-, y+, bottom, top.
    static func box(_ size: SIMD3<Double>) -> (surface: SurfaceMesh, names: [String]) {
        let (a, b, c) = (size.x, size.y, size.z)
        let p: [SIMD3<Double>] = [SIMD3(0, 0, 0), SIMD3(a, 0, 0), SIMD3(a, b, 0), SIMD3(0, b, 0),
                                  SIMD3(0, 0, c), SIMD3(a, 0, c), SIMD3(a, b, c), SIMD3(0, b, c)]
        // Each face as a quad wound outward (counter-clockwise seen from outside).
        let quads: [(SIMD4<UInt32>, String)] = [
            (SIMD4(0, 4, 7, 3), "x-"), (SIMD4(1, 2, 6, 5), "x+"),
            (SIMD4(0, 1, 5, 4), "y-"), (SIMD4(3, 7, 6, 2), "y+"),
            (SIMD4(0, 3, 2, 1), "bottom"), (SIMD4(4, 5, 6, 7), "top"),
        ]
        var tris: [SIMD3<UInt32>] = [], faces: [UInt32] = []
        for (i, (q, _)) in quads.enumerated() {
            tris.append(SIMD3(q.x, q.y, q.z)); tris.append(SIMD3(q.x, q.z, q.w))
            faces += [UInt32(i), UInt32(i)]
        }
        return (SurfaceMesh(positions: p, triangles: tris, triangleFace: faces), quads.map(\.1))
    }

    static func signedVolume(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>) -> Double {
        simd_dot(b - a, simd_cross(c - a, d - a)) / 6
    }
}

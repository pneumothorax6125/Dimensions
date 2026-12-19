// Shapes for the Stress Test's tests, as closed triangulated surfaces with named faces.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADKernel
import CKernel
import Foundation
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

    /// A kernel body's surface, finely tessellated, with its face names.
    static func surface(of body: KBody, deflection: Double = 0.01) throws -> (surface: SurfaceMesh, names: [String]) {
        let m = try body.tessellate(linearDeflection: deflection, angularDeflection: 0.1)
        let p = stride(from: 0, to: m.positions.count, by: 3).map {
            SIMD3(Double(m.positions[$0]), Double(m.positions[$0 + 1]), Double(m.positions[$0 + 2]))
        }
        let t = stride(from: 0, to: m.indices.count, by: 3).map { SIMD3(m.indices[$0], m.indices[$0 + 1], m.indices[$0 + 2]) }
        return (SurfaceMesh(positions: p, triangles: t, triangleFace: m.triangleFace), m.faceNames)
    }

    /// The faces all of whose points pass `test`.
    static func faces(of s: SurfaceMesh, where test: (SIMD3<Double>) -> Bool) -> [UInt32] {
        var ok: [UInt32: Bool] = [:]
        for (i, t) in s.triangles.enumerated() {
            let all = [t.x, t.y, t.z].allSatisfy { test(s.positions[Int($0)]) }
            ok[s.triangleFace[i]] = (ok[s.triangleFace[i]] ?? true) && all
        }
        return ok.filter(\.value).map(\.key).sorted()
    }

    /// A 200 × 100 × 2 plate (centred on the origin in x and y, z from 0 to 2) with a 10 mm hole through its middle.
    static func plateWithHole() throws -> (surface: SurfaceMesh, names: [String]) {
        let plate = try KBody.primitive(.box(width: 200, length: 100, height: 2), on: .xy, featureID: "plate")
        let hole = try KBody.primitive(.cylinder(diameter: 10, height: 2), on: .xy, featureID: "hole")
        return try surface(of: plate.boolean(hole, SK_CUT), deflection: 0.005)
    }

    /// NAFEMS LE10's quarter plate, in mm: between the ellipses (x/2000)² + (y/1000)² = 1 and (x/3250)² + (y/2750)² = 1, in
    /// x ≥ 0, y ≥ 0, z from −300 to 300. Faces: top, bottom, inner, outer (above z = 0), y0 (the y = 0 side), x0 (the x = 0
    /// side), outer-low (below z = 0). The outer face is two, so the mesh keeps the line z = 0 the benchmark holds.
    static func le10Quarter(segments: Int = 96) -> (surface: SurfaceMesh, names: [String]) {
        let names = ["top", "bottom", "inner", "outer", "y0", "x0", "outer-low"]
        var p: [SIMD3<Double>] = [], tris: [SIMD3<UInt32>] = [], faces: [UInt32] = []
        func inner(_ k: Int) -> SIMD2<Double> { let a = Double(k) / Double(segments) * .pi / 2; return SIMD2(2000 * cos(a), 1000 * sin(a)) }
        func outer(_ k: Int) -> SIMD2<Double> { let a = Double(k) / Double(segments) * .pi / 2; return SIMD2(3250 * cos(a), 2750 * sin(a)) }
        func quad(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>, face: Int, out: SIMD3<Double>) {
            let base = UInt32(p.count)
            p += [a, b, c, d]
            for t in [SIMD3(base, base + 1, base + 2), SIMD3(base, base + 2, base + 3)] {
                let n = simd_cross(p[Int(t.y)] - p[Int(t.x)], p[Int(t.z)] - p[Int(t.x)])
                tris.append(simd_dot(n, out) >= 0 ? t : SIMD3(t.x, t.z, t.y))
                faces.append(UInt32(face))
            }
        }
        func at(_ v: SIMD2<Double>, _ z: Double) -> SIMD3<Double> { SIMD3(v.x, v.y, z) }
        for k in 0..<segments {
            let (i0, i1, o0, o1) = (inner(k), inner(k + 1), outer(k), outer(k + 1))
            quad(at(i0, 300), at(o0, 300), at(o1, 300), at(i1, 300), face: 0, out: SIMD3(0, 0, 1))
            quad(at(i0, -300), at(o0, -300), at(o1, -300), at(i1, -300), face: 1, out: SIMD3(0, 0, -1))
            let mi = (i0 + i1) / 2, mo = (o0 + o1) / 2
            quad(at(i0, -300), at(i1, -300), at(i1, 300), at(i0, 300), face: 2, out: SIMD3(-mi.x / 4, -mi.y, 0))
            let outward = SIMD3(mo.x / 10.5625, mo.y / 7.5625, 0)
            quad(at(o0, 0), at(o1, 0), at(o1, 300), at(o0, 300), face: 3, out: outward)
            quad(at(o0, -300), at(o1, -300), at(o1, 0), at(o0, 0), face: 6, out: outward)
        }
        // The sides, each with a point at the outer edge's middle so they meet the split outer face.
        let (is0, os0) = (inner(0), outer(0))
        let ys = [at(is0, -300), at(os0, -300), at(os0, 0), at(os0, 300), at(is0, 300)]
        let (ie, oe) = (inner(segments), outer(segments))
        let xs = [at(ie, -300), at(oe, -300), at(oe, 0), at(oe, 300), at(ie, 300)]
        for (points, face, out) in [(ys, 4, SIMD3<Double>(0, -1, 0)), (xs, 5, SIMD3<Double>(-1, 0, 0))] {
            let base = UInt32(p.count)
            p += points
            for k in 1..<4 {
                let t = SIMD3(base, base + UInt32(k), base + UInt32(k) + 1)
                let n = simd_cross(p[Int(t.y)] - p[Int(t.x)], p[Int(t.z)] - p[Int(t.x)])
                tris.append(simd_dot(n, out) >= 0 ? t : SIMD3(t.x, t.z, t.y))
                faces.append(UInt32(face))
            }
        }
        // The ends of the arcs land on the axes exactly, so the side faces meet the curved ones.
        for i in p.indices {
            if abs(p[i].x) < 1e-6 { p[i].x = 0 }
            if abs(p[i].y) < 1e-6 { p[i].y = 0 }
        }
        return (SurfaceMesh(positions: p, triangles: tris, triangleFace: faces), names)
    }

    static func signedVolume(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>) -> Double {
        simd_dot(b - a, simd_cross(c - a, d - a)) / 6
    }
}

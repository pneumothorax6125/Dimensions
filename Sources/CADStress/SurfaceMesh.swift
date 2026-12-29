// A closed triangulated surface, each triangle labelled with the face of the part it belongs to.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import simd

public struct SurfaceMesh: Sendable {
    public var positions: [SIMD3<Double>]
    public var triangles: [SIMD3<UInt32>]   // wound outward
    public var triangleFace: [UInt32]       // the face each triangle lies on

    public init(positions: [SIMD3<Double>], triangles: [SIMD3<UInt32>], triangleFace: [UInt32]) {
        self.positions = positions; self.triangles = triangles; self.triangleFace = triangleFace
    }

    /// The sharp inner corners: where two faces meet at more than `angle` degrees with the part's solid on the outside of the bend, as an arm
    /// meets a plate with no round between them. As short straight pieces, with the outward normals of the two faces.
    public func sharpInnerEdges(over angle: Double = 30) -> [(a: SIMD3<Double>, b: SIMD3<Double>, n: SIMD3<Double>, m: SIMD3<Double>)] {
        struct Line: Hashable { var a: SIMD3<Int64>, b: SIMD3<Int64> }
        func place(_ p: SIMD3<Double>) -> SIMD3<Int64> { SIMD3<Int64>((p * 1e4).rounded(.toNearestOrAwayFromZero)) }
        // Points belong to one face each, so an edge between two faces is found by where it is.
        var rims: [UInt64: (triangle: Int, corner: Int, count: Int)] = [:]
        for (i, t) in triangles.enumerated() {
            for k in 0..<3 where t[k] != t[(k + 1) % 3] {
                let a = t[k], b = t[(k + 1) % 3], key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                rims[key] = (i, k, (rims[key]?.count ?? 0) + 1)
            }
        }
        var sides: [Line: [(triangle: Int, corner: Int)]] = [:]
        for r in rims.values where r.count == 1 {
            let t = triangles[r.triangle], p = positions[Int(t[r.corner])], q = positions[Int(t[(r.corner + 1) % 3])]
            guard simd_distance(p, q) > 0.01 else { continue }
            let a = place(p), b = place(q)
            sides[(a.x, a.y, a.z) < (b.x, b.y, b.z) ? Line(a: a, b: b) : Line(a: b, b: a), default: []].append((r.triangle, r.corner))
        }
        func normal(_ i: Int) -> SIMD3<Double> {
            let t = triangles[i], n = simd_cross(positions[Int(t.y)] - positions[Int(t.x)], positions[Int(t.z)] - positions[Int(t.x)])
            return simd_length(n) > 1e-12 ? simd_normalize(n) : .zero
        }
        let limit = cos(angle * .pi / 180)
        // In the triangles' order: a dictionary's own differs from run to run, and with it the mesh and the last digits of the answer.
        let pairs = sides.values.filter { $0.count == 2 }.map { $0[0].triangle < $0[1].triangle ? $0 : [$0[1], $0[0]] }
            .sorted { ($0[0].triangle, $0[0].corner) < ($1[0].triangle, $1[0].corner) }
        return pairs.compactMap { two in
            let n = normal(two[0].triangle), m = normal(two[1].triangle)
            guard simd_dot(n, m) < limit else { return nil }
            let t = triangles[two[0].triangle], u = triangles[two[1].triangle]
            let p = positions[Int(t[two[0].corner])], q = positions[Int(t[(two[0].corner + 1) % 3])]
            // The other face rises in front of this one: an inner corner.
            guard simd_dot(positions[Int(u[(two[1].corner + 2) % 3])] - p, n) > 1e-6 else { return nil }
            return (p, q, n, m)
        }
    }

    /// How far a line from inside the solid runs before it leaves it, mm; infinite when it never does.
    public func depth(from p: SIMD3<Double>, along way: SIMD3<Double>) -> Double {
        var least = Double.infinity
        for t in triangles {
            let a = positions[Int(t.x)], u = positions[Int(t.y)] - a, v = positions[Int(t.z)] - a
            let h = simd_cross(way, v), det = simd_dot(u, h)
            guard abs(det) > 1e-12 else { continue }
            let s = p - a, x = simd_dot(s, h) / det
            guard x >= 0, x <= 1 else { continue }
            let q = simd_cross(s, u), y = simd_dot(way, q) / det
            guard y >= 0, x + y <= 1 else { continue }
            let far = simd_dot(v, q) / det
            if far > 1e-6 { least = min(least, far) }
        }
        return least
    }

    /// The middle of a line along which the shape only touches itself (two blocks edge to edge, a pocket that just reaches a wall): four
    /// surfaces meet there instead of two. The kernel calls such a body valid, but it has no thickness there, so it can't be meshed or
    /// printed as it is. Nil: it touches itself nowhere.
    public var pinch: SIMD3<Double>? {
        // Within a face the triangles share their points, so only the edges used once, at the rim of a face, can meet another one.
        var edges: [UInt64] = []
        edges.reserveCapacity(triangles.count * 3)
        for t in triangles {
            for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] where a != b { edges.append(UInt64(min(a, b)) << 32 | UInt64(max(a, b))) }
        }
        edges.sort()
        struct Line: Hashable { var a: SIMD3<Int64>, b: SIMD3<Int64> }
        var meeting: [Line: Int] = [:]
        for (i, e) in edges.enumerated() where (i == 0 || edges[i - 1] != e) && (i + 1 == edges.count || edges[i + 1] != e) {
            let p = positions[Int(e >> 32)], q = positions[Int(e & 0xffff_ffff)]
            guard simd_distance(p, q) > 0.01 else { continue }
            let a = SIMD3<Int64>((p * 1e4).rounded(.toNearestOrAwayFromZero)), b = SIMD3<Int64>((q * 1e4).rounded(.toNearestOrAwayFromZero))
            let line = (a.x, a.y, a.z) < (b.x, b.y, b.z) ? Line(a: a, b: b) : Line(a: b, b: a)
            meeting[line, default: 0] += 1
            if meeting[line]! > 3 { return (p + q) / 2 }
        }
        return nil
    }
}

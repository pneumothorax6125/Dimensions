// Where a shape only touches itself along a line. One answer for all that asks: the rebuild, the design check, Test and Print.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import simd

public enum SelfTouch {
    /// The middle of a line along which the shape only touches itself (two blocks edge to edge, a pocket that just reaches a wall): four
    /// surfaces meet there instead of two. The kernel calls such a body valid, but it has no thickness there, so it can't be meshed or
    /// printed as it is. Nil: it touches itself nowhere. The triangles of one face share their points.
    public static func place(positions: [SIMD3<Double>], triangles: [SIMD3<UInt32>]) -> SIMD3<Double>? {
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

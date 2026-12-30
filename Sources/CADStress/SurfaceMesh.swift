// A closed triangulated surface, each triangle labelled with the face of the part it belongs to.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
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

    /// The rounded inner corners, face by face: a fillet at an arm's root, the bottom of a slot. `radius`: how round it is; `lines`: short straight
    /// pieces along it, with the outward normal there. A round hole (which turns all the way) is none.
    public func innerRoundings(upTo most: Double) -> [(face: UInt32, radius: Double, lines: [(a: SIMD3<Double>, b: SIMD3<Double>, n: SIMD3<Double>)])] {
        struct Line: Hashable { var a: SIMD3<Int64>, b: SIMD3<Int64> }
        func place(_ p: SIMD3<Double>) -> SIMD3<Int64> { SIMD3<Int64>((p * 1e4).rounded(.toNearestOrAwayFromZero)) }
        var normals: [SIMD3<Double>] = [], area: [UInt32: Double] = [:]
        normals.reserveCapacity(triangles.count)
        for (i, t) in triangles.enumerated() {
            let n = simd_cross(positions[Int(t.y)] - positions[Int(t.x)], positions[Int(t.z)] - positions[Int(t.x)]), size = simd_length(n)
            normals.append(size > 1e-12 ? n / size : .zero)
            area[triangleFace[i], default: 0] += size / 2
        }
        var sides: [Line: [(triangle: Int, corner: Int)]] = [:]
        for (i, t) in triangles.enumerated() where normals[i] != .zero {
            for k in 0..<3 {
                let a = place(positions[Int(t[k])]), b = place(positions[Int(t[(k + 1) % 3])])
                guard a != b else { continue }
                sides[(a.x, a.y, a.z) < (b.x, b.y, b.z) ? Line(a: a, b: b) : Line(a: b, b: a), default: []].append((i, k))
            }
        }
        // How far each face bends inwards in all, mm of line times radians: its area over that is its radius.
        var turn: [UInt32: Double] = [:], lines: [UInt32: [(a: SIMD3<Double>, b: SIMD3<Double>, n: SIMD3<Double>)]] = [:]
        var ways: [UInt32: [SIMD3<Double>]] = [:]
        let pairs = sides.values.filter { $0.count == 2 }.map { $0[0].triangle < $0[1].triangle ? $0 : [$0[1], $0[0]] }
            .sorted { ($0[0].triangle, $0[0].corner) < ($1[0].triangle, $1[0].corner) }
        for two in pairs {
            let i = two[0].triangle, j = two[1].triangle, n = normals[i], m = normals[j]
            let bend = atan2(simd_length(simd_cross(n, m)), simd_dot(n, m))
            // (A sharp corner is the business of `sharpInnerEdges`.)
            guard bend > 0.01, bend < 1 else { continue }
            let t = triangles[i], p = positions[Int(t[two[0].corner])], q = positions[Int(t[(two[0].corner + 1) % 3])]
            guard simd_dot(positions[Int(triangles[j][(two[1].corner + 2) % 3])] - p, n) > 0 else { continue }
            let f = triangleFace[i], g = triangleFace[j], middle = simd_normalize(n + m)
            for face in f == g ? [f] : [f, g] {
                turn[face, default: 0] += simd_distance(p, q) * bend * (f == g ? 1 : 0.5)
                lines[face, default: []].append((p, q, middle))
                ways[face, default: []] += [n, m]
            }
        }
        return turn.keys.sorted().compactMap { face in
            let radius = area[face]! / turn[face]!
            guard radius < most else { return nil }
            // All the way round there is no side without a normal: the normals add up to nothing.
            let all = ways[face]!, sum = all.reduce(.zero, +) / Double(all.count)
            guard simd_length(sum) > 0.3 else { return nil }
            return (face, radius, lines[face]!)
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

    /// Where the shape only touches itself along a line, if it does (see `SelfTouch`).
    public var pinch: SIMD3<Double>? { SelfTouch.place(positions: positions, triangles: triangles) }
}

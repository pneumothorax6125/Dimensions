// What the print check needs to know of a body's flat faces and hollows, read once from the triangles the view draws: how far a flat
// roof spans between the walls that hold it, how fine raised and cut-in detail is, and which hollows are sealed inside. None of it
// depends on which way up the body prints: a face is judged from the side it looks at.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

public struct PrintDetail: Equatable, Sendable {
    /// A flat face as its neighbours leave it.
    public struct Flat: Equatable, Sendable {
        /// The bridge a printer would lay under it when it is a roof: the longest line between two walls, the way it is shortest.
        /// Nil: some of it is held at one end only, or not at all.
        public var span: Double?
        /// How wide its strokes are: twice its area over the length of its outline.
        public var width: Double
        public var area: Double
        /// Stands out all round (a raised letter), or lies deeper all round (a cut-in one).
        public var raised: Bool, sunk: Bool
        /// How far it stands out or lies deeper.
        public var step: Double
        /// How far it reaches out from the walls that hold it, as a roof: the most any of its outline is from one. Infinite without a wall.
        public var reach: Double

        public init(span: Double?, width: Double, area: Double, raised: Bool = false, sunk: Bool = false, step: Double = 0, reach: Double = 0) {
            self.span = span; self.width = width; self.area = area; self.raised = raised; self.sunk = sunk; self.step = step; self.reach = reach
        }
    }

    /// A hollow with no way out.
    public struct Hollow: Equatable, Sendable {
        public var volume: Double
        public var faces: Set<String>
        public init(volume: Double, faces: Set<String>) { self.volume = volume; self.faces = faces }
    }

    /// By the face's name.
    public var flats: [String: Flat] = [:]
    public var hollows: [Hollow] = []

    public init(flats: [String: Flat] = [:], hollows: [Hollow] = []) { self.flats = flats; self.hollows = hollows }

    /// A bigger mesh than this is not looked at: it would hold up the check.
    static let mostTriangles = 400_000

    /// A side of a flat face, in the face's own two directions.
    private struct Side {
        var a: SIMD2<Double>, b: SIMD2<Double>
        /// The surface goes on from here towards the side the face looks at: a wall that holds a roof.
        var held: Bool
    }

    public init(_ mesh: Mesh) {
        let (points, triangles, sources) = ThreeMF.weldedWithSources(mesh)
        guard !triangles.isEmpty, triangles.count <= Self.mostTriangles else { return }
        let p = points.map { SIMD3<Double>($0) }
        func corners(_ t: Int) -> [Int] { [Int(triangles[t].0), Int(triangles[t].1), Int(triangles[t].2)] }
        func face(_ t: Int) -> Int { Int(mesh.triangleFace[sources[t]]) }

        // Which triangles meet at each side.
        var meeting: [UInt64: [Int32]] = [:]
        meeting.reserveCapacity(triangles.count * 3 / 2)
        func key(_ a: Int, _ b: Int) -> UInt64 { UInt64(min(a, b)) << 32 | UInt64(max(a, b)) }
        for t in triangles.indices {
            let c = corners(t)
            for k in 0..<3 { meeting[key(c[k], c[(k + 1) % 3]), default: []].append(Int32(t)) }
        }

        hollows = Self.hollows(p, triangles.indices.map(corners), names: triangles.indices.map { mesh.faceNames[face($0)] })

        var ofFace: [Int: [Int]] = [:]
        for t in triangles.indices { ofFace[face(t), default: []].append(t) }
        for (f, list) in ofFace {
            var normal = SIMD3<Double>.zero, area = 0.0
            for t in list {
                let c = corners(t), n = simd_cross(p[c[1]] - p[c[0]], p[c[2]] - p[c[0]]) / 2
                normal += n; area += simd_length(n)
            }
            // Flat: all its triangles look the same way.
            guard area > 1e-6, simd_length(normal) > 0.9999 * area else { continue }
            let n = simd_normalize(normal), x = simd_normalize(simd_cross(n, abs(n.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0))), y = simd_cross(n, x)
            var sides: [Side] = [], around = 0.0, up = 0, down = 0, step = 0.0, beside: Set<Int> = []
            for t in list {
                let c = corners(t)
                for k in 0..<3 {
                    let i = c[k], j = c[(k + 1) % 3]
                    guard let other = meeting[key(i, j)]?.first(where: { Int($0) != t }).map(Int.init), face(other) != f,
                          let far = corners(other).first(where: { $0 != i && $0 != j }) else { continue }
                    let rise = simd_dot(p[far] - p[i], n)
                    if rise > 1e-3 { up += 1 } else if rise < -1e-3 { down += 1 }
                    beside.insert(face(other))
                    around += simd_length(p[j] - p[i])
                    sides.append(Side(a: SIMD2(simd_dot(p[i], x), simd_dot(p[i], y)), b: SIMD2(simd_dot(p[j], x), simd_dot(p[j], y)), held: rise > 1e-3))
                }
            }
            guard around > 0 else { continue }
            // How far the faces round it go, all of each: the first triangle of a rounded edge is only a sliver of it.
            if down == sides.count || up == sides.count {
                let level = simd_dot(p[corners(list[0])[0]], n)
                for g in beside { for t in ofFace[g] ?? [] { for c in corners(t) { step = max(step, abs(simd_dot(p[c], n) - level)) } } }
            }
            flats[mesh.faceNames[f]] = Flat(span: Self.span(sides), width: 2 * area / around, area: area,
                                            raised: down == sides.count, sunk: up == sides.count, step: step, reach: Self.reach(sides))
        }
    }

    /// The farthest a corner of the outline is from a side that is held.
    private static func reach(_ sides: [Side]) -> Double {
        let held = sides.filter(\.held)
        guard !held.isEmpty else { return .infinity }
        guard sides.count < 5000 else { return 0 }
        return sides.lazy.filter { !$0.held }.flatMap { [$0.a, $0.b] }.reduce(0) { most, p in
            max(most, held.reduce(Double.infinity) { near, s in
                let along = s.b - s.a, t = max(0, min(1, simd_dot(p - s.a, along) / max(simd_length_squared(along), 1e-12)))
                return min(near, simd_distance(p, s.a + t * along))
            })
        }
    }

    /// The shortest way to bridge a shape: over every direction where each line across it ends on a wall, the longest line.
    private static func span(_ sides: [Side]) -> Double? {
        let held = sides.filter(\.held)
        guard !held.isEmpty, sides.count < 5000 else { return nil }
        var angles = (0..<12).map { Double($0) * .pi / 12 }
        for s in held.sorted(by: { simd_length($0.b - $0.a) > simd_length($1.b - $1.a) }).prefix(4) {
            angles.append(atan2(s.b.y - s.a.y, s.b.x - s.a.x) + .pi / 2)  // straight across from the wall
        }
        var best: Double?
        for angle in angles {
            let along = SIMD2(cos(angle), sin(angle)), across = SIMD2(-along.y, along.x)
            let turned = sides.map { (u: SIMD2(simd_dot($0.a, along), simd_dot($0.b, along)), v: SIMD2(simd_dot($0.a, across), simd_dot($0.b, across)), held: $0.held) }
            guard let low = turned.map({ $0.v.min() }).min(), let high = turned.map({ $0.v.max() }).max(), high - low > 1e-6 else { continue }
            var longest = 0.0, loose = 0.0, total = 0.0
            let rows = 40
            for row in 0..<rows {
                let v = low + (high - low) * (Double(row) + 0.5) / Double(rows)
                let hits = turned.compactMap { s -> (u: Double, held: Bool)? in
                    guard (s.v.x > v) != (s.v.y > v) else { return nil }
                    return (s.u.x + (s.u.y - s.u.x) * (v - s.v.x) / (s.v.y - s.v.x), s.held)
                }.sorted { $0.u < $1.u }
                for k in stride(from: 0, to: hits.count - 1, by: 2) {
                    let length = hits[k + 1].u - hits[k].u
                    total += length
                    if hits[k].held, hits[k + 1].held { longest = max(longest, length) } else { loose += length }
                }
            }
            guard total > 0, loose < 0.02 * total else { continue }
            best = min(best ?? .infinity, longest)
        }
        return best
    }

    /// The closed skins that are inside out: the walls of a hollow look into it.
    private static func hollows(_ p: [SIMD3<Double>], _ triangles: [[Int]], names: [String]) -> [Hollow] {
        var parent = Array(p.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for t in triangles { parent[root(t[0])] = root(t[1]); parent[root(t[1])] = root(t[2]) }
        var volume: [Int: Double] = [:], faces: [Int: Set<String>] = [:]
        let middle = p[0]
        for (t, name) in zip(triangles, names) {
            let r = root(t[0])
            volume[r, default: 0] += simd_dot(p[t[0]] - middle, simd_cross(p[t[1]] - middle, p[t[2]] - middle)) / 6
            faces[r, default: []].insert(name)
        }
        return volume.filter { $0.value < -0.01 }.map { Hollow(volume: -$0.value, faces: faces[$0.key]!) }.sorted { $0.volume > $1.volume }
    }
}

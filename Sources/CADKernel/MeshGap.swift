// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

/// Whether two bodies are plainly apart, told from their meshes: a hundred times quicker than working out what they share exactly, which
/// takes seconds for two threads. It only ever says yes when there is room to spare; anything closer wants the exact answer.
public enum MeshGap {
    /// True when no part of `a`'s surface comes within `gap` mm of `b`'s and no piece of either lies inside the other. False when that
    /// isn't so, and when a face has no triangles (then nothing can be said).
    public static func clear(_ a: Mesh, _ b: Mesh, by gap: Double) -> Bool {
        guard whole(a), whole(b), let ba = box(a), let bb = box(b) else { return false }
        let g = SIMD3<Double>(repeating: gap)
        let lo = simd_max(ba.lo, bb.lo) - g, hi = simd_min(ba.hi, bb.hi) + g
        guard simd_reduce_min(hi - lo) > 0 else { return true }  // further apart than that already by their boxes
        let near = Box(lo: lo, hi: hi)
        let ta = triangles(a, in: near), tb = triangles(b, in: near)
        if !ta.isEmpty, !tb.isEmpty {
            let tree = Tree(tb)
            for t in ta where tree.comes(within: gap, of: t) { return false }
        }
        return !holds(b, bb, aPieceOf: a) && !holds(a, ba, aPieceOf: b)
    }

    // MARK: the nearest places

    /// Where two bodies come nearest as they are drawn: a place on each, the faces they are on (indices into the meshes) and how far apart.
    struct Near {
        var a: SIMD3<Double>, b: SIMD3<Double>
        var faceA: Int, faceB: Int
        var distance: Double
    }

    /// The nearest places of two surfaces, one for each two faces that come within `slack` mm of being the nearest two, the nearest
    /// first. Empty when a face has no triangles: then nothing can be said.
    static func nearest(_ a: Mesh, _ b: Mesh, slack: Double) -> [Near] {
        guard let ta = tree(of: a), let tb = tree(of: b) else { return [] }
        return nearest(Placed(tree: ta), Placed(tree: tb), slack: slack)
    }

    /// A body's triangles in a tree, tagged with their faces. Nil when a face has none.
    static func tree(of m: Mesh) -> Tree? {
        guard whole(m) else { return nil }
        let (triangles, faces) = faced(m)
        return Tree(triangles, tags: faces)
    }

    /// A tree, and how the body it was made for has gone since: `turn`, then `shift`.
    struct Placed {
        var tree: Tree
        var turn = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1), shift = SIMD3<Double>.zero
    }

    /// The same of two bodies whose trees are there already.
    static func nearest(_ a: Placed, _ b: Placed, slack: Double) -> [Near] {
        // Looked at where a's tree was made: b's boxes and triangles are brought there.
        let back = a.turn.inverse, turn = simd_double3x3((back * b.turn).normalized), shift = back.act(b.shift - a.shift)
        var least = Double.infinity
        var found: [SIMD2<Int>: Near] = [:]
        a.tree.each(near: b.tree, turn: turn, shift: shift, within: { least + slack }) { x, y, faceA, faceB, d in
            least = min(least, d)
            let key = SIMD2(faceA, faceB)
            if d < found[key]?.distance ?? .infinity { found[key] = Near(a: x, b: y, faceA: faceA, faceB: faceB, distance: d) }
        }
        return found.values.filter { $0.distance <= least + slack }.sorted { ($0.distance, $0.faceA, $0.faceB) < ($1.distance, $1.faceA, $1.faceB) }
            .map { Near(a: a.turn.act($0.a) + a.shift, b: a.turn.act($0.b) + a.shift, faceA: $0.faceA, faceB: $0.faceB, distance: $0.distance) }
    }

    /// The triangles, and the face each is of.
    private static func faced(_ m: Mesh) -> ([Triangle], [Int]) {
        var list: [Triangle] = [], face: [Int] = []
        for i in stride(from: 0, to: m.indices.count - 2, by: 3) {
            list.append(Triangle(a: point(m, m.indices[i]), b: point(m, m.indices[i + 1]), c: point(m, m.indices[i + 2])))
            face.append(Int(m.triangleFace[i / 3]))
        }
        return (list, face)
    }

    // MARK: triangles

    struct Box {
        var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
        mutating func add(_ p: SIMD3<Double>) { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        mutating func add(_ b: Box) { lo = simd_min(lo, b.lo); hi = simd_max(hi, b.hi) }
        /// Closer than `gap` along every axis.
        func near(_ b: Box, _ gap: Double) -> Bool {
            simd_reduce_max(simd_max(lo, b.lo) - simd_min(hi, b.hi)) <= gap
        }
        func contains(_ p: SIMD3<Double>) -> Bool { simd_reduce_min(simd_min(p - lo, hi - p)) >= 0 }
    }

    struct Triangle {
        var a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>
        var box: Box { var x = Box(); x.add(a); x.add(b); x.add(c); return x }

        /// Whether two triangles come within `gap` of each other: a corner of one near the other, two edges near each other, or an edge
        /// that goes through the other.
        func comes(within gap: Double, of t: Triangle) -> Bool {
            if isAside(t, gap) || t.isAside(self, gap) { return false }
            let g2 = gap * gap
            for p in [t.a, t.b, t.c] where distance2(p) <= g2 { return true }
            for p in [a, b, c] where t.distance2(p) <= g2 { return true }
            let mine = [(a, b), (b, c), (c, a)], theirs = [(t.a, t.b), (t.b, t.c), (t.c, t.a)]
            for (p, q) in mine { for (r, s) in theirs where Triangle.distance2(p, q, r, s) <= g2 { return true } }
            return mine.contains { t.isPierced($0.0, $0.1) } || theirs.contains { isPierced($0.0, $0.1) }
        }

        /// Whether all of `t` is further than `gap` to one side of this triangle's plane (which settles most of them).
        private func isAside(_ t: Triangle, _ gap: Double) -> Bool {
            let n = simd_cross(b - a, c - a), far = gap * simd_length(n)
            guard far > 0 || simd_length_squared(n) > 0 else { return false }
            let x = simd_dot(n, t.a - a), y = simd_dot(n, t.b - a), z = simd_dot(n, t.c - a)
            return min(x, y, z) > far || max(x, y, z) < -far
        }

        /// The square of the distance to a point.
        func distance2(_ p: SIMD3<Double>) -> Double { simd_distance_squared(p, closest(to: p)) }

        /// The place of the triangle nearest to a point (Ericson, Real-Time Collision Detection, 5.1.5).
        func closest(to p: SIMD3<Double>) -> SIMD3<Double> {
            let ab = b - a, ac = c - a, ap = p - a
            let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
            if d1 <= 0, d2 <= 0 { return a }
            let bp = p - b, d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
            if d3 >= 0, d4 <= d3 { return b }
            let vc = d1 * d4 - d3 * d2
            if vc <= 0, d1 >= 0, d3 <= 0, d1 > d3 { return a + ab * (d1 / (d1 - d3)) }
            let cp = p - c, d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
            if d6 >= 0, d5 <= d6 { return c }
            let vb = d5 * d2 - d1 * d6
            if vb <= 0, d2 >= 0, d6 <= 0, d2 > d6 { return a + ac * (d2 / (d2 - d6)) }
            let va = d3 * d6 - d5 * d4
            if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0, (d4 - d3) + (d5 - d6) > 0 {
                return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)))
            }
            let sum = va + vb + vc
            guard sum > 0 else { return [a, b, c].min { simd_distance_squared($0, p) < simd_distance_squared($1, p) }! }
            return a + ab * (vb / sum) + ac * (vc / sum)
        }

        /// The square of the distance between two lengths of line.
        static func distance2(_ p1: SIMD3<Double>, _ q1: SIMD3<Double>, _ p2: SIMD3<Double>, _ q2: SIMD3<Double>) -> Double {
            let (x, y) = closest(p1, q1, p2, q2)
            return simd_distance_squared(x, y)
        }

        /// The places where two lengths of line come nearest (the same book, 5.1.9).
        static func closest(_ p1: SIMD3<Double>, _ q1: SIMD3<Double>, _ p2: SIMD3<Double>, _ q2: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
            let d1 = q1 - p1, d2 = q2 - p2, r = p1 - p2
            let a = simd_length_squared(d1), e = simd_length_squared(d2), f = simd_dot(d2, r)
            func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
            guard a > 1e-18 else { return (p1, p2 + d2 * (e > 1e-18 ? clamp(f / e) : 0)) }
            let c = simd_dot(d1, r)
            guard e > 1e-18 else { return (p1 + d1 * clamp(-c / a), p2) }
            let b = simd_dot(d1, d2), denominator = a * e - b * b
            var s = denominator > 1e-18 ? clamp((b * f - c * e) / denominator) : 0
            var t = (b * s + f) / e
            if t < 0 { t = 0; s = clamp(-c / a) } else if t > 1 { t = 1; s = clamp((b - c) / a) }
            return (p1 + d1 * s, p2 + d2 * t)
        }

        /// Whether the length of line from `p` to `q` goes through the triangle.
        func isPierced(_ p: SIMD3<Double>, _ q: SIMD3<Double>) -> Bool { pierced(p, q) != nil }

        /// Where the length of line from `p` to `q` goes through the triangle.
        func pierced(_ p: SIMD3<Double>, _ q: SIMD3<Double>) -> SIMD3<Double>? {
            let e1 = b - a, e2 = c - a, d = q - p, h = simd_cross(d, e2), det = simd_dot(e1, h)
            guard abs(det) > 1e-18 else { return nil }
            let s = p - a, u = simd_dot(s, h) / det
            guard u >= 0, u <= 1 else { return nil }
            let k = simd_cross(s, e1), v = simd_dot(d, k) / det
            guard v >= 0, u + v <= 1 else { return nil }
            let t = simd_dot(e2, k) / det
            return t >= 0 && t <= 1 ? p + t * d : nil
        }

        /// Where two triangles come nearest: the place on this one, and on the other.
        func nearest(_ t: Triangle) -> (SIMD3<Double>, SIMD3<Double>) {
            let mine = [(a, b), (b, c), (c, a)], theirs = [(t.a, t.b), (t.b, t.c), (t.c, t.a)]
            for (p, q) in mine { if let x = t.pierced(p, q) { return (x, x) } }
            for (p, q) in theirs { if let x = pierced(p, q) { return (x, x) } }
            var best = (a, t.a), least = Double.infinity
            func take(_ x: SIMD3<Double>, _ y: SIMD3<Double>) {
                let d = simd_distance_squared(x, y)
                if d < least { least = d; best = (x, y) }
            }
            for p in [t.a, t.b, t.c] { take(closest(to: p), p) }
            for p in [a, b, c] { take(p, t.closest(to: p)) }
            for (p, q) in mine { for (r, s) in theirs { let (x, y) = Triangle.closest(p, q, r, s); take(x, y) } }
            return best
        }
    }

    /// Triangles in a tree of boxes.
    struct Tree {
        private struct Node { var box: Box; var from: Int; var to: Int; var right: Int }  // right 0: a leaf; the left child is the next node
        private var nodes: [Node] = []
        private var list: [(t: Triangle, box: Box, tag: Int)]

        /// `tags`: a number for each triangle, given back with what is found on it.
        init(_ triangles: [Triangle], tags: [Int]? = nil) {
            list = triangles.enumerated().map { ($1, $1.box, tags?[$0] ?? 0) }
            build(0, list.count)
        }

        /// Hands over where each two triangles, one of this tree and one of `other`, that come within `reach` are nearest to each other:
        /// the place on each, their tags and how far apart. `other` is first turned and shifted. `reach` is asked again as it goes and may
        /// shrink.
        func each(near other: Tree, turn: simd_double3x3, shift: SIMD3<Double>, within reach: () -> Double,
                  _ take: (SIMD3<Double>, SIMD3<Double>, Int, Int, Double) -> Void) {
            let wide = simd_double3x3(simd_abs(turn.columns.0), simd_abs(turn.columns.1), simd_abs(turn.columns.2))
            func brought(_ b: Box) -> Box {
                let middle = turn * ((b.lo + b.hi) / 2) + shift, half = wide * ((b.hi - b.lo) / 2)
                return Box(lo: middle - half, hi: middle + half)
            }
            /// No nearer than this, going by the boxes.
            func least(_ a: Box, _ b: Box) -> Double { simd_length(simd_max(simd_max(b.lo - a.hi, a.lo - b.hi), .zero)) }
            let top = brought(other.nodes[0].box)
            var waiting = [(mine: 0, theirs: 0, box: top, least: least(nodes[0].box, top))]
            while let next = waiting.popLast() {
                guard next.least <= reach() else { continue }
                let mine = nodes[next.mine], theirs = other.nodes[next.theirs]
                if mine.right == 0, theirs.right == 0 {
                    for j in theirs.from..<theirs.to {
                        let box = brought(other.list[j].box)
                        guard least(mine.box, box) <= reach() else { continue }
                        let u = other.list[j].t, t = Triangle(a: turn * u.a + shift, b: turn * u.b + shift, c: turn * u.c + shift)
                        for i in mine.from..<mine.to where least(list[i].box, box) <= reach() {
                            let (x, y) = list[i].t.nearest(t), d = simd_distance(x, y)
                            if d <= reach() { take(x, y, list[i].tag, other.list[j].tag, d) }
                        }
                    }
                    continue
                }
                // The bigger of the two in halves, the nearer half first, so that the reach shrinks soon.
                let half: [(mine: Int, theirs: Int, box: Box, least: Double)]
                if theirs.right == 0 || mine.right != 0 && simd_length_squared(mine.box.hi - mine.box.lo) > simd_length_squared(next.box.hi - next.box.lo) {
                    half = [next.mine + 1, mine.right].map { ($0, next.theirs, next.box, least(nodes[$0].box, next.box)) }
                } else {
                    half = [next.theirs + 1, theirs.right].map { let box = brought(other.nodes[$0].box); return (next.mine, $0, box, least(mine.box, box)) }
                }
                waiting += half[0].least < half[1].least ? half.reversed() : half
            }
        }

        private mutating func build(_ from: Int, _ to: Int) {
            var box = Box()
            for i in from..<to { box.add(list[i].box) }
            let me = nodes.count
            nodes.append(Node(box: box, from: from, to: to, right: 0))
            guard to - from > 4 else { return }
            let size = box.hi - box.lo, k = size.x >= size.y && size.x >= size.z ? 0 : size.y >= size.z ? 1 : 2
            list[from..<to].sort { $0.box.lo[k] + $0.box.hi[k] < $1.box.lo[k] + $1.box.hi[k] }
            let middle = (from + to) / 2
            build(from, middle)
            nodes[me].right = nodes.count
            build(middle, to)
        }

        func comes(within gap: Double, of t: Triangle) -> Bool {
            let box = t.box
            var waiting = [0]
            while let n = waiting.popLast() {
                let node = nodes[n]
                guard node.box.near(box, gap) else { continue }
                if node.right == 0 {
                    for i in node.from..<node.to where list[i].box.near(box, gap) && list[i].t.comes(within: gap, of: t) { return true }
                } else { waiting.append(n + 1); waiting.append(node.right) }
            }
            return false
        }
    }

    private static func point(_ m: Mesh, _ i: UInt32) -> SIMD3<Double> {
        let k = Int(i) * 3
        return SIMD3(Double(m.positions[k]), Double(m.positions[k + 1]), Double(m.positions[k + 2]))
    }

    /// Every face has triangles.
    private static func whole(_ m: Mesh) -> Bool { !m.indices.isEmpty && Set(m.triangleFace).count == m.faceNames.count }

    private static func box(_ m: Mesh) -> Box? {
        guard !m.positions.isEmpty else { return nil }
        var b = Box()
        for i in 0..<UInt32(m.positions.count / 3) { b.add(point(m, i)) }
        return b
    }

    private static func triangles(_ m: Mesh, in near: Box) -> [Triangle] {
        stride(from: 0, to: m.indices.count - 2, by: 3).compactMap { i in
            let t = Triangle(a: point(m, m.indices[i]), b: point(m, m.indices[i + 1]), c: point(m, m.indices[i + 2]))
            return t.box.near(near, 0) ? t : nil
        }
    }

    // MARK: inside

    /// Whether a piece of `a` lies inside `b`. Their surfaces are apart, so a piece is all in or all out: one corner of it tells.
    private static func holds(_ b: Mesh, _ box: Box, aPieceOf a: Mesh) -> Bool {
        pieces(a).contains { p in box.contains(p) && turns(b, around: p) > 0.5 }
    }

    /// A corner of each piece of the surface that hangs together.
    private static func pieces(_ m: Mesh) -> [SIMD3<Double>] {
        let count = m.positions.count / 3
        var parent = Array(0..<count)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        var seen: [SIMD3<Int32>: Int] = [:]  // each face has corners of its own: those in one place are one
        for i in 0..<count {
            let q = (point(m, UInt32(i)) * 1000).rounded(.toNearestOrEven)
            let key = SIMD3<Int32>(Int32(clamping: Int(q.x)), Int32(clamping: Int(q.y)), Int32(clamping: Int(q.z)))
            if let j = seen[key] { parent[root(i)] = root(j) } else { seen[key] = i }
        }
        for i in stride(from: 0, to: m.indices.count - 2, by: 3) {
            parent[root(Int(m.indices[i + 1]))] = root(Int(m.indices[i]))
            parent[root(Int(m.indices[i + 2]))] = root(Int(m.indices[i]))
        }
        return Set(m.indices.map { root(Int($0)) }).map { point(m, UInt32($0)) }
    }

    /// How many times the surface goes round a point: 1 inside, 0 outside (Van Oosterom and Strackee's solid angles).
    static func turns(_ m: Mesh, around p: SIMD3<Double>) -> Double {
        var sum = 0.0
        for i in stride(from: 0, to: m.indices.count - 2, by: 3) {
            let a = point(m, m.indices[i]) - p, b = point(m, m.indices[i + 1]) - p, c = point(m, m.indices[i + 2]) - p
            let la = simd_length(a), lb = simd_length(b), lc = simd_length(c)
            sum += atan2(simd_dot(a, simd_cross(b, c)), la * lb * lc + simd_dot(a, b) * lc + simd_dot(b, c) * la + simd_dot(c, a) * lb)
        }
        return abs(sum) / (2 * .pi)
    }
}

extension Mesh {
    /// The same mesh after a move without stretching: `turn`, then `shift`. Another body's names go on it.
    func moved(turn: simd_quatd, shift: SIMD3<Double>, faceNames: [String], edgeNames: [String]) -> Mesh {
        func each(_ from: [Float], _ change: (SIMD3<Double>) -> SIMD3<Double>) -> [Float] {
            var to = from
            for i in stride(from: 0, to: from.count - 2, by: 3) {
                let q = change(SIMD3(Double(from[i]), Double(from[i + 1]), Double(from[i + 2])))
                to[i] = Float(q.x); to[i + 1] = Float(q.y); to[i + 2] = Float(q.z)
            }
            return to
        }
        return Mesh(positions: each(positions) { turn.act($0) + shift }, normals: each(normals) { turn.act($0) }, indices: indices,
                    triangleFace: triangleFace, segments: each(segments) { turn.act($0) + shift }, segmentEdge: segmentEdge,
                    faceNames: faceNames, edgeNames: edgeNames)
    }
}

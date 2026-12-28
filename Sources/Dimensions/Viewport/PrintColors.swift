// A print in more than one colour, for drawing: which painted face each bead belongs to, and the colours that change on the way up.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd

/// The colours a body changes to at heights over the bed, from its own at the bottom.
struct ColorBands: Equatable, Sendable {
    struct Step: Equatable, Sendable {
        var height: Float
        var color: SIMD4<Float>
    }
    /// The way up on the bed, in the body's own directions, and where the body starts along it.
    var up: SIMD3<Float>
    var low: Float
    /// Lowest first.
    var steps: [Step]

    func height(of p: SIMD3<Float>) -> Float { simd_dot(p, up) - low }
    /// The colour at a height; nil below the first change, where the body has its own.
    func color(at height: Float) -> SIMD4<Float>? { steps.last { height >= $0.height }?.color }

    /// A body's triangles cut where its colour changes. Triangles that shared a corner still do, so no gap opens at a cut.
    struct Cut {
        var vertices: [FaceVertex]
        var indices: [UInt32] = []
        /// For each triangle, the one it was cut from, and its colour (nil: the body's own).
        var source: [Int] = []
        var colors: [SIMD4<Float>?] = []
    }

    /// `shift`: how far the body is drawn from where it was made (the exploded view).
    func cut(_ corners: UnsafeBufferPointer<FaceVertex>, _ indices: UnsafeBufferPointer<UInt32>, shift: SIMD3<Float>) -> Cut {
        struct Side: Hashable { var low, high: UInt32; var step: Int }
        var out = Cut(vertices: Array(corners))
        var heights = corners.map { height(of: SIMD3($0.px, $0.py, $0.pz) - shift) }
        // A corner on a change is on it: slivers a hair high would be cut otherwise.
        for i in heights.indices { if let s = steps.first(where: { abs($0.height - heights[i]) < 1e-3 }) { heights[i] = s.height } }
        var made: [Side: UInt32] = [:]
        func corner(_ a: UInt32, _ b: UInt32, _ step: Int) -> UInt32 {
            let (lo, hi) = heights[Int(a)] < heights[Int(b)] ? (a, b) : (b, a)  // from the lower one, so neighbours get the same spot
            let side = Side(low: lo, high: hi, step: step)
            if let kept = made[side] { return kept }
            let p = out.vertices[Int(lo)], q = out.vertices[Int(hi)]
            let t = (steps[step].height - heights[Int(lo)]) / (heights[Int(hi)] - heights[Int(lo)])
            func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * t }
            var n = SIMD3(mix(p.nx, q.nx), mix(p.ny, q.ny), mix(p.nz, q.nz))
            if simd_length(n) > 1e-6 { n = simd_normalize(n) }
            let new = UInt32(out.vertices.count)
            out.vertices.append(FaceVertex(px: mix(p.px, q.px), py: mix(p.py, q.py), pz: mix(p.pz, q.pz), nx: n.x, ny: n.y, nz: n.z, id: p.id))
            heights.append(steps[step].height)
            made[side] = new
            return new
        }
        func add(_ poly: [UInt32], from t: Int, _ color: SIMD4<Float>?) {
            guard poly.count >= 3 else { return }
            for k in 1..<(poly.count - 1) {
                out.indices += [poly[0], poly[k], poly[k + 1]]
                out.source.append(t)
                out.colors.append(color)
            }
        }
        for t in 0..<(indices.count / 3) {
            var rest = [indices[3 * t], indices[3 * t + 1], indices[3 * t + 2]]
            var color: SIMD4<Float>?
            for s in steps.indices {
                let z = steps[s].height
                var below: [UInt32] = [], above: [UInt32] = []
                for (k, a) in rest.enumerated() {
                    let b = rest[(k + 1) % rest.count], ha = heights[Int(a)], hb = heights[Int(b)]
                    if ha <= z { below.append(a) }
                    if ha >= z { above.append(a) }
                    if (ha < z && hb > z) || (ha > z && hb < z) {
                        let m = corner(a, b, s)
                        below.append(m)
                        above.append(m)
                    }
                }
                // A triangle that only touches the change lies all on one side of it (one lying in it is on top of what is below).
                if !rest.contains(where: { heights[Int($0)] > z }) { break }
                if rest.contains(where: { heights[Int($0)] < z }) { add(below, from: t, color) }
                rest = above
                color = steps[s].color
            }
            add(rest, from: t, color)
        }
        return out
    }
}

/// Finds the face of a body a bead belongs to: the nearest one, of those that face the way such a bead does.
struct FaceFinder: Sendable {
    private struct Triangle { var a, b, c: SIMD3<Float>; var out: SIMD3<Float>; var face: UInt32 }
    private struct Node { var lo, hi: SIMD3<Float>; var first: Int32; var count: Int32; var right: Int32 }
    private var triangles: [Triangle] = []
    private var nodes: [Node] = []

    init(_ mesh: Mesh) {
        func corner(_ i: UInt32) -> SIMD3<Float> { let k = 3 * Int(i); return SIMD3(mesh.positions[k], mesh.positions[k + 1], mesh.positions[k + 2]) }
        for t in 0..<min(mesh.indices.count / 3, mesh.triangleFace.count) {
            let a = corner(mesh.indices[3 * t]), b = corner(mesh.indices[3 * t + 1]), c = corner(mesh.indices[3 * t + 2])
            let n = simd_cross(b - a, c - a), l = simd_length(n)
            guard l > 1e-9 else { continue }
            triangles.append(Triangle(a: a, b: b, c: c, out: n / l, face: mesh.triangleFace[t]))
        }
        if !triangles.isEmpty { build(0, triangles.count) }
    }

    @discardableResult
    private mutating func build(_ from: Int, _ to: Int) -> Int32 {
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo, midLo = lo, midHi = hi
        for t in triangles[from..<to] {
            lo = simd_min(lo, simd_min(t.a, simd_min(t.b, t.c)))
            hi = simd_max(hi, simd_max(t.a, simd_max(t.b, t.c)))
            let m = (t.a + t.b + t.c) / 3
            midLo = simd_min(midLo, m)
            midHi = simd_max(midHi, m)
        }
        let me = Int32(nodes.count)
        nodes.append(Node(lo: lo, hi: hi, first: Int32(from), count: Int32(to - from), right: -1))
        guard to - from > 4 else { return me }
        let size = midHi - midLo, axis = size.x >= size.y && size.x >= size.z ? 0 : size.y >= size.z ? 1 : 2
        triangles[from..<to].sort { $0.a[axis] + $0.b[axis] + $0.c[axis] < $1.a[axis] + $1.b[axis] + $1.c[axis] }
        let middle = (from + to) / 2
        build(from, middle)
        let right = build(middle, to)
        nodes[Int(me)].right = right
        return me
    }

    /// How much farther a face counts that lies the other way from what the bead prints: a wall's bead at the top edge lies
    /// nearer to the top face than to its wall, and by a corner nearer to the wall next to it. (Half a line and a bit.)
    private static let otherWay: Float = 0.4

    /// `wall`: the bead is part of a wall, not a line of a flat surface. `along`: the way it runs.
    func face(at p: SIMD3<Float>, wall: Bool, along: SIMD3<Float>) -> UInt32? {
        guard !nodes.isEmpty else { return nil }
        var best = Float.infinity, face: UInt32?
        func visit(_ i: Int32) {
            let n = nodes[Int(i)]
            if n.right < 0 {
                for t in triangles[Int(n.first)..<Int(n.first + n.count)] {
                    let level = abs(t.out.z), off = wall ? max(level, abs(simd_dot(t.out, along))) : 1 - level
                    let d = simd_distance(p, Self.nearest(p, t.a, t.b, t.c)) + Self.otherWay * off
                    if d < best { best = d; face = t.face }
                }
                return
            }
            let l = i + 1, r = n.right
            let dl = reach(l, p), dr = reach(r, p)
            for (child, d) in dl <= dr ? [(l, dl), (r, dr)] : [(r, dr), (l, dl)] where d < best { visit(child) }
        }
        visit(0)
        return face
    }

    private func reach(_ i: Int32, _ p: SIMD3<Float>) -> Float {
        let n = nodes[Int(i)]
        return simd_distance(p, simd_clamp(p, n.lo, n.hi))
    }

    /// The point of a triangle nearest to `p`.
    private static func nearest(_ p: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0, d2 <= 0 { return a }
        let bp = p - b, d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0, d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
        let cp = p - c, d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0, d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 { return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))) }
        let s = 1 / (va + vb + vc)
        return a + ab * (vb * s) + ac * (vc * s)
    }
}

extension BeadMesh {
    /// The indices of one band between two rings of a bead: the smallest run that can have a colour of its own.
    static var bandSize: Int { 6 * ringSize }
    /// How many of those the beads seen from outside have.
    var outerBands: Int { outerIndexCount / Self.bandSize }

    /// The middles of a band's two rings.
    func ends(ofBand i: Int) -> (SIMD3<Float>, SIMD3<Float>) {
        // Opposite corners of a ring: its middle is halfway between them.
        func ring(_ first: UInt32) -> SIMD3<Float> {
            let a = vertices[Int(first)], b = vertices[Int(first) + 2 * Self.halfSides - 1]
            let c = vertices[Int(first) + Self.halfSides - 1], d = vertices[Int(first) + Self.halfSides]
            return SIMD3(a.px + b.px + c.px + d.px, a.py + b.py + c.py + d.py, a.pz + b.pz + c.pz + d.pz) / 4
        }
        return (ring(indices[i * Self.bandSize]), ring(indices[i * Self.bandSize + 1]))
    }

    /// The middle of a band.
    func middle(ofBand i: Int) -> SIMD3<Float> {
        let (a, b) = ends(ofBand: i)
        return (a + b) / 2
    }

    /// The way a band runs; zero when it has no length.
    func direction(ofBand i: Int) -> SIMD3<Float> {
        let (a, b) = ends(ofBand: i), d = b - a, l = simd_length(d)
        return l > 1e-5 ? d / l : .zero
    }

    /// Where along each segment the bead passes from one face of the body to another: looked for every millimetre, then narrowed down.
    static func faceCuts(_ t: GCodeToolpaths, on body: Mesh) -> [Int: [Float]] {
        let finder = FaceFinder(body), chunk = 1024, chunks = (t.count + chunk - 1) / chunk
        var found = [[(Int, [Float])]](repeating: [], count: chunks)
        found.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let to = buffer.baseAddress
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                var mine: [(Int, [Float])] = []
                for i in (c * chunk)..<min((c + 1) * chunk, t.count) {
                    let s = t[i], d = s.end - s.start, length = simd_length(d)
                    guard length > 0.02 else { continue }
                    let along = d / length, wall = isWall(s.feature), height = s.height > 0.01 ? s.height : 0.2
                    func face(_ f: Float) -> UInt32 {  // where the middle of the bead is, as for a band
                        finder.face(at: s.start + d * f - SIMD3(0, 0, height / 2), wall: wall, along: along) ?? .max
                    }
                    let steps = Int(length.rounded(.up))
                    var cuts: [Float] = [], before = face(0)
                    for k in 1...steps {
                        let next = Float(k) / Float(steps), now = face(next)
                        if now != before {
                            var lo = Float(k - 1) / Float(steps), hi = next
                            while (hi - lo) * length > 0.01 {
                                let middle = (lo + hi) / 2
                                if face(middle) == before { lo = middle } else { hi = middle }
                            }
                            if hi * length > 0.01, (1 - hi) * length > 0.01 { cuts.append(hi) }
                        }
                        before = now
                    }
                    if !cuts.isEmpty { mine.append((i, cuts)) }
                }
                to?[c] = mine
            }
        }
        return Dictionary(uniqueKeysWithValues: found.joined())
    }

    /// The face of the body each band of the outside beads belongs to. Takes a while on a large part: not on the main thread.
    func faces(of body: Mesh) -> [UInt32] {
        let finder = FaceFinder(body), n = outerBands
        guard n > 0 else { return [] }
        let chunk = 4096
        return [UInt32](unsafeUninitializedCapacity: n) { out, count in
            nonisolated(unsafe) let to = out.baseAddress!
            DispatchQueue.concurrentPerform(iterations: (n + chunk - 1) / chunk) { c in
                for i in (c * chunk)..<min((c + 1) * chunk, n) {
                    let wall = beside[Int(indices[i * Self.bandSize])].w == Self.wall
                    (to + i).initialize(to: finder.face(at: middle(ofBand: i), wall: wall, along: direction(ofBand: i)) ?? .max)
                }
            }
            count = n
        }
    }
}

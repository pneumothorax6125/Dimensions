// What a strength test makes of sharp inner corners and small round holes, and how the bodies beside a tested one go along with its bend.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import Foundation
import simd

/// At a perfectly sharp inner corner the worked-out stress has no limit: the finer the mesh, the higher it reads, and it says nothing about
/// the part. A printed corner is as round as the plastic line it is made of, and what counts is the stress a little way in. So a corner is
/// meshed finely, judged from a little way off it, and its own reading is told apart.
enum StressCorners {
    /// A piece of a sharp corner, and how far off it the plastic is judged, mm.
    struct Edge {
        var a: SIMD3<Double>, b: SIMD3<Double>
        var reach = StressCorners.reach
    }

    /// mm from a sharp corner to where it is judged at the least, and always for the bond between the layers; also how finely it is meshed.
    static let reach = 0.7

    /// A corner is judged no further off than this share of the part's thickness there. Up to it an arm out of a plate still reads
    /// what the beam formula gives for its root, to within a tenth; the bars that were broken were 15 mm thick at the notch, and judged closer in than this.
    static let shareOfThickness = 0.25

    /// The corners of a part, each with its reach: the plastic's own (`PrintMaterial.cornerReach`), or less where the part is thin.
    static func edges(_ surface: SurfaceMesh, _ material: PrintMaterial) -> [Edge] {
        let sharp = surface.sharpInnerEdges()
        guard material.cornerReach > reach else { return sharp.map { Edge(a: $0.a, b: $0.b) } }
        var reaches = [Double](repeating: reach, count: sharp.count)
        reaches.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let made = buffer
            DispatchQueue.concurrentPerform(iterations: sharp.count) { i in
                let e = sharp[i], middle = (e.a + e.b) / 2, off = 0.05
                // Through what stands on either face (just beside the corner, not along the other face), and straight in from the corner.
                let thick = min(surface.depth(from: middle + off * (e.m - e.n), along: -e.n), surface.depth(from: middle + off * (e.n - e.m), along: -e.m),
                                surface.depth(from: middle - off * simd_normalize(e.n + e.m), along: -simd_normalize(e.n + e.m)))
                made[i] = min(max(shareOfThickness * thick, reach), material.cornerReach)
            }
        }
        return zip(sharp, reaches).map { Edge(a: $0.a, b: $0.b, reach: $1) }
    }

    /// The rounded inner corners of a part, judged as far below their surface as a sharp one is off its edge: printed PLA bars with notches rounded
    /// to 1 and 3 mm broke at about the load of sharp ones, so a rounding read right on its surface would look worse than no rounding at all.
    /// A fillet has a lot of plastic behind its middle. A bent hook has only its own thickness there: one nearly as round as that is no corner, and is
    /// read on its surface. So is a fillet much rounder than the part is thick, where the stress hardly gathers any more.
    static func roundings(_ surface: SurfaceMesh, _ material: PrintMaterial, size: Double) -> [Edge] {
        surface.innerRoundings(upTo: size / 2).flatMap { round -> [Edge] in
            func depth(_ e: (a: SIMD3<Double>, b: SIMD3<Double>, n: SIMD3<Double>)) -> Double {
                surface.depth(from: (e.a + e.b) / 2 - 0.05 * e.n, along: -e.n)
            }
            let thick = stride(from: 0, to: round.lines.count, by: max(1, round.lines.count / 12)).map { depth(round.lines[$0]) }.min() ?? 0
            let way = round.lines.reduce(SIMD3<Double>.zero) { $0 + $1.n }
            let behind = round.lines.max { simd_dot($0.n, way) < simd_dot($1.n, way) }.map(depth) ?? 0
            let share = min(max(min(2 - 2 * round.radius / max(behind, 1e-9), 2.5 - round.radius / max(thick, 1e-9)), 0), 1)
            let off = share * min(max(shareOfThickness * thick, reach), material.cornerReach)
            return off < 0.05 ? [] : round.lines.map { Edge(a: $0.a, b: $0.b, reach: off) }
        }
    }

    static func distance(_ p: SIMD3<Double>, _ e: Edge) -> Double {
        let d = e.b - e.a, t = min(max(simd_dot(p - e.a, d) / max(simd_length_squared(d), 1e-18), 0), 1)
        return simd_distance(p, e.a + t * d)
    }

    /// Points along the corners nearest the `hot` spots (the worst first), close enough together for a mesh of `reach`.
    static func points(along edges: [Edge], near hot: [SIMD3<Double>], within: Double, most: Int = 400) -> [SIMD3<Double>] {
        var out: [SIMD3<Double>] = [], done = Set<Int>()
        for h in hot {
            for (i, e) in edges.enumerated() where !done.contains(i) && distance(h, e) < within {
                done.insert(i)
                let steps = max(1, Int((simd_distance(e.a, e.b) / reach).rounded(.up)))
                for s in 0..<steps {
                    let p = e.a + (Double(s) + 0.5) / Double(steps) * (e.b - e.a)
                    if simd_distance(p, h) < 2 * within { out.append(p) }
                    if out.count >= most { return out }
                }
            }
        }
        return out
    }

    /// The nodes nearer a sharp corner than its reach, where the mesh is fine enough there to have others just beyond them. On a coarse mesh
    /// there are none, and the corner's own reading has to do.
    static func zone(_ mesh: TetMesh, nodes: Range<Int>, elements: Range<Int>, edges: [Edge]) -> Set<Int> {
        guard !edges.isEmpty else { return [] }
        // Which edges pass through each cell of a grid.
        let cell = 4.0
        func key(_ p: SIMD3<Double>) -> SIMD3<Int> { SIMD3(Int((p.x / cell).rounded(.down)), Int((p.y / cell).rounded(.down)), Int((p.z / cell).rounded(.down))) }
        var grid: [SIMD3<Int>: [Int]] = [:]
        for (i, e) in edges.enumerated() {
            let lo = key(simd_min(e.a, e.b) - e.reach), hi = key(simd_max(e.a, e.b) + e.reach)
            for x in lo.x...hi.x { for y in lo.y...hi.y { for z in lo.z...hi.z { grid[SIMD3(x, y, z), default: []].append(i) } } }
        }
        var near: [Int: Double] = [:]  // with the widest reach it is within
        for k in nodes {
            let p = mesh.nodes[k]
            if let r = (grid[key(p)] ?? []).lazy.filter({ distance(p, edges[$0]) < edges[$0].reach }).map({ edges[$0].reach }).max() { near[k] = r }
        }
        guard !near.isEmpty else { return [] }
        var rough = Set<Int>()
        for e in mesh.elements[elements] {
            let mine = e.n.map(Int.init).filter { near[$0] != nil }
            guard !mine.isEmpty else { continue }
            let c = e.n.prefix(4).map { mesh.nodes[Int($0)] }
            let longest = (0..<4).flatMap { i in (0..<i).map { simd_distance(c[i], c[$0]) } }.max() ?? 0
            rough.formUnion(mine.filter { longest > 3 * near[$0]! })
        }
        return Set(near.keys).subtracting(rough)
    }

    /// Points on the small full rounds of a part (holes, pegs), and how finely to mesh there so that they are round and not six-sided.
    static func rounds(_ body: KBody, _ s: StressRun.Surface, size: Double, coarse: Bool) -> [(point: SIMD3<Double>, size: Double)] {
        var faces: [UInt32: (area: Double, triangles: [Int])] = [:]
        let p = s.surface.positions
        for (i, t) in s.surface.triangles.enumerated() {
            let area = simd_length(simd_cross(p[Int(t.y)] - p[Int(t.x)], p[Int(t.z)] - p[Int(t.x)])) / 2
            faces[s.surface.triangleFace[i], default: (0, [])].area += area
            faces[s.surface.triangleFace[i]]!.triangles.append(i)
        }
        var found: [(face: UInt32, radius: Double, length: Double, axis: SIMD3<Double>, start: SIMD3<Double>)] = []
        for (f, v) in faces.sorted(by: { $0.key < $1.key }) {
            guard let c = try? body.faceCylinder(s.names[Int(f)]), c.radius * 0.55 < size, v.area > 0.8 * 2 * .pi * c.radius * c.length else { continue }
            found.append((f, c.radius, c.length, c.direction, c.start))
        }
        // Twelve sides, or eight on Coarse; fewer when there are so many holes that the test would take long.
        let budget = 6000.0
        var step = coarse ? 0.77 : 0.52
        let sides = found.reduce(0) { $0 + 2 * .pi * $1.length / ($1.radius * step * step) }
        if sides > budget { step *= (sides / budget).squareRoot() }
        var out: [(point: SIMD3<Double>, size: Double)] = []
        for c in found {
            let h = c.radius * step
            guard h < size else { continue }
            let across = simd_normalize(simd_cross(c.axis, abs(c.axis.x) < 0.9 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0))), other = simd_cross(c.axis, across)
            let rows = max(1, min(20, Int((c.length / (2 * h)).rounded(.up))))
            // It may start from either end of the axis: the points go on the side where the face is.
            let middle = (faces[c.face]?.triangles ?? []).reduce(SIMD3<Double>.zero) { $0 + p[Int(s.surface.triangles[$1].x)] } / Double(max(1, faces[c.face]?.triangles.count ?? 1))
            let way = simd_dot(middle - c.start, c.axis) < 0 ? -c.axis : c.axis
            for r in 0...rows {
                for k in 0..<6 {
                    let a = Double(k) * .pi / 3
                    out.append((c.start + Double(r) / Double(rows) * c.length * way + c.radius * (cos(a) * across + sin(a) * other), h))
                }
            }
        }
        return out
    }
}

/// A body that isn't in the test but sits on one that is (a cover on an arm) goes along when the bend is shown: how the tested part moves near
/// it, as one smooth curve through the moves of the nearest nodes.
struct StressCarry {
    private let middle: SIMD3<Double>, size: Double, terms: [[Double]]

    /// Nil when nothing of the test is near the box `lo`…`hi`.
    init?(_ o: StressOutcome, lo: SIMD3<Double>, hi: SIMD3<Double>) {
        let mid = (lo + hi) / 2, size = max(simd_length(hi - lo) / 2, 1e-6)
        let reach = 2.0
        let near = o.mesh.nodes.indices.filter { all(o.mesh.nodes[$0] .>= lo - reach) && all(o.mesh.nodes[$0] .<= hi + reach) }
        guard near.count >= 4 else { return nil }
        let step = max(1, near.count / 3000)
        var a = [[Double]](repeating: [Double](repeating: 0, count: 13), count: 10)
        for k in stride(from: 0, to: near.count, by: step) {
            let row = Self.row((o.mesh.nodes[near[k]] - mid) / size), d = o.result.displacement[near[k]]
            for i in 0..<10 {
                for j in 0..<10 { a[i][j] += row[i] * row[j] }
                for c in 0..<3 { a[i][10 + c] += row[i] * d[c] }
            }
        }
        // A little pull toward no bend keeps it steady where the nodes lie in a line or a plane.
        let n = Double(near.count / step)
        for i in 1..<10 { a[i][i] += (i < 4 ? 1e-6 : 1e-4) * n }
        for i in 0..<10 {
            guard let best = (i..<10).max(by: { abs(a[$0][i]) < abs(a[$1][i]) }), abs(a[best][i]) > 1e-12 else { return nil }
            a.swapAt(i, best)
            for r in 0..<10 where r != i {
                let f = a[r][i] / a[i][i]
                if f != 0 { for c in i..<13 { a[r][c] -= f * a[i][c] } }
            }
        }
        (middle, self.size) = (mid, size)
        terms = (0..<10).map { i in (0..<3).map { a[i][10 + $0] / a[i][i] } }
    }

    private static func row(_ q: SIMD3<Double>) -> [Double] { [1, q.x, q.y, q.z, q.x * q.x, q.y * q.y, q.z * q.z, q.x * q.y, q.y * q.z, q.z * q.x] }

    /// How far a point of the body goes, mm.
    func move(_ p: SIMD3<Double>) -> SIMD3<Double> {
        let row = Self.row((p - middle) / size)
        return (0..<10).reduce(.zero) { $0 + row[$1] * SIMD3(terms[$1][0], terms[$1][1], terms[$1][2]) }
    }
}

extension DocumentModel {
    /// The bodies as Test shows them: with the bend on, those beside a tested body move with it. The rest, and any other time all of them, stay.
    func carriedByBend(_ meshes: [BodyMesh]) -> [BodyMesh] {
        guard showStressBend, strengthOpen, let test = activeStressTest, let o = stressOutcomes[test.id], !stressStale(test.id) else { return meshes }
        let scale = StressView.bendScale(o), tested = Set(o.parts.map(\.id))
        return meshes.map { body in
            guard !tested.contains(body.id), let b = bodies.first(where: { $0.id == body.id })?.body.bounds,
                  let carry = StressCarry(o, lo: b.min, hi: b.max) else { return body }
            var moved = body
            func shift(_ values: inout [Float]) {
                for i in stride(from: 0, to: values.count - 2, by: 3) {
                    let p = SIMD3(Double(values[i]), Double(values[i + 1]), Double(values[i + 2])), d = scale * carry.move(p)
                    for c in 0..<3 { values[i + c] += Float(d[c]) }
                }
            }
            shift(&moved.mesh.positions)
            shift(&moved.mesh.segments)
            return moved
        }
    }
}

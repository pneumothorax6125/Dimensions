// Downloaded models. Many are meshes that don't quite close: a corner written twice a hair apart, a triangle missing, one the wrong way
// round. A slicer mends those on the quiet; to become a body here a mesh has to enclose a solid, so it is mended first. A mesh that is
// closed as it is stays untouched.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

/// Triangles with shared corners.
public struct TriangleMesh: Equatable, Sendable {
    public var points: [SIMD3<Double>]
    public var triangles: [SIMD3<Int32>]

    public init(points: [SIMD3<Double>] = [], triangles: [SIMD3<Int32>] = []) { self.points = points; self.triangles = triangles }

    /// The bytes of an STL file, binary or text. Nil if they aren't one.
    public init?(stl data: Data) {
        self.init()
        let count = data.count >= 84 ? (0..<4).reduce(0) { $0 | Int(data[data.startIndex + 80 + $1]) << (8 * $1) } : 0
        var corners: [SIMD3<Double>] = []
        if data.count >= 84, count > 0, data.count >= 84 + 50 * count {
            corners.reserveCapacity(3 * count)
            data.withUnsafeBytes { raw in
                for t in 0..<count {
                    for k in 0..<3 {
                        let at = 84 + 50 * t + 12 + 12 * k
                        func f(_ i: Int) -> Double { Double(Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at + 4 * i, as: UInt32.self)))) }
                        corners.append(SIMD3(f(0), f(1), f(2)))
                    }
                }
            }
        } else {
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let words = line.split(whereSeparator: \.isWhitespace)
                guard words.count == 4, words[0].lowercased() == "vertex", let x = Double(words[1]), let y = Double(words[2]), let z = Double(words[3]) else { continue }
                corners.append(SIMD3(x, y, z))
            }
        }
        guard corners.count >= 3, corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return nil }
        points = corners
        triangles = (0..<corners.count / 3).map { SIMD3(Int32(3 * $0), Int32(3 * $0 + 1), Int32(3 * $0 + 2)) }
    }

    /// As a binary STL file.
    public var stl: Data {
        var out = Data(count: 80)
        out.reserveCapacity(84 + 50 * triangles.count)
        withUnsafeBytes(of: UInt32(triangles.count).littleEndian) { out.append(contentsOf: $0) }
        for t in triangles {
            let a = points[Int(t.x)], b = points[Int(t.y)], c = points[Int(t.z)]
            let n = simd_cross(b - a, c - a), l = simd_length(n)
            for v in [l > 0 ? n / l : .zero, a, b, c] {
                for x in [v.x, v.y, v.z] { withUnsafeBytes(of: Float(x).bitPattern.littleEndian) { out.append(contentsOf: $0) } }
            }
            out.append(contentsOf: [0, 0])
        }
        return out
    }

    public static func + (a: TriangleMesh, b: TriangleMesh) -> TriangleMesh {
        let n = Int32(a.points.count)
        return TriangleMesh(points: a.points + b.points, triangles: a.triangles + b.triangles.map { $0 &+ SIMD3(repeating: n) })
    }

    public var bounds: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        guard let first = points.first else { return nil }
        return points.reduce((first, first)) { (simd_min($0.0, $1), simd_max($0.1, $1)) }
    }

    private var size: Double { bounds.map { simd_length($0.max - $0.min) } ?? 0 }

    private struct Edge: Hashable {
        var a: Int32, b: Int32
        var turned: Edge { Edge(a: b, b: a) }
    }

    private static func edges(_ t: SIMD3<Int32>) -> [Edge] { [Edge(a: t.x, b: t.y), Edge(a: t.y, b: t.z), Edge(a: t.z, b: t.x)] }

    /// Whether every edge has a triangle on either side, each the same way out: the mesh then encloses a solid.
    public var isClosed: Bool {
        var count: [Edge: Int] = [:]
        for t in triangles { for e in Self.edges(t) { count[e, default: 0] += 1 } }
        return !triangles.isEmpty && count.allSatisfy { $0.value == 1 && count[$0.key.turned] == 1 }
    }

    /// Corners nearer than `gap` become one, and what is left of triangles without an area goes.
    public func welded(_ gap: Double) -> TriangleMesh {
        let cell = max(gap, 1e-9)
        var grid: [SIMD3<Int64>: [Int32]] = [:], out: [SIMD3<Double>] = [], new = [Int32](repeating: 0, count: points.count)
        var exact: [SIMD3<Double>: Int32] = [:]  // most corners are written again and again, just the same
        for (i, p) in points.enumerated() {
            if let k = exact[p] { new[i] = k; continue }
            defer { exact[p] = new[i] }
            let c = SIMD3<Int64>((p.x / cell).rounded(.down).int, (p.y / cell).rounded(.down).int, (p.z / cell).rounded(.down).int)
            var found: Int32?
            search: for x in -1...1 { for y in -1...1 { for z in -1...1 {
                for k in grid[c &+ SIMD3(Int64(x), Int64(y), Int64(z))] ?? [] where simd_distance_squared(out[Int(k)], p) <= gap * gap { found = k; break search }
            } } }
            if let found { new[i] = found; continue }
            new[i] = Int32(out.count)
            grid[c, default: []].append(Int32(out.count))
            out.append(p)
        }
        let kept = triangles.map { SIMD3(new[Int($0.x)], new[Int($0.y)], new[Int($0.z)]) }.filter { $0.x != $0.y && $0.y != $0.z && $0.z != $0.x }
        return TriangleMesh(points: out, triangles: kept)
    }

    /// What was done to close a mesh.
    public struct Repair: Equatable, Sendable {
        public var holes = 0
        /// Triangles that were there twice, or stuck out where two others meet.
        public var removed = 0
        public var turned = 0
        /// It encloses a solid now.
        public var closed = false

        public var isNothing: Bool { holes == 0 && removed == 0 && turned == 0 }

        /// "3 holes closed and 12 stray triangles removed"
        public var words: String {
            var parts: [String] = []
            if holes > 0 { parts.append("\(holes) hole\(holes == 1 ? "" : "s") closed") }
            if removed > 0 { parts.append("\(removed) stray triangle\(removed == 1 ? "" : "s") removed") }
            if turned > 0 { parts.append("\(turned) triangle\(turned == 1 ? "" : "s") turned the right way out") }
            return parts.isEmpty ? "loose corners joined" : parts.count < 2 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
        }
    }

    /// The mesh made to enclose a solid, as far as that can be done.
    public func repaired() -> (mesh: TriangleMesh, repair: Repair) {
        let size = size
        // Corners a hair apart are one; when that leaves gaps, those a little further apart too, but never so far that detail goes.
        var best: (mesh: TriangleMesh, repair: Repair)?
        for gap in [1e-6 * size, 1e-5 * size, min(1e-4 * size, 0.02)] {
            let tried = welded(gap).closedUp()
            if tried.repair.closed { return tried }
            if best == nil { best = tried }
        }
        return best!
    }

    private func closedUp() -> (mesh: TriangleMesh, repair: Repair) {
        var repair = Repair(), tris: [SIMD3<Int32>] = []
        // The same triangle twice: once is enough. The same one from both sides is a sheet with nothing in it.
        var same: [SIMD3<Int32>: [Int]] = [:]
        for (i, t) in triangles.enumerated() { same[SIMD3(t.min(), t.x &+ t.y &+ t.z &- t.min() &- t.max(), t.max()), default: []].append(i) }
        /// Which way round its corners go, from the lowest number on.
        func isEven(_ t: SIMD3<Int32>) -> Bool { t.x == t.min() ? t.y < t.z : t.y == t.min() ? t.z < t.x : t.x < t.y }
        for list in same.values {
            guard list.count > 1 else { tris.append(triangles[list[0]]); continue }
            let ways = Set(list.map { isEven(triangles[$0]) })
            if ways.count == 1 { tris.append(triangles[list[0]]); repair.removed += list.count - 1 } else { repair.removed += list.count }
        }
        tris.sort { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }  // the same file gives the same body every time

        // Neighbours have to run along their common edge in opposite ways.
        func meetings(_ list: [SIMD3<Int32>]) -> [Edge: [Int]] {
            var out: [Edge: [Int]] = [:]
            for (i, t) in list.enumerated() { for e in Self.edges(t) { out[e.a < e.b ? e : e.turned, default: []].append(i) } }
            return out
        }
        // Flaps: a triangle with a free edge, on an edge where two others already meet.
        for _ in 0..<8 {
            let at = meetings(tris)
            var out = Set<Int>()
            for list in at.values where list.count > 2 {
                for i in list where Self.edges(tris[i]).contains(where: { at[$0.a < $0.b ? $0 : $0.turned]!.count == 1 }) { out.insert(i) }
            }
            if out.isEmpty { break }
            repair.removed += out.count
            tris = tris.enumerated().filter { !out.contains($0.offset) }.map(\.element)
        }
        let at = meetings(tris)
        var seen = [Bool](repeating: false, count: tris.count)
        for start in tris.indices where !seen[start] {
            var piece = [start], next = 0, turned: [Int] = []
            seen[start] = true
            while next < piece.count {
                let t = tris[piece[next]]
                next += 1
                for e in Self.edges(t) {
                    let both = at[e.a < e.b ? e : e.turned]!
                    guard both.count == 2 else { continue }
                    let other = both[0] == piece[next - 1] ? both[1] : both[0]
                    guard !seen[other] else { continue }
                    seen[other] = true
                    if Self.edges(tris[other]).contains(e) { tris[other] = SIMD3(tris[other].x, tris[other].z, tris[other].y); turned.append(other) }
                    piece.append(other)
                }
            }
            // The first one may have been the odd one out.
            repair.turned += min(turned.count, piece.count - turned.count)
        }

        // Holes: follow the free edges round and fill what they enclose.
        var open: [Int32: [Int32]] = [:]
        var there = Set<Edge>()
        for t in tris { for e in Self.edges(t) { there.insert(e) } }
        for e in there.sorted(by: { ($0.a, $0.b) < ($1.a, $1.b) }) where !there.contains(e.turned) { open[e.b, default: []].append(e.a) }
        for start in open.keys.sorted() {
            while open[start]?.isEmpty == false {
                var path = [start]
                while let to = open[path.last!]?.popLast() {
                    // Back at a corner it has been at: that much is a hole of its own.
                    guard let k = path.firstIndex(of: to) else { path.append(to); continue }
                    let loop = Array(path[k...])
                    path.removeSubrange((k + 1)...)
                    guard loop.count >= 3 else { continue }
                    tris += fill(loop)
                    repair.holes += 1
                    if path.count == 1, open[start]?.isEmpty != false { break }
                }
                if path.count > 1 { break }  // it doesn't come back
            }
        }
        var mesh = TriangleMesh(points: points, triangles: tris)
        mesh = mesh.withoutLoosePieces(&repair)
        // A flat sheet with a back to it closes too, round nothing.
        repair.closed = mesh.isClosed && abs(mesh.volume) > 1e-7 * pow(size, 3)
        return (mesh, repair)
    }

    /// What it encloses, mm³.
    public var volume: Double {
        let o = points.first ?? .zero
        return triangles.reduce(0) { $0 + simd_dot(points[Int($1.x)] - o, simd_cross(points[Int($1.y)] - o, points[Int($1.z)] - o)) / 6 }
    }

    /// Pieces of a few triangles that still don't close, beside ones that do.
    private func withoutLoosePieces(_ repair: inout Repair) -> TriangleMesh {
        var parent = Array(points.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for t in triangles { let a = root(Int(t.x)); parent[root(Int(t.y))] = a; parent[root(Int(t.z))] = a }
        let pieces = Dictionary(grouping: triangles) { root(Int($0.x)) }
        guard pieces.count > 1 else { return self }
        let bad = pieces.filter { $0.value.count < 50 && !TriangleMesh(points: points, triangles: $0.value).isClosed }
        guard !bad.isEmpty, bad.count < pieces.count else { return self }
        repair.removed += bad.values.reduce(0) { $0 + $1.count }
        return TriangleMesh(points: points, triangles: triangles.filter { bad[root(Int($0.x))] == nil })
    }

    /// Triangles that close a hole with these corners round it, by cutting off one corner after the other.
    private func fill(_ loop: [Int32]) -> [SIMD3<Int32>] {
        // Seen along the way the hole mostly faces.
        var n = SIMD3<Double>.zero
        for (i, a) in loop.enumerated() {
            let p = points[Int(a)], q = points[Int(loop[(i + 1) % loop.count])]
            n += SIMD3((p.y - q.y) * (p.z + q.z), (p.z - q.z) * (p.x + q.x), (p.x - q.x) * (p.y + q.y))
        }
        n = simd_length(n) > 1e-18 ? simd_normalize(n) : SIMD3(0, 0, 1)
        let x = simd_normalize(abs(n.z) < 0.9 ? simd_cross(SIMD3(0, 0, 1), n) : simd_cross(SIMD3(0, 1, 0), n)), y = simd_cross(n, x)
        let flat = Dictionary(loop.map { ($0, SIMD2(simd_dot(points[Int($0)], x), simd_dot(points[Int($0)], y))) }, uniquingKeysWith: { a, _ in a })
        func area(_ a: Int32, _ b: Int32, _ c: Int32) -> Double {
            let p = flat[a]!, u = flat[b]! - p, v = flat[c]! - p
            return u.x * v.y - u.y * v.x
        }
        var left = loop, out: [SIMD3<Int32>] = []
        while left.count > 3 {
            var pick: Int?, best = -Double.infinity
            for i in left.indices {
                let a = left[(i + left.count - 1) % left.count], b = left[i], c = left[(i + 1) % left.count], s = area(a, b, c)
                guard s > 0 else { continue }
                let covers = left.contains { p in p != a && p != b && p != c && area(a, b, p) >= 0 && area(b, c, p) >= 0 && area(c, a, p) >= 0 }
                guard !covers else { continue }
                // The roundest first, so that no long slivers are left.
                let longest = max(simd_distance_squared(flat[a]!, flat[b]!), simd_distance_squared(flat[b]!, flat[c]!), simd_distance_squared(flat[c]!, flat[a]!))
                if s / longest > best { best = s / longest; pick = i }
            }
            let i = pick ?? 0  // folded over: any will do to close it
            out.append(SIMD3(left[(i + left.count - 1) % left.count], left[i], left[(i + 1) % left.count]))
            left.remove(at: i)
        }
        out.append(SIMD3(left[0], left[1], left[2]))
        return out
    }
}

private extension Double {
    var int: Int64 { Int64(exactly: self) ?? 0 }
}

/// A model file read, and each thing in it ready to become a body.
public struct ModelFile: Sendable {
    public struct Part: Sendable {
        public var name: String
        /// A STEP or an STL file.
        public var data: Data
        /// What had to be mended; nil when nothing had.
        public var repair: TriangleMesh.Repair?
    }

    public var parts: [Part]

    /// `one`: everything in the file as one body, however many things it holds.
    public init(_ data: Data, name: String, one: Bool = false) throws {
        guard data.starts(with: [0x50, 0x4B]) else {
            guard KBody.looksLikeSTL(data) else { parts = [Part(name: name, data: data)]; return }
            parts = [Self.part(name, nil, data)]
            return
        }
        let things = try ThreeMFReader.read(data)
        // Where a slicer had them on the plate says nothing here: the middle of it all goes to the middle, standing on the floor.
        let whole = things.map(\.mesh).reduce(TriangleMesh(), +)
        guard let b = whole.bounds else { throw KernelError(message: "the 3MF file has no shapes in it") }
        let move = SIMD3(-(b.min.x + b.max.x) / 2, -(b.min.y + b.max.y) / 2, -b.min.z)
        func moved(_ m: TriangleMesh) -> TriangleMesh { TriangleMesh(points: m.points.map { $0 + move }, triangles: m.triangles) }
        if one || things.count == 1 || things.count > Self.mostParts {
            parts = [Self.part(things.count == 1 && !things[0].name.isEmpty && !one ? things[0].name : name, moved(whole), nil)]
        } else {
            parts = things.enumerated().map { n, t in Self.part(t.name.isEmpty ? "\(name) \(n + 1)" : t.name, moved(t.mesh), nil) }
        }
    }

    /// More things than this in a file come in as one body.
    public static let mostParts = 20

    private static func part(_ name: String, _ mesh: TriangleMesh?, _ stl: Data?) -> Part {
        guard let mesh = mesh ?? stl.flatMap(TriangleMesh.init(stl:)) else { return Part(name: name, data: stl ?? Data()) }
        let size = mesh.bounds.map { simd_length($0.max - $0.min) } ?? 0
        if mesh.welded(1e-6 * size).isClosed { return Part(name: name, data: stl ?? mesh.stl) }
        let (fixed, repair) = mesh.repaired()
        // What can't be closed goes in as it was: the import may still make a body of the pieces that are.
        return repair.closed ? Part(name: name, data: fixed.stl, repair: repair) : Part(name: name, data: stl ?? mesh.stl)
    }
}

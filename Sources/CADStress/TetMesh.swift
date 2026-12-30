// The quadratic tetrahedral mesh a stress test runs on: 10-node tetrahedra and 6-node boundary triangles that know which
// face of the part they lie on.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import simd

/// A 10-node tetrahedron, nodes in CalculiX's (and Abaqus's) C3D10 order: the four corners, then the midpoints of the
/// edges 1-2, 2-3, 3-1, 1-4, 2-4, 3-4.
public struct Tet10: Sendable, Equatable {
    public var n: [UInt32]
    /// The corner pairs whose midpoints are nodes 5…10, 0-based.
    public static let edges: [(Int, Int)] = [(0, 1), (1, 2), (2, 0), (0, 3), (1, 3), (2, 3)]
}

/// A 6-node triangle on the surface, wound outward: three corners, then the midpoints of 1-2, 2-3, 3-1.
public struct BoundaryTriangle: Sendable, Equatable {
    public var n: [UInt32]
    public var face: UInt32
}

public struct TetMesh: Sendable {
    public var nodes: [SIMD3<Double>]
    public var elements: [Tet10]
    public var boundary: [BoundaryTriangle]
    public var faceNames: [String]
}

extension TetMesh {
    /// Several bodies' meshes as one, to solve together. Each keeps its own nodes (bodies touch only through ties); where
    /// each body's nodes, elements and faces start in the whole.
    public static func merged(_ meshes: [TetMesh]) -> (mesh: TetMesh, nodeStart: [Int], elementStart: [Int], faceStart: [UInt32]) {
        var out = TetMesh(nodes: [], elements: [], boundary: [], faceNames: [])
        var nodeStart: [Int] = [], elementStart: [Int] = [], faceStart: [UInt32] = []
        for m in meshes {
            let base = UInt32(out.nodes.count), fbase = UInt32(out.faceNames.count)
            nodeStart.append(out.nodes.count); elementStart.append(out.elements.count); faceStart.append(fbase)
            out.nodes += m.nodes
            out.elements += m.elements.map { Tet10(n: $0.n.map { $0 + base }) }
            out.boundary += m.boundary.map { BoundaryTriangle(n: $0.n.map { $0 + base }, face: $0.face + fbase) }
            out.faceNames += m.faceNames
        }
        return (out, nodeStart, elementStart, faceStart)
    }
}

/// How fine the mesh is, as a fraction of the part's size.
public enum MeshSize: String, Sendable, CaseIterable {
    case coarse, normal, fine
    public func maxSize(diagonal: Double) -> Double {
        switch self {
        case .coarse: diagonal / 15
        case .normal: diagonal / 30
        case .fine: diagonal / 60
        }
    }
}

extension VolumeMesher {
    /// More elements than this takes too long and too much memory; the mesher refuses before it starts.
    public static let maxElements = 150_000
    /// The same for all the bodies of a test together, counted as they are meshed (made finer where it matters).
    public static let maxJoined = 300_000

    /// Fills `surface` with 10-node tetrahedra about `size` mm across (smaller near each refine point).
    public static func mesh(_ surface: SurfaceMesh, faceNames: [String], size: Double,
                            refine: [(point: SIMD3<Double>, size: Double)] = [], ticket: MeshTicket? = nil) throws -> TetMesh {
        // Netgen cannot fill a surface wound inside out (it gives up partway); turn one the right way out first.
        var surface = surface
        let held = volume(of: surface)
        if held < 0 { surface.triangles = surface.triangles.map { SIMD3($0.x, $0.z, $0.y) } }
        // A regular tetrahedron with edge h holds h³ / (6√2).
        let estimate = Int(abs(held) / (0.1178 * size * size * size))
        if estimate > maxElements { throw StressError.tooDetailed(estimated: estimate) }
        /// One go with every size asked for `finer` times as small.
        func attempt(_ finer: Double, keepSmooth: Bool = true) throws -> (positions: [SIMD3<Double>], tets: [SIMD4<UInt32>], boundary: [SIMD3<UInt32>]) {
            let size = size * finer, refine = refine.map { (point: $0.point, size: $0.size * finer) }
            let raw = try tetrahedra(of: surface, maxSize: size, minSize: min(size / 20, (refine.map(\.size).min() ?? size) / 2), refine: refine, keepSmooth: keepSmooth, ticket: ticket)
            // Netgen can give up on part of a volume and still answer OK; a mesh that does not fill its own surface is a failure.
            // Its surface, not the part's: Netgen's triangles cut across curves, a percent or so on a coarse round part, and that
            // is no failure.
            let filled = raw.tets.reduce(0.0) { v, t in
                let (a, b, c, d) = (raw.positions[Int(t.x)], raw.positions[Int(t.y)], raw.positions[Int(t.z)], raw.positions[Int(t.w)])
                return v + simd_dot(b - a, simd_cross(c - a, d - a)) / 6
            }
            // Netgen gives its boundary back wound outward (see below), so it holds a positive volume.
            let enclosed = raw.boundary.reduce(0.0) { v, t in
                v + simd_dot(raw.positions[Int(t.x)], simd_cross(raw.positions[Int(t.y)], raw.positions[Int(t.z)])) / 6
            }
            if abs(filled - enclosed) > 1e-3 * enclosed {
                let percent = (filled / enclosed * 1000).rounded(.down) / 10
                throw StressError.meshFailed("only \(percent) % of the part could be filled")
            }
            return raw
        }
        // Whether Netgen finds its way over a surface can hang on the size alone: a bolt it got lost on at 2.47 mm is filled at a
        // little less. A surface that touches itself fails at every size, so it gets one go.
        func filled() throws -> (positions: [SIMD3<Double>], tets: [SIMD4<UInt32>], boundary: [SIMD3<UInt32>]) {
            do {
                return try attempt(1)
            } catch StressError.meshFailed(let why) {
                guard surface.pinch == nil else { throw StressError.meshFailed(why) }
                // Last without the smooth edges between faces: many short ones close together (rounded tooth feet, the seams of a loft
                // to a circle) are what it loses its way between. A triangle may then lie across two faces that meet smoothly, and
                // counts for the one its middle is on. It gives up within a second or so each time.
                for (finer, keep) in [(0.9, true), (0.75, true), (0.6, true), (1, false), (0.9, false), (0.75, false)] {
                    do { return try attempt(finer, keepSmooth: keep) } catch StressError.meshFailed { continue }
                }
                throw StressError.meshFailed(why)
            }
        }
        let raw = try filled()
        var nodes = raw.positions
        var midpoint: [SIMD2<UInt32>: UInt32] = [:]
        func mid(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let key = SIMD2(min(a, b), max(a, b))
            if let m = midpoint[key] { return m }
            let m = UInt32(nodes.count)
            nodes.append((nodes[Int(a)] + nodes[Int(b)]) / 2)
            midpoint[key] = m
            return m
        }
        let elements = raw.tets.map { t -> Tet10 in
            let c = [t.x, t.y, t.z, t.w]
            return Tet10(n: c + Tet10.edges.map { mid(c[$0.0], c[$0.1]) })
        }
        let finder = FaceFinder(surface)
        // Netgen gives an outward-wound surface's boundary back wound outward.
        let boundary = raw.boundary.map { tri -> BoundaryTriangle in
            let c = [tri.x, tri.y, tri.z]
            let (p, q, r) = (nodes[Int(c[0])], nodes[Int(c[1])], nodes[Int(c[2])])
            let face = finder.face(at: (p + q + r) / 3, normal: simd_normalize(simd_cross(q - p, r - p)),
                                   within: max(simd_distance(p, q), simd_distance(q, r), simd_distance(r, p)))
            return BoundaryTriangle(n: c + [mid(c[0], c[1]), mid(c[1], c[2]), mid(c[2], c[0])], face: face)
        }
        return TetMesh(nodes: nodes, elements: elements, boundary: boundary, faceNames: faceNames)
    }

    /// The volume a closed, outward-wound surface holds (divergence theorem).
    static func volume(of s: SurfaceMesh) -> Double {
        s.triangles.reduce(0) { v, t in
            let (a, b, c) = (s.positions[Int(t.x)], s.positions[Int(t.y)], s.positions[Int(t.z)])
            return v + simd_dot(a, simd_cross(b, c)) / 6
        }
    }
}

/// Finds the part's face under a point of Netgen's surface: the nearest input triangle facing about the same way.
/// Netgen's STL path remeshes the surface and does not say which patch a triangle came from.
struct FaceFinder {
    let surface: SurfaceMesh
    let normals: [SIMD3<Double>]
    let cell: Double
    let origin: SIMD3<Double>
    var grid: [SIMD3<Int32>: [Int]] = [:]

    init(_ surface: SurfaceMesh) {
        self.surface = surface
        let p = surface.positions
        normals = surface.triangles.map { t in
            let n = simd_cross(p[Int(t.y)] - p[Int(t.x)], p[Int(t.z)] - p[Int(t.x)])
            return simd_length(n) > 0 ? simd_normalize(n) : .zero
        }
        let lo = p.reduce(SIMD3(repeating: Double.infinity)) { simd_min($0, $1) }
        let hi = p.reduce(SIMD3(repeating: -Double.infinity)) { simd_max($0, $1) }
        origin = lo
        cell = max(simd_length(hi - lo) / 40, 1e-6)
        for (i, t) in surface.triangles.enumerated() {
            let (a, b, c) = (p[Int(t.x)], p[Int(t.y)], p[Int(t.z)])
            let l = key(simd_min(a, simd_min(b, c))), h = key(simd_max(a, simd_max(b, c)))
            for x in l.x...h.x { for y in l.y...h.y { for z in l.z...h.z { grid[SIMD3(x, y, z), default: []].append(i) } } }
        }
    }

    func key(_ p: SIMD3<Double>) -> SIMD3<Int32> { SIMD3<Int32>(((p - origin) / cell).rounded(.down)) }

    /// `within`: how far off its face the triangle can be, its own size.
    func face(at point: SIMD3<Double>, normal: SIMD3<Double>, within: Double) -> UInt32 {
        let k = key(point)
        // The nearest that faces about the same way, and the nearest that at least doesn't face away: a triangle across the corner of
        // a round edge can lean from every face it lies on, and must not go to one elsewhere on the part that happens to lean alike.
        var alike = (distance: Double.infinity, face: UInt32(0)), nearest = alike
        for ring in Int32(1)...Int32(40) {
            for x in (k.x - ring)...(k.x + ring) { for y in (k.y - ring)...(k.y + ring) { for z in (k.z - ring)...(k.z + ring) {
                for i in grid[SIMD3(x, y, z)] ?? [] {
                    let same = simd_dot(normals[i], normal)
                    guard same > 0 else { continue }
                    let t = surface.triangles[i]
                    let d = Self.distance(point, surface.positions[Int(t.x)], surface.positions[Int(t.y)], surface.positions[Int(t.z)])
                    if same > 0.866, d < alike.distance { alike = (d, surface.triangleFace[i]) }
                    if d < nearest.distance { nearest = (d, surface.triangleFace[i]) }
                }
            } } }
            let seen = Double(ring) * cell
            if alike.distance < seen || (nearest.distance < seen && within < seen) { break }
        }
        return alike.distance <= max(within, nearest.distance) ? alike.face : nearest.face
    }

    /// The distance from p to the triangle abc.
    static func distance(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0, d2 <= 0 { return simd_length(ap) }
        let bp = p - b, d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0, d4 <= d3 { return simd_length(bp) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 { return simd_length(p - (a + ab * (d1 / (d1 - d3)))) }
        let cp = p - c, d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0, d5 <= d6 { return simd_length(cp) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 { return simd_length(p - (a + ac * (d2 / (d2 - d6)))) }
        let va = d3 * d6 - d5 * d4
        if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 {
            return simd_length(p - (b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)))))
        }
        let denom = 1 / (va + vb + vc)
        return simd_length(p - (a + ab * (vb * denom) + ac * (vc * denom)))
    }
}

// How hard a print's infill is worked. The solver gives the stress solid plastic would have at the same stretch; the infill is thin walls, which
// carry only what runs along them, and which break at about half of that when they are sheared.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Dispatch
import Foundation
import simd

extension PrintFill {
    /// The stress to judge a spot of the infill by, set against the strength of the solid plastic. `s`: solid plastic's at the same stretch.
    ///
    /// Sheared, printed infill holds about half of what its share of the plastic would: gyroid cores of 10, 15 and 20 % broke at 0.43, 0.63
    /// and 1.04 MPa in plastic of 50 MPa (Junaedi et al. 2024, doi:10.3390/polym16121698), which is 0.48, 0.50 and 0.61 of the plain reckoning, and
    /// a 7.6 % honeycomb at 0.50 MPa, 0.49 of it for plastic of 35 MPa (Derevianko et al. 2021, doi:10.15407/pmach2021.04.071, who don't give theirs).
    /// Pulled, a bare 15 % gyroid held 2.48 MPa where the plain reckoning gives 1.28 (Sherrill and Bishay 2026, doi:10.3390/polym18233004). So
    /// shear counts double and a plain pull once, and what lies between by how much of it is shear.
    public func infillStress(_ s: StressTensor, _ m: PrintMaterial, up: SIMD3<Double>) -> StressTensor {
        let up = simd_normalize(up)
        guard uprightInfill else { return s * Self.shearCount(s) }
        return wallStresses(s, m, up: up).map { $0 * Self.shearCount($0) }.max { Self.work($0, m, up: up) < Self.work($1, m, up: up) } ?? s
    }

    /// 1 for a plain pull or squeeze, 2 for pure shear (pulled one way as hard as it is squeezed the other).
    static func shearCount(_ s: StressTensor) -> Double {
        let (low, high) = s.extremes, pull = max(high, 0), squeeze = max(-low, 0)
        return max(pull, squeeze) > 0 ? 1 + min(pull, squeeze) / max(pull, squeeze) : 1
    }

    /// The larger of how hard the plastic and the bond between its layers are worked, as a stress along the layers.
    private static func work(_ s: StressTensor, _ m: PrintMaterial, up: SIMD3<Double>) -> Double {
        let t = s.matrix * up, across = simd_dot(t, up), slide = simd_length(t - across * up)
        return max(m.equivalent(s), simd_length(SIMD2(max(across, 0), slide)) / m.layerFactor)
    }

    /// The stress in each family of upright infill walls, thin sheets standing along `up`: they are stretched and sheared in their own plane, and
    /// bent where the grid folds (a square cell of side l and wall t sheared by γ bends its walls to 1.5 E γ t/l, and t/l is half the density).
    /// A pattern whose walls run no known way is taken to have some running every way.
    func wallStresses(_ s: StressTensor, _ m: PrintMaterial, up: SIMD3<Double>) -> [StressTensor] {
        let e = m.youngsModulus, nu = m.poisson, sum = s.xx + s.yy + s.zz
        let strain = (1 + nu) / e * s.matrix - simd_double3x3(diagonal: SIMD3(repeating: nu * sum / e))
        return wallWays(up: up).map { t in
            let along = simd_dot(t, strain * t), rise = simd_dot(up, strain * up), slide = 2 * simd_dot(t, strain * up)
            let fold = 2 * abs(simd_dot(t, strain * simd_cross(up, t)))
            var pull = e / (1 - nu * nu) * (along + nu * rise)
            pull += (pull < 0 ? -1 : 1) * 0.75 * infill * e * fold
            let lift = e / (1 - nu * nu) * (rise + nu * along), shear = e / (2 * (1 + nu)) * slide
            func outer(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> simd_double3x3 { simd_double3x3(a * b.x, a * b.y, a * b.z) }
            return StressTensor(pull * outer(t, t) + lift * outer(up, up) + shear * (outer(t, up) + outer(up, t)))
        }
    }

    /// The ways the infill's walls run in the part, printed with `up` up. The part lies on the bed as the shortest turn brings it there, which is
    /// how Print lays it.
    func wallWays(up: SIMD3<Double>) -> [SIMD3<Double>] {
        let back = up.z < -0.999_999 ? simd_quatd(angle: .pi, axis: SIMD3(1, 0, 0)) : simd_quatd(from: SIMD3(0, 0, 1), to: up)
        return (infillLines.isEmpty ? stride(from: 0.0, to: 180, by: 15).map { $0 } : infillLines)
            .map { back.act(SIMD3(cos($0 * .pi / 180), sin($0 * .pi / 180), 0)) }
    }

    /// Those of a body's `nodes` that lie in its infill: deeper than the skin under every one of its `faces`, and not in a solid spot.
    public func infillNodes(_ mesh: TetMesh, nodes: Range<Int>, faces: Range<UInt32>, up: SIMD3<Double>, body: FeatureID) -> Set<Int> {
        guard !isSolid, !nodes.isEmpty else { return [] }
        let skins = SkinGrid(mesh, self, up: simd_normalize(up), faces: faces), spots = solidSpots.filter { $0.body == body }
        var inside = [Bool](repeating: false, count: nodes.count)
        inside.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let made = buffer
            let chunk = 256
            DispatchQueue.concurrentPerform(iterations: (nodes.count + chunk - 1) / chunk) { block in
                for i in block * chunk..<min((block + 1) * chunk, nodes.count) {
                    let p = mesh.nodes[nodes.lowerBound + i]
                    made[i] = !spots.contains { simd_distance($0.at, p) < $0.radius }
                        && !skins.near(p, p).contains { FaceFinder.distance(p, $0.a, $0.b, $0.c) <= $0.depth }
                }
            }
        }
        return Set(inside.indices.filter { inside[$0] }.map { nodes.lowerBound + $0 })
    }
}

/// The boundary's triangles with the depth of skin under each, in a grid of cells, to look only at those near a spot.
struct SkinGrid: Sendable {
    struct Skin { var a, b, c, lo, hi: SIMD3<Double>; var depth: Double }
    private var skins: [Skin], cell: Double, cells: [SIMD3<Int32>: [Int32]] = [:]

    /// `faces`: only those of the mesh's.
    init(_ mesh: TetMesh, _ fill: PrintFill, up: SIMD3<Double>, faces: Range<UInt32>? = nil) {
        var edges = 0.0
        skins = mesh.boundary.compactMap { t -> Skin? in
            if let faces, !faces.contains(t.face) { return nil }
            let (a, b, c) = (mesh.nodes[Int(t.n[0])], mesh.nodes[Int(t.n[1])], mesh.nodes[Int(t.n[2])])
            let n = simd_cross(b - a, c - a)
            edges += simd_distance(a, b)
            guard simd_length(n) > 0 else { return nil }
            let depth = fill.skin(simd_normalize(n), up: up)
            return Skin(a: a, b: b, c: c, lo: simd_min(a, simd_min(b, c)) - depth, hi: simd_max(a, simd_max(b, c)) + depth, depth: depth)
        }
        cell = max(2 * max(fill.walls, fill.top, fill.bottom), edges / Double(max(skins.count, 1)), 1e-3)
        for (i, s) in skins.enumerated() {
            let lo = key(s.lo), hi = key(s.hi)
            for x in lo.x...hi.x { for y in lo.y...hi.y { for z in lo.z...hi.z { cells[SIMD3(x, y, z), default: []].append(Int32(i)) } } }
        }
    }

    private func key(_ p: SIMD3<Double>) -> SIMD3<Int32> { SIMD3<Int32>((p / cell).rounded(.down)) }

    /// The triangles whose skin may reach into the box from `lo` to `hi`.
    func near(_ lo: SIMD3<Double>, _ hi: SIMD3<Double>) -> [Skin] {
        var close: [Skin] = [], seen = Set<Int32>()
        let from = key(lo), to = key(hi)
        for x in from.x...to.x { for y in from.y...to.y { for z in from.z...to.z {
            for i in cells[SIMD3(x, y, z)] ?? [] where seen.insert(i).inserted {
                let s = skins[Int(i)]
                if simd_reduce_min(simd_min(s.hi, hi) - simd_max(s.lo, lo)) >= 0 { close.append(s) }
            }
        } } }
        return close
    }
}

extension StressTensor {
    var matrix: simd_double3x3 { simd_double3x3(SIMD3(xx, xy, zx), SIMD3(xy, yy, yz), SIMD3(zx, yz, zz)) }

    init(_ m: simd_double3x3) { self.init(xx: m[0][0], yy: m[1][1], zz: m[2][2], xy: m[0][1], yz: m[1][2], zx: m[0][2]) }

    /// The smallest and largest of the three principal stresses.
    var extremes: (low: Double, high: Double) {
        let mean = (xx + yy + zz) / 3, d = matrix - simd_double3x3(diagonal: SIMD3(repeating: mean))
        let size = ((simd_length_squared(d[0]) + simd_length_squared(d[1]) + simd_length_squared(d[2])) / 6).squareRoot()
        guard size > 1e-12 * max(abs(mean), 1e-300) else { return (mean, mean) }
        let angle = acos(min(max((1 / size * d).determinant / 2, -1), 1)) / 3
        return (mean + 2 * size * cos(angle + 2 * .pi / 3), mean + 2 * size * cos(angle))
    }
}

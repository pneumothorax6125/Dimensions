// The 10-node (quadratic) tetrahedron: shape functions in volume coordinates, its stiffness, and strain and stress anywhere
// inside it. Quadratic tetrahedra bend properly; 4-node ones are far too stiff in bending.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import simd

/// A symmetric 3×3 tensor (stress, or strain with engineering shear: γ = 2ε).
public struct StressTensor: Sendable, Equatable {
    public var xx, yy, zz, xy, yz, zx: Double
    public init(xx: Double, yy: Double, zz: Double, xy: Double, yz: Double, zx: Double) {
        self.xx = xx; self.yy = yy; self.zz = zz; self.xy = xy; self.yz = yz; self.zx = zx
    }
    public static let zero = StressTensor(xx: 0, yy: 0, zz: 0, xy: 0, yz: 0, zx: 0)

    /// The von Mises equivalent stress: one number for how hard the material is worked, compared with its strength.
    public var vonMises: Double {
        let d = (xx - yy) * (xx - yy) + (yy - zz) * (yy - zz) + (zz - xx) * (zz - xx)
        return (0.5 * d + 3 * (xy * xy + yz * yz + zx * zx)).squareRoot()
    }

    var voigt: [Double] { [xx, yy, zz, xy, yz, zx] }
    init(voigt v: [Double]) { self.init(xx: v[0], yy: v[1], zz: v[2], xy: v[3], yz: v[4], zx: v[5]) }

    static func + (a: StressTensor, b: StressTensor) -> StressTensor { StressTensor(voigt: zip(a.voigt, b.voigt).map(+)) }
    static func * (a: StressTensor, s: Double) -> StressTensor { StressTensor(voigt: a.voigt.map { $0 * s }) }
}

extension PrintMaterial {
    /// MPa, one number for how hard a spot is worked, to set against `strength`. Von Mises where the plastic gives way the
    /// same squeezed or pulled (`compressionFactor` 1); for a brittle one, Drucker–Prager with m = compressionFactor:
    /// (m − 1)/(2m) · I₁ + (m + 1)/(2m) · von Mises, which is the pull itself in plain tension, a squeeze over m, and more
    /// than von Mises where it is pulled two ways at once. Never below 0 (squeezed from all sides it doesn't break).
    public func equivalent(_ s: StressTensor) -> Double {
        let m = compressionFactor
        guard m > 1 else { return s.vonMises }
        let i1 = s.xx + s.yy + s.zz
        return max(0, (m - 1) / (2 * m) * i1 + (m + 1) / (2 * m) * s.vonMises)
    }
}

public enum Tet10Element {
    /// The 4-point rule, exact for the quadratic products the stiffness needs; each point weighs 1/24 (the reference
    /// tetrahedron's volume, 1/6, shared four ways).
    public static let gaussPoints: [SIMD4<Double>] = {
        let a = 0.5854101966249685, b = 0.1381966011250105
        return [SIMD4(a, b, b, b), SIMD4(b, a, b, b), SIMD4(b, b, a, b), SIMD4(b, b, b, a)]
    }()
    static let gaussWeight = 1.0 / 24

    /// The ten nodes in volume coordinates.
    public static let nodeCoordinates: [SIMD4<Double>] = {
        let corners: [SIMD4<Double>] = [SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)]
        return corners + Tet10.edges.map { (corners[$0.0] + corners[$0.1]) / 2 }
    }()

    /// The derivatives of the ten shape functions in x, y, z at volume coordinates `l`, and the Jacobian's determinant.
    static func gradients(_ x: [SIMD3<Double>], at l: SIMD4<Double>) -> (grad: [SIMD3<Double>], detJ: Double) {
        // dN/dL for each node (N corner i = Li (2Li − 1); N edge ij = 4 Li Lj), then onto three free coordinates:
        // d/dξk = d/dLk − d/dL4.
        var dL = [SIMD4<Double>](repeating: .zero, count: 10)
        for i in 0..<4 { dL[i][i] = 4 * l[i] - 1 }
        for (k, (i, j)) in Tet10.edges.enumerated() { dL[4 + k][i] = 4 * l[j]; dL[4 + k][j] = 4 * l[i] }
        let dXi = dL.map { SIMD3($0.x - $0.w, $0.y - $0.w, $0.z - $0.w) }
        var j = simd_double3x3()  // columns: ∂x/∂ξk
        for a in 0..<10 {
            j.columns.0 += x[a] * dXi[a].x
            j.columns.1 += x[a] * dXi[a].y
            j.columns.2 += x[a] * dXi[a].z
        }
        // ∇N = J⁻ᵀ dN/dξ, with J's columns the derivatives of x along each ξ.
        let inverseT = j.inverse.transpose
        return (dXi.map { inverseT * $0 }, j.determinant)
    }

    /// The strain-displacement matrix, 6 × 30 row-major, Voigt order xx, yy, zz, xy, yz, zx (engineering shear).
    static func bMatrix(_ grad: [SIMD3<Double>]) -> [Double] {
        var b = [Double](repeating: 0, count: 6 * 30)
        for a in 0..<10 {
            let g = grad[a], c = 3 * a
            b[0 * 30 + c] = g.x
            b[1 * 30 + c + 1] = g.y
            b[2 * 30 + c + 2] = g.z
            b[3 * 30 + c] = g.y; b[3 * 30 + c + 1] = g.x
            b[4 * 30 + c + 1] = g.z; b[4 * 30 + c + 2] = g.y
            b[5 * 30 + c] = g.z; b[5 * 30 + c + 2] = g.x
        }
        return b
    }

    /// The isotropic elasticity matrix, 6 × 6 row-major.
    static func dMatrix(_ m: PrintMaterial) -> [Double] {
        let e = m.youngsModulus, nu = m.poisson
        let lambda = e * nu / ((1 + nu) * (1 - 2 * nu)), mu = e / (2 * (1 + nu))
        var d = [Double](repeating: 0, count: 36)
        for i in 0..<3 { for k in 0..<3 { d[i * 6 + k] = lambda }; d[i * 6 + i] = lambda + 2 * mu }
        for i in 3..<6 { d[i * 6 + i] = mu }
        return d
    }

    /// The element's stiffness, 30 × 30 row-major, degrees of freedom ordered node by node (x, y, z).
    public static func stiffness(_ x: [SIMD3<Double>], _ m: PrintMaterial) -> [Double] {
        let d = dMatrix(m)
        var k = [Double](repeating: 0, count: 900)
        var db = [Double](repeating: 0, count: 6 * 30)
        for xi in gaussPoints {
            let (grad, detJ) = gradients(x, at: xi)
            let b = bMatrix(grad)
            // DB, then Bᵀ(DB) weighted.
            for r in 0..<6 {
                for c in 0..<30 {
                    var s = 0.0
                    for t in 0..<6 { s += d[r * 6 + t] * b[t * 30 + c] }
                    db[r * 30 + c] = s
                }
            }
            let w = gaussWeight * abs(detJ)
            for r in 0..<30 {
                for c in r..<30 {
                    var s = 0.0
                    for t in 0..<6 { s += b[t * 30 + r] * db[t * 30 + c] }
                    k[r * 30 + c] += w * s
                }
            }
        }
        for r in 0..<30 { for c in 0..<r { k[r * 30 + c] = k[c * 30 + r] } }
        return k
    }

    /// The strain at volume coordinates `xi` for nodal displacements `u` (engineering shear).
    public static func strain(_ x: [SIMD3<Double>], _ u: [SIMD3<Double>], at xi: SIMD4<Double>) -> StressTensor {
        let grad = gradients(x, at: xi).grad
        var e = StressTensor.zero
        for a in 0..<10 {
            let g = grad[a], d = u[a]
            e.xx += g.x * d.x; e.yy += g.y * d.y; e.zz += g.z * d.z
            e.xy += g.y * d.x + g.x * d.y
            e.yz += g.z * d.y + g.y * d.z
            e.zx += g.z * d.x + g.x * d.z
        }
        return e
    }

    /// The stress at volume coordinates `xi` (MPa).
    public static func stress(_ x: [SIMD3<Double>], _ u: [SIMD3<Double>], at xi: SIMD4<Double>, _ m: PrintMaterial) -> StressTensor {
        let e = strain(x, u, at: xi).voigt, d = dMatrix(m)
        return StressTensor(voigt: (0..<6).map { r in (0..<6).reduce(0) { $0 + d[r * 6 + $1] * e[$1] } })
    }
}

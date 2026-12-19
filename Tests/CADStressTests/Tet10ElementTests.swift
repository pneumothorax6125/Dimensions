// The 10-node tetrahedron: symmetric, no force from a rigid move, and exact for a constant strain (the patch test).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
import simd
import CADCore
@testable import CADStress

@Suite struct Tet10ElementTests {
    /// A deliberately lopsided tetrahedron, with its edge midpoints.
    static let nodes: [SIMD3<Double>] = {
        let c: [SIMD3<Double>] = [SIMD3(0.3, -0.2, 0.1), SIMD3(4.1, 0.4, -0.3), SIMD3(1.2, 3.7, 0.5), SIMD3(0.9, 1.1, 2.9)]
        return c + Tet10.edges.map { (c[$0.0] + c[$0.1]) / 2 }
    }()
    static let steel = PrintMaterial.steelForTests

    static func multiply(_ k: [Double], _ u: [Double]) -> [Double] {
        (0..<30).map { r in (0..<30).reduce(0) { $0 + k[r * 30 + $1] * u[$1] } }
    }

    @Test func theStiffnessIsSymmetric() {
        let k = Tet10Element.stiffness(Self.nodes, Self.steel)
        let largest = k.map(abs).max() ?? 0
        for r in 0..<30 { for c in 0..<30 { #expect(abs(k[r * 30 + c] - k[c * 30 + r]) < 1e-9 * largest) } }
    }

    @Test func aRigidMoveMakesNoForce() {
        let k = Tet10Element.stiffness(Self.nodes, Self.steel)
        let largest = k.map(abs).max() ?? 0
        let moves: [(SIMD3<Double>) -> SIMD3<Double>] = [
            { _ in SIMD3(1, 0, 0) }, { _ in SIMD3(0, 1, 0) }, { _ in SIMD3(0, 0, 1) },
            { p in simd_cross(SIMD3(1, 0, 0), p) }, { p in simd_cross(SIMD3(0, 1, 0), p) }, { p in simd_cross(SIMD3(0, 0, 1), p) },
        ]
        for move in moves {
            let u = Self.nodes.flatMap { p in let d = move(p); return [d.x, d.y, d.z] }
            let f = Self.multiply(k, u)
            let size = u.map(abs).max() ?? 1
            #expect(f.map(abs).max()! < 1e-9 * largest * size)
        }
    }

    @Test func aConstantStrainIsReproducedExactly() {
        // u = (1e-3 x, -3e-4 y, 2e-4 z + 1e-4 x): εxx = 1e-3, εyy = -3e-4, εzz = 2e-4, γzx = 1e-4.
        let u = Self.nodes.map { p in SIMD3(1e-3 * p.x, -3e-4 * p.y, 2e-4 * p.z + 1e-4 * p.x) }
        for xi in Tet10Element.gaussPoints + Tet10Element.nodeCoordinates {
            let e = Tet10Element.strain(Self.nodes, u, at: xi)
            #expect(abs(e.xx - 1e-3) < 1e-12 && abs(e.yy + 3e-4) < 1e-12 && abs(e.zz - 2e-4) < 1e-12)
            #expect(abs(e.xy) < 1e-12 && abs(e.yz) < 1e-12 && abs(e.zx - 1e-4) < 1e-12, "engineering shear strains")
        }
    }

    @Test func aConstantStrainGivesHookesStress() {
        // Pure stretch along x with the sides free: σxx = E εxx, the rest 0.
        let nu = Self.steel.poisson
        let u = Self.nodes.map { p in SIMD3(1e-3 * p.x, -nu * 1e-3 * p.y, -nu * 1e-3 * p.z) }
        let s = Tet10Element.stress(Self.nodes, u, at: Tet10Element.gaussPoints[0], Self.steel)
        #expect(abs(s.xx - 210) < 1e-9)
        #expect(abs(s.yy) < 1e-9 && abs(s.zz) < 1e-9 && abs(s.xy) < 1e-9)
    }

    @Test func vonMisesOfPureTension() {
        #expect(StressTensor(xx: 10, yy: 0, zz: 0, xy: 0, yz: 0, zx: 0).vonMises == 10)
        // Pure shear τ: √3 τ.
        #expect(abs(StressTensor(xx: 0, yy: 0, zz: 0, xy: 5, yz: 0, zx: 0).vonMises - 5 * 3.0.squareRoot()) < 1e-12)
    }
}

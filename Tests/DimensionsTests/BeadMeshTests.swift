// The beads drawn from sliced G-code: their cross-section, their normals, and how moves join into one bead.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct BeadMeshTests {
    /// G-code for one layer at z 0.2 (0.2 mm thick, 0.42 mm lines): an outer wall through `points`, each a move from the last.
    static func wall(_ points: [SIMD2<Float>], feature: String = "Outer wall") -> GCodeToolpaths {
        var g = "M83\n; CHANGE_LAYER\n; Z_HEIGHT: 0.2\n; LAYER_HEIGHT: 0.2\n; FEATURE: \(feature)\n; LINE_WIDTH: 0.42\n"
        g += "G1 X\(points[0].x) Y\(points[0].y) Z.2 F42000\n"
        for p in points.dropFirst() { g += "G1 X\(p.x) Y\(p.y) E.5\n" }
        return GCodeToolpaths.parse(g)
    }

    private func position(_ v: FaceVertex) -> SIMD3<Float> { SIMD3(v.px, v.py, v.pz) }
    private func normal(_ v: FaceVertex) -> SIMD3<Float> { SIMD3(v.nx, v.ny, v.nz) }

    /// How many separate pieces the triangles make (triangles sharing a vertex are one piece).
    private func pieces(_ m: BeadMesh) -> Int {
        var parent = Array(0..<m.vertices.count)
        func root(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for t in stride(from: 0, to: m.indices.count, by: 3) {
            let a = root(Int(m.indices[t]))
            for k in 1..<3 { let b = root(Int(m.indices[t + k])); if a != b { parent[b] = a } }
        }
        return Set(m.indices.map { root(Int($0)) }).count
    }

    @Test func aBeadIsAsWideAsItsLineAndAsTallAsItsLayer() throws {
        let m = BeadMesh.make(Self.wall([SIMD2(0, 0), SIMD2(10, 0)]))
        try #require(!m.vertices.isEmpty && m.indices.count % 3 == 0)
        #expect(m.indices.allSatisfy { Int($0) < m.vertices.count })
        #expect(m.outerSegments == 1 && m.outerIndexCount == m.indices.count)
        // The full ring at the move's start (the rounded end lies before it): the line's width across, the layer's height up,
        // standing on the layer below.
        let middle = m.vertices.map(position).filter { abs($0.x) < 1e-4 }
        #expect(middle.count == BeadMesh.ringSize)
        let ys = middle.map(\.y), zs = middle.map(\.z)
        #expect(abs(ys.max()! - 0.21) < 0.005 && abs(ys.min()! + 0.21) < 0.005, "0.42 mm wide: \(ys.min()!)…\(ys.max()!)")
        #expect(abs(zs.min()! - 0) < 0.01 && abs(zs.max()! - 0.2) < 0.01, "from the layer below to the nozzle: \(zs.min()!)…\(zs.max()!)")
        // The rounded ends reach half a line past the move's ends, as the round nozzle leaves them.
        let xs = m.vertices.map(\.px)
        #expect(abs(xs.min()! + 0.21) < 0.01 && abs(xs.max()! - 10.21) < 0.01, "ends: \(xs.min()!)…\(xs.max()!)")
    }

    /// A long move at a slant to the axes is cut into shorter lengths (the path tracer finds triangles by boxes square to the
    /// axes, and a long slanted sliver's box holds its neighbours too); one along an axis stays whole, and both look the same.
    @Test func aLongSlantedMoveIsCutIntoShorterLengths() {
        let straight = BeadMesh.make(Self.wall([SIMD2(0, 0), SIMD2(40, 0)]))
        let slanted = BeadMesh.make(Self.wall([SIMD2(0, 0), SIMD2(28.2843, 28.2843)]))
        let caps = 2 * 3 * BeadMesh.ringSize
        #expect(straight.vertices.count == caps, "along an axis: the rounded ends' rings and nothing between")
        let between = (slanted.vertices.count - caps) / BeadMesh.ringSize
        #expect(between >= 4 && between <= 63, "40 mm at 45°: \(between) rings between its ends")
        #expect(slanted.outerSegments == 1 && pieces(slanted) == 1, "still one bead")
        // Every ring between lies on the move: its corners are within half a line of the line y = x.
        for v in slanted.vertices { #expect(abs(v.px - v.py) < 0.21 * Float(2).squareRoot() + 0.03) }
    }

    @Test func normalsAreUnitLengthAndPointOutOfTheBead() {
        let m = BeadMesh.make(Self.wall([SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 6), SIMD2(10.5, 12)]))
        for v in m.vertices {
            #expect(abs(simd_length(normal(v)) - 1) < 1e-3)
        }
        // Round the full ring at the first point, each normal points away from the bead's axis, and so does every normal of
        // the rounded end before it, away from the point.
        let axis = SIMD3<Float>(0, 0, 0.1)
        let start = m.vertices.filter { $0.px < 1e-4 && abs($0.py) < 0.5 }
        #expect(start.count >= 3 * BeadMesh.ringSize, "the first ring and at least two of its rounded end")
        for v in start where simd_distance(position(v), axis) > 1e-4 {
            #expect(simd_dot(normal(v), position(v) - axis) > 0)
        }
        // The sides of a wall are steep, its top and bottom flat: the normals round the stadium turn from across to up.
        let middle = m.vertices.filter { abs($0.px) < 1e-4 }
        #expect(middle.contains { abs($0.ny) > 0.99 } && middle.contains { $0.nz > 0.95 } && middle.contains { $0.nz < -0.95 })
        // Every corner knows the way across its bead (here along Y, the move runs along X), and that the bead is a wall.
        for (v, b) in zip(m.vertices, m.beside) where abs(v.px) < 1e-4 {
            #expect(abs(b.y) > 120 && b.x == 0 && b.z == 0 && b.w == BeadMesh.wall, "beside \(b)")
        }
    }

    @Test func movesThatFollowOnAreOneBeadWithARoundCorner() {
        // A square corner: the two moves make one piece, with no rounded ends at the corner.
        let corner = BeadMesh.make(Self.wall([SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10)]))
        #expect(pieces(corner) == 1)
        let joint = SIMD3<Float>(10, 0, 0.1)
        // The outside of the corner is round: nothing reaches further from the corner point than half the line.
        let near = corner.vertices.map(position).filter { simd_distance($0, joint) < 1 }
        #expect(near.allSatisfy { simd_length(SIMD2($0.x - 10, $0.y)) < 0.215 })
        // A rounded end narrows to a point on the bead's axis; a joint keeps the bead its full size.
        #expect(!near.contains { simd_distance($0, joint) < 0.01 })
        // A gentle bend keeps the bead's width (mitred, not pinched or swollen).
        let bend = BeadMesh.make(Self.wall([SIMD2(0, 0), SIMD2(10, 0), SIMD2(20, 0.9)]))
        #expect(pieces(bend) == 1)
        let atBend = bend.vertices.map(position).filter { abs($0.x - 10) < 0.3 }.map { abs($0.y) }
        #expect(atBend.max()! > 0.205 && atBend.max()! < 0.23, "half width at the bend: \(atBend.max()!)")
    }

    @Test func aLoopStopsAndStartsAtItsSeam() {
        // A closed loop's bead ends at its first point, where it began: two rounded ends meet there, which is the seam. Each
        // comes to its tip half a line past the point, along its own move (back along the first, on along the last).
        let loop = BeadMesh.make(Self.wall([SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10), SIMD2(0, 0)]))
        let tips = loop.vertices.map(position)
        #expect(tips.contains { simd_distance($0, SIMD3(-0.21, 0, 0.1)) < 0.01 }, "the start's rounded end")
        #expect(tips.contains { simd_distance($0, SIMD3(0, -0.21, 0.1)) < 0.01 }, "the end's rounded end")
        #expect(pieces(loop) == 1)
        // Moves that do not follow on (a travel between them) are separate beads.
        let apart = BeadMesh.make(GCodeToolpaths.parse("""
            M83
            ; CHANGE_LAYER
            ; Z_HEIGHT: 0.2
            ; LAYER_HEIGHT: 0.2
            ; FEATURE: Top surface
            ; LINE_WIDTH: 0.42
            G1 X0 Y0 Z.2
            G1 X10 Y0 E.5
            G1 X10 Y0.4
            G1 X0 Y0.4 E.5
            """))
        #expect(pieces(apart) == 2)
    }

    @Test func theInsideBeadsComeAfterTheOutsideOnes() {
        let outer = Self.wall([SIMD2(0, 0), SIMD2(10, 0)])
        let inner = Self.wall([SIMD2(0, 1), SIMD2(10, 1), SIMD2(10, 3)], feature: "Sparse infill")
        let m = BeadMesh.make(outer, inner: inner)
        #expect(m.outerSegments == 1 && m.innerSegments == 2)
        #expect(m.outerIndexCount > 0 && m.outerIndexCount < m.indices.count)
        let inside = m.indices[m.outerIndexCount...].map { m.vertices[Int($0)].py }
        #expect(inside.allSatisfy { $0 > 0.5 }, "the inside beads are the infill's")
        #expect(m.beside.count == m.vertices.count)
        // The infill's lines lie side by side, the wall's beads stacked: each corner says which.
        #expect(m.indices[m.outerIndexCount...].allSatisfy { m.beside[Int($0)].w == BeadMesh.surfaceLine })
        #expect(m.indices[..<m.outerIndexCount].allSatisfy { m.beside[Int($0)].w == BeadMesh.wall })
    }
}

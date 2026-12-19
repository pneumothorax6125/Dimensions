// Netgen fills closed surfaces with tetrahedra that keep the volume and the surface.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
import simd
@testable import CADStress

@Suite struct VolumeMesherTests {
    @Test func aCubeBecomesTetrahedra() throws {
        let cube = TestShapes.box(SIMD3(10, 10, 10)).surface
        let m = try VolumeMesher.tetrahedra(of: cube, maxSize: 3)
        #expect(m.tets.count > 50, "\(m.tets.count) tetrahedra")
        var volume = 0.0
        var inverted = 0
        for t in m.tets {
            let v = TestShapes.signedVolume(m.positions[Int(t.x)], m.positions[Int(t.y)], m.positions[Int(t.z)], m.positions[Int(t.w)])
            if v <= 0 { inverted += 1 }
            volume += abs(v)
        }
        #expect(abs(volume - 1000) < 1e-6 * 1000, "volume \(volume)")
        #expect(inverted == 0)
        for tri in m.boundary {
            for i in [tri.x, tri.y, tri.z] {
                let p = m.positions[Int(i)]
                let onSurface = [p.x, p.y, p.z].contains { abs($0) < 1e-9 || abs($0 - 10) < 1e-9 }
                #expect(onSurface, "a boundary corner inside the cube: \(p)")
            }
        }
    }

    static let size = SIMD3<Double>(20, 10, 5)
    static func boxMesh() throws -> TetMesh {
        let (surface, names) = TestShapes.box(size)
        return try VolumeMesher.mesh(surface, faceNames: names, size: 2.5)
    }

    @Test func everyBoundaryTriangleKnowsItsFace() throws {
        let m = try Self.boxMesh()
        let s = Self.size
        // Which coordinate each named face holds fixed, and at what value.
        let planes: [String: (Int, Double)] = ["x-": (0, 0), "x+": (0, s.x), "y-": (1, 0), "y+": (1, s.y),
                                               "bottom": (2, 0), "top": (2, s.z)]
        var seen = Set<String>()
        for tri in m.boundary {
            let name = m.faceNames[Int(tri.face)]
            seen.insert(name)
            let (axis, value) = try #require(planes[name])
            for i in tri.n.prefix(3) {
                #expect(abs(m.nodes[Int(i)][axis] - value) < 1e-9, "a triangle called \(name) is not on it")
            }
        }
        #expect(seen == Set(planes.keys))
    }

    @Test(arguments: [false, true]) func boundaryTrianglesFaceOutward(insideOut: Bool) throws {
        var (surface, names) = TestShapes.box(Self.size)
        if insideOut { surface.triangles = surface.triangles.map { SIMD3($0.x, $0.z, $0.y) } }
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 2.5)
        let middle = Self.size / 2
        for tri in m.boundary {
            let (a, b, c) = (m.nodes[Int(tri.n[0])], m.nodes[Int(tri.n[1])], m.nodes[Int(tri.n[2])])
            #expect(simd_dot(simd_cross(b - a, c - a), (a + b + c) / 3 - middle) > 0)
        }
    }

    @Test func midpointsSitHalfway() throws {
        let m = try Self.boxMesh()
        for e in m.elements {
            for (k, (i, j)) in Tet10.edges.enumerated() {
                let mid = (m.nodes[Int(e.n[i])] + m.nodes[Int(e.n[j])]) / 2
                #expect(simd_distance(m.nodes[Int(e.n[4 + k])], mid) < 1e-12)
            }
        }
        for tri in m.boundary {
            for (k, (i, j)) in [(0, 1), (1, 2), (2, 0)].enumerated() {
                let mid = (m.nodes[Int(tri.n[i])] + m.nodes[Int(tri.n[j])]) / 2
                #expect(simd_distance(m.nodes[Int(tri.n[3 + k])], mid) < 1e-12)
            }
        }
    }

    @Test func aSharedMidpointIsOneNode() throws {
        let m = try Self.boxMesh()
        var corners = Set<UInt32>(), edges = Set<SIMD2<UInt32>>()
        for e in m.elements {
            corners.formUnion(e.n.prefix(4))
            for (i, j) in Tet10.edges { edges.insert(SIMD2(min(e.n[i], e.n[j]), max(e.n[i], e.n[j]))) }
        }
        #expect(m.nodes.count == corners.count + edges.count)
    }

    /// Two faces that meet without a crease (the top of a box cut in two halves) keep their boundary: no triangle crosses it,
    /// so a hold or a push on one half stays on that half.
    @Test func aBoundaryBetweenFacesThatMeetSmoothlyIsKept() throws {
        var (surface, names) = TestShapes.box(SIMD3(20, 10, 5))
        let top = UInt32(names.firstIndex(of: "top")!)
        // Replace the top's two triangles with four, split at x = 7 (off the middle, so Netgen would not land there by chance).
        let keep = surface.triangles.indices.filter { surface.triangleFace[$0] != top }
        surface.triangles = keep.map { surface.triangles[$0] }
        surface.triangleFace = keep.map { surface.triangleFace[$0] }
        let base = UInt32(surface.positions.count)
        surface.positions += [SIMD3(7, 0, 5), SIMD3(7, 10, 5)]
        let (a, b, c, d) = (UInt32(4), UInt32(5), UInt32(6), UInt32(7))  // the box's top corners (0,0) (20,0) (20,10) (0,10)
        let left = UInt32(names.count)
        names.append("top-left")
        surface.triangles += [SIMD3(a, base, base + 1), SIMD3(a, base + 1, d), SIMD3(base, b, c), SIMD3(base, c, base + 1)]
        surface.triangleFace += [left, left, top, top]
        // The side faces' top edges now have a point in them too, so the surface stays closed.
        for (i, t) in surface.triangles.enumerated() {
            if t == SIMD3(0, 5, 4) { surface.triangles[i] = SIMD3(0, 5, base); surface.triangles.append(SIMD3(0, base, 4)) }
            if t == SIMD3(3, 7, 6) { surface.triangles[i] = SIMD3(3, 7, base + 1); surface.triangles.append(SIMD3(3, base + 1, 6)) }
        }
        let added = surface.triangles.count - surface.triangleFace.count
        surface.triangleFace += [UInt32(names.firstIndex(of: "y-")!), UInt32(names.firstIndex(of: "y+")!)].prefix(added)
        let m = try VolumeMesher.mesh(surface, faceNames: names, size: 2.5)
        for tri in m.boundary where tri.face == left || tri.face == top {
            let xs = tri.n.prefix(3).map { m.nodes[Int($0)].x }
            if tri.face == left { #expect(xs.allSatisfy { $0 <= 7 + 1e-9 }, "a top-left triangle reaches \(xs.max()!)") }
            else { #expect(xs.allSatisfy { $0 >= 7 - 1e-9 }, "a top triangle reaches \(xs.min()!)") }
        }
    }

    @Test func aFarTooFineMeshIsRefusedBeforeMeshing() throws {
        let (surface, names) = TestShapes.box(SIMD3(100, 100, 100))
        let start = ContinuousClock.now
        #expect {
            try VolumeMesher.mesh(surface, faceNames: names, size: 0.2)
        } throws: { error in
            if case StressError.tooDetailed = error { return true }
            return false
        }
        #expect(ContinuousClock.now - start < .seconds(1))
    }
}

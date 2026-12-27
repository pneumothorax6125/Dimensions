// Where a print would start in mid-air: a spot of a body that is lower than everything next to it, off the bed, with plastic above it.
// Nothing holds its first layer, not even at one end, so it can't be bridged: a hook's tip, a peg under a shelf, a downward point.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import simd

public struct MidAirStart: Equatable, Sendable {
    /// Over the body's lowest point, mm.
    public var height: Double
    /// The faces that meet there.
    public var faces: Set<String>

    public init(height: Double, faces: Set<String>) { self.height = height; self.faces = faces }

    /// Points closer in height than this are level: a turned body's are not quite.
    static let level = 0.01

    /// The spots of a body as it lies after `pose`, lowest first. `clear`: how far over the lowest point counts as off the bed.
    public static func find(in mesh: Mesh, pose: PrintLayout.Pose = .init(), clear: Double = 0.2) -> [MidAirStart] {
        let (points, triangles, sources) = ThreeMF.weldedWithSources(mesh)
        guard !triangles.isEmpty, triangles.count <= PrintDetail.mostTriangles else { return [] }
        let p = points.map { pose.point(SIMD3<Double>($0)) }, bed = p.map(\.z).min()!

        var parent = Array(p.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        func sides(_ body: (Int, Int) -> Void) {
            for t in triangles { body(Int(t.0), Int(t.1)); body(Int(t.1), Int(t.2)); body(Int(t.2), Int(t.0)) }
        }
        sides { a, b in if abs(p[a].z - p[b].z) < level { parent[root(a)] = root(b) } }

        // A level spot with a way down from it is held by what is lower.
        var held = Set<Int>()
        sides { a, b in
            guard abs(p[a].z - p[b].z) >= level else { return }
            held.insert(root(p[a].z > p[b].z ? a : b))
        }
        var lowest: [Int: Double] = [:]
        for i in p.indices {
            let r = root(i)
            if !held.contains(r) { lowest[r] = min(lowest[r] ?? .infinity, p[i].z) }
        }
        lowest = lowest.filter { $0.value - bed > clear }
        guard !lowest.isEmpty else { return [] }

        // The floor of a pocket is a lowest spot too, but it looks up.
        var facing: [Int: Double] = [:], faces: [Int: Set<String>] = [:]
        for (n, t) in triangles.enumerated() {
            let c = [Int(t.0), Int(t.1), Int(t.2)], up = simd_cross(p[c[1]] - p[c[0]], p[c[2]] - p[c[0]]).z
            for r in Set(c.map(root)) where lowest[r] != nil {
                facing[r, default: 0] += up
                faces[r, default: []].insert(mesh.faceNames[Int(mesh.triangleFace[sources[n]])])
            }
        }
        return lowest.filter { (facing[$0.key] ?? 0) < 0 }.map { MidAirStart(height: $0.value - bed, faces: faces[$0.key] ?? []) }
            .sorted { $0.height < $1.height }
    }
}

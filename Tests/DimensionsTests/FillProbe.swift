// Not a test of its own: tries to fill one body of a saved part with Netgen, with the surface and the sizes varied, to find what it takes.
// FILL_PROBE=/path/part.dimensions MESH_BODY=id MESH_NEAR="face,face" MESH_SIZE=coarse,normal swift test --filter FillProbe
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd
import Testing
@testable import CADKernel
@testable import CADStress
@testable import Dimensions

@Suite struct FillProbe {
    static let environment = ProcessInfo.processInfo.environment

    @Test(.enabled(if: environment["FILL_PROBE"] != nil)) func run() throws {
        let env = Self.environment
        let doc = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: env["FILL_PROBE"]!)))
        let bodies = Regenerator.regenerate(doc, cache: RegenCache()).bodies
        let body = try #require(bodies.first { $0.id == env["MESH_BODY"] } ?? bodies.first).body
        let diagonal = try StressRun.surface(of: body).diagonal
        for word in (env["MESH_SIZE"] ?? "coarse,normal,fine").split(separator: ",") {
            let size = try #require(MeshSize(rawValue: String(word))).maxSize(diagonal: diagonal)
            for near in (env["MESH_NEAR"] ?? "").split(separator: ";", omittingEmptySubsequences: false) {
                // MESH_TRY: "how much finer, the surface's fineness, minSize's share, close edges, 1 = also the pairs of smooth faces" each.
                for way in (env["MESH_TRY"] ?? "1 1 20 1 1").split(separator: ";") {
                    let v = way.split(separator: " ").compactMap { Double($0) }
                    let fine = try StressRun.surface(of: body, deflection: size / 10 * v[1])
                    let faces = Set(near.split(separator: ",").compactMap { n in fine.names.firstIndex(of: String(n)).map(UInt32.init) })
                    let tris = fine.surface.triangles, pos = fine.surface.positions
                    let on = tris.indices.filter { faces.contains(fine.surface.triangleFace[$0]) }
                    var refine = stride(from: 0, to: on.count, by: max(1, on.count / 300)).map { j -> (point: SIMD3<Double>, size: Double) in
                        let t = tris[on[j]]
                        return ((pos[Int(t.x)] + pos[Int(t.y)] + pos[Int(t.z)]) / 3, size / 3 * v[0])
                    }
                    let material = PrintMaterial.forFilament(line: nil)!
                    let sharp = StressCorners.edges(fine.surface, material)
                    refine += (StressCorners.rounds(body, fine, size: size, coarse: word == "coarse")
                        + StressCorners.points(along: sharp, near: [], within: size).map { (point: $0, size: StressCorners.reach) }).map { (point: $0.point, size: $0.size * v[0]) }
                    // MESH_OUT=folder: the surface as test data for VolumeMesherTests, to a thousandth of a millimetre and each point once.
                    if let folder = env["MESH_OUT"] {
                        var number: [SIMD3<Double>: UInt32] = [:], points: [SIMD3<Double>] = []
                        func once(_ i: UInt32) -> UInt32 {
                            let p = (pos[Int(i)] * 1000).rounded(.toNearestOrEven) / 1000
                            if let n = number[p] { return n }
                            points.append(p); number[p] = UInt32(points.count - 1)
                            return UInt32(points.count - 1)
                        }
                        var triangles: [SIMD3<UInt32>] = [], on: [UInt32] = []
                        for (t, face) in zip(tris, fine.surface.triangleFace) {
                            let c = SIMD3(once(t.x), once(t.y), once(t.z))
                            if c.x != c.y, c.y != c.z, c.z != c.x { triangles.append(c); on.append(face) }
                        }
                        struct Part: Encodable { var points: [SIMD3<Double>], triangles: [SIMD3<UInt32>], faces: [UInt32], finerAt: [SIMD4<Double>], size: Double }
                        let part = Part(points: points, triangles: triangles, faces: on, finerAt: refine.map { SIMD4(($0.point * 100).rounded(.toNearestOrEven) / 100, $0.size) }, size: size)
                        try JSONEncoder().encode(part).write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(body.faceNames.count)-\(word).json"))
                    }
                    let start = ContinuousClock.now
                    var said: String
                    do {
                        let h = size * v[0]
                        var surface = fine.surface
                        if v[4] == 0 { surface.triangleFace = surface.triangleFace.map { _ in 0 } }
                        let raw = try VolumeMesher.tetrahedra(of: surface, maxSize: h, minSize: min(h / v[2], (refine.map(\.size).min() ?? h) / 2), refine: refine, closeEdges: v[3] == 1)
                        let filled = raw.tets.reduce(0.0) { s, t in
                            let (a, b, c, d) = (raw.positions[Int(t.x)], raw.positions[Int(t.y)], raw.positions[Int(t.z)], raw.positions[Int(t.w)])
                            return s + simd_dot(b - a, simd_cross(c - a, d - a)) / 6
                        }
                        said = "OK \(raw.tets.count) tets, \(String(format: "%.1f", filled)) of \(String(format: "%.1f", body.volume))"
                    } catch { said = "FAILS \(error)" }
                    print("MESH \(word) \(String(format: "%.2f", size)) near [\(near)] way \(way) | \(tris.count) triangles, \(refine.count) finer | \(said) | \(ContinuousClock.now - start)")
                }
            }
        }
    }
}

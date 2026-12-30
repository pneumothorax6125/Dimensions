// A face that can't be cut into triangles used to be left out of an STL, a 3MF and the picture without a word.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CKernel
import Foundation
import simd
import Testing
@testable import CADKernel

/// A stub of duct that ends a few thousandths of a millimetre off the circle the bend starts on, with a vane across: thin crescents
/// are left between the two outlines, and the mesher gives up on the faces that end in them.
@Suite struct MeshHoleTests {
    typealias L = LoftJoinTests

    static func stub(corner: Double, flared: Bool, vane x: Double) throws -> KBody {
        let sections = flared ? [try L.section(65, half: 50.5, corner: 48), try L.section(75, half: 50.2, corner: 49.2), try L.section(85, half: 50, corner: corner)]
            : [try L.section(65, half: 50, corner: corner), try L.section(85, half: 50, corner: corner)]
        let wall = try KBody.loft(sections, ruled: false, featureID: "duct").shell(removing: ["duct.start", "duct.end"], thickness: 2.4, inside: false, featureID: "wall")
        func turned(_ s: KSketch, at p: SIMD2<Double>, _ id: String) throws -> KBody {
            try KBody.revolve([L.profile(s, at: p)], axisOrigin: SIMD3(100, 0, 85), axisDirection: SIMD3(0, 1, 0), angle: .pi / 2, featureID: id)
        }
        let ring = try KSketch(frame: L.frame(85))
        try ring.addCircle("i", center: .zero, radius: 50)
        try ring.addCircle("o", center: .zero, radius: 52.4)
        let slab = try KSketch(frame: L.frame(85)), far = max(abs(x), abs(x + 1.6)), y = (51.2 * 51.2 - far * far).squareRoot()
        let p = [SIMD2(x, -y), SIMD2(x + 1.6, -y), SIMD2(x + 1.6, y), SIMD2(x, y)]
        for i in 0..<4 { try slab.addLine("v\(i)", p[i], p[(i + 1) % 4]) }
        return try wall.boolean(turned(ring, at: SIMD2(51.2, 0), "bend"), SK_FUSE).boolean(turned(slab, at: SIMD2(x + 0.8, 0), "vane"), SK_FUSE)
    }

    /// Edges that don't meet exactly one other the other way round, and the volume the triangles hold.
    static func sum(_ corners: [SIMD3<Float>]) -> (open: Int, volume: Double) {
        var edges: [[SIMD3<Float>]: Int] = [:], volume = 0.0
        for t in stride(from: 0, to: corners.count, by: 3) {
            let c = Array(corners[t..<t + 3]), d = c.map { SIMD3<Double>($0) - SIMD3(0, 0, 85) }
            volume += simd_dot(d[0], simd_cross(d[1], d[2])) / 6
            for (a, b) in [(c[0], c[1]), (c[1], c[2]), (c[2], c[0])] where a != b {
                if let n = edges[[b, a]], n > 0 { edges[[b, a]] = n - 1 } else { edges[[a, b], default: 0] += 1 }
            }
        }
        return (edges.values.reduce(0, +), volume)
    }

    static func stl(_ body: KBody) throws -> [SIMD3<Float>] {
        let url = FileManager.default.temporaryDirectory.appending(path: "mesh-hole-\(UUID().uuidString).stl")
        defer { try? FileManager.default.removeItem(at: url) }
        try KBody.exportSTL([body], to: url)
        let data = try Data(contentsOf: url)
        func number<T>(_ at: Int, _: T.Type) -> T { data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: T.self) } }
        return (0..<Int(number(80, UInt32.self))).flatMap { t in
            (0..<3).map { k in
                let at = 84 + 50 * t + 12 + 12 * k
                return SIMD3(number(at, Float.self), number(at + 4, Float.self), number(at + 8, Float.self))
            }
        }
    }

    /// A face that can't be mended either: the file for the printer is refused by name, not written with a hole.
    @Test func aMeshWithAHoleIsNoFileForThePrinter() throws {
        var mesh = try KBody.primitive(.box(width: 10, length: 10, height: 10), on: .xy, featureID: "b").tessellate()
        #expect(mesh.openFace == nil)
        let url = FileManager.default.temporaryDirectory.appending(path: "mesh-hole-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        mesh.openFace = "b.top"
        let error = #expect(throws: KernelError.self) { try ThreeMF.write([ThreeMF.Object(name: "Box", mesh: mesh)], to: url) }
        #expect(error?.message.contains("b.top") == true && error?.isOpenMesh == true)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        mesh.openFace = nil
        try ThreeMF.write([ThreeMF.Object(name: "Box", mesh: mesh)], to: url)
    }

    @Test(arguments: [(49.99, false, -4.8), (49.99, false, 10), (49.995, false, 0), (49.99, true, 0), (49.98, true, 10), (49.95, true, 0), (49.9, true, -20), (49.995, true, 35)])
    func everyFaceIsInTheMesh(corner: Double, flared: Bool, vane: Double) throws {
        let body = try Self.stub(corner: corner, flared: flared, vane: vane)
        #expect(body.isValid)
        let file = Self.sum(try Self.stl(body))
        #expect(file.open == 0, "STL: \(file.open) open edges")
        // The bend's flats alone make a closed mesh this much smaller: 0.3 % here, up to 0.6 % in the coarse ones below.
        #expect(abs(file.volume - body.volume) < 4e-3 * body.volume, "STL: \(file.volume), the body \(body.volume)")
        // What the picture, the 3MF for the printer and Test start from, coarse and as fine as each asks for.
        for (deflection, angle) in [(0.05, 0.35), (0.02, 0.35), (0.05, 0.12), (0.01, 0.2)] {
            let m = try body.tessellate(linearDeflection: deflection, angularDeflection: angle)
            #expect(Set(m.triangleFace).count == body.faceNames.count, "a face has no triangles at \(deflection), \(angle)")
            let mesh = Self.sum(m.indices.map { SIMD3(m.positions[3 * Int($0)], m.positions[3 * Int($0) + 1], m.positions[3 * Int($0) + 2]) })
            #expect(mesh.open == 0, "\(mesh.open) open edges at \(deflection), \(angle)")
            #expect(abs(mesh.volume - body.volume) < 7e-3 * body.volume, "\(mesh.volume), the body \(body.volume)")
        }
    }
}

// Downloaded models: 3MF files read, meshes that don't close mended, and features made on what comes out.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
import simd
@testable import CADKernel

@Suite struct MeshRepairTests {
    /// A 20 mm cube as 12 triangles with 8 corners.
    private func cube(_ s: Double = 20) -> TriangleMesh {
        let b = ThreeMF.block(.zero, SIMD3(repeating: Float(s)))
        return TriangleMesh(points: b.vertices.map { SIMD3<Double>($0) }, triangles: b.triangles.map { SIMD3(Int32($0.0), Int32($0.1), Int32($0.2)) })
    }

    private func volume(_ part: ModelFile.Part) throws -> Double { try KBody.importModel(part.data, featureID: "i").volume }

    @Test func aClosedMeshStaysAsItIs() throws {
        let stl = cube().stl, file = try ModelFile(stl, name: "Cube")
        #expect(cube().isClosed && file.parts.count == 1 && file.parts[0].data == stl && file.parts[0].repair == nil)
        #expect(TriangleMesh(stl: stl)?.triangles.count == 12)
    }

    /// A long lumpy figure with nothing flat on it but its ends, and a triangle missing: mended, then cut to fit a bed of 180 mm with pins.
    @Test func aDownloadedModelTooBigForTheBedIsCut() throws {
        let around = 32, along = 40
        var mesh = TriangleMesh(points: [SIMD3(-130, 0, 0), SIMD3(130, 0, 0)], triangles: [])
        for i in 0...along {
            for k in 0..<around {
                let a = 2 * Double.pi * Double(k) / Double(around), t = Double(i) / Double(along)
                let r = 25 + 5 * sin(5 * t * .pi) + 2 * cos(3 * a + 4 * t)
                mesh.points.append(SIMD3(-130 + 260 * t, r * cos(a), r * sin(a)))
            }
        }
        func at(_ i: Int, _ k: Int) -> Int32 { Int32(2 + i * around + k % around) }
        for k in 0..<around {
            mesh.triangles += [SIMD3(0, at(0, k + 1), at(0, k)), SIMD3(1, at(along, k), at(along, k + 1))]
            for i in 0..<along { mesh.triangles += [SIMD3(at(i, k), at(i, k + 1), at(i + 1, k)), SIMD3(at(i, k + 1), at(i + 1, k + 1), at(i + 1, k))] }
        }
        #expect(mesh.isClosed)
        mesh.triangles.remove(at: 500)
        let file = try ModelFile(mesh.stl, name: "Figure").parts[0]
        #expect(file.repair?.holes == 1)
        let body = try KBody.importModel(file.data, featureID: "part")
        let r = PrintSplitBuilder.build(PrintSplit(id: "s", name: "Split", body: "part"), part: body, in: RegenResult())
        #expect(r.isBuilt, "\(r.error ?? "")")
        #expect(r.pieces.count == 2 && r.allFit && r.connectorCount > 0, "\(r.pieces.map(\.size)) \(r.connectorCount) \(r.warnings)")
        #expect(r.pieces.allSatisfy { $0.body.isValid })
    }

    @Test func holesFlapsAndTurnedTrianglesAreMended() throws {
        // A whole side missing.
        var open = cube()
        open.triangles.removeFirst(2)
        #expect(throws: KernelError.self) { try KBody.importModel(open.stl, featureID: "i") }
        let a = try ModelFile(open.stl, name: "A").parts[0]
        #expect(a.repair?.holes == 1, "\(String(describing: a.repair))")
        #expect(try abs(volume(a) - 8000) < 0.01)

        // Two separate holes, one triangle the wrong way out, one there twice.
        var bad = cube()
        bad.triangles.remove(at: 11); bad.triangles.remove(at: 0)
        bad.triangles[3] = SIMD3(bad.triangles[3].x, bad.triangles[3].z, bad.triangles[3].y)
        bad.triangles.append(bad.triangles[5])
        let (mesh, repair) = bad.welded(1e-6).repaired()
        #expect(repair.closed && repair.holes == 2 && repair.turned == 1 && repair.removed == 1, "\(repair)")
        #expect(abs(abs(mesh.volume) - 8000) < 0.01)
        #expect(repair.words == "2 holes closed, 1 stray triangle removed and 1 triangle turned the right way out")

        // A flap sticking out of an edge.
        var flap = cube()
        flap.points.append(SIMD3(-5, 10, -5))
        flap.triangles.append(SIMD3(flap.triangles[0].x, flap.triangles[0].y, 8))
        let f = flap.repaired()
        #expect(f.repair.closed && f.repair.removed == 1 && f.mesh.triangles.count == 12, "\(f.repair)")
    }

    @Test func cornersAHairApartAreJoined() throws {
        var loose = try #require(TriangleMesh(stl: cube().stl))  // every triangle with corners of its own
        for i in loose.points.indices { loose.points[i] += 0.0008 * SIMD3(sin(Double(i)), cos(Double(i)), sin(2 * Double(i))) }
        #expect(!loose.welded(1e-6 * 35).isClosed)
        let part = try ModelFile(loose.stl, name: "L").parts[0]
        #expect(part.repair?.closed == true && part.repair?.holes == 0)
        #expect(try abs(volume(part) - 8000) < 5)
    }

    @Test func aSheetIsNoSolid() throws {
        let sheet = TriangleMesh(points: [SIMD3(0, 0, 0), SIMD3(10, 0, 0), SIMD3(10, 10, 0), SIMD3(0, 10, 0)], triangles: [SIMD3(0, 1, 2), SIMD3(0, 2, 3)])
        #expect(!sheet.repaired().repair.closed)
        #expect(throws: KernelError.self) { try KBody.importModel(ModelFile(sheet.stl, name: "S").parts[0].data, featureID: "i") }
    }

    @Test func itsOwn3MFComesBack() throws {
        let mesh = { (x: Float) -> Mesh in
            let b = ThreeMF.block(SIMD3(x, 0, 5), SIMD3(x + 10, 10, 15))
            return Mesh(positions: b.vertices.flatMap { [$0.x, $0.y, $0.z] }, normals: [Float](repeating: 0, count: 24),
                        indices: b.triangles.flatMap { [UInt32($0.0), UInt32($0.1), UInt32($0.2)] }, triangleFace: [UInt32](repeating: 0, count: 12),
                        segments: [], segmentEdge: [], faceNames: ["f"], edgeNames: [])
        }
        // With a colour change in it, whose box is no part of the model.
        let data = try ThreeMF.data([.init(name: "Left", mesh: mesh(0), regions: .init(colorChanges: [ColorChange(body: "a", height: 5, color: BodyColor(hex: "#FF0000")!)])),
                                     .init(name: "Right", mesh: mesh(30))])
        let parts = try ModelFile(data, name: "Pair").parts
        #expect(parts.map(\.name) == ["Left", "Right"])
        #expect(try parts.map { try volume($0).rounded() } == [1000, 1000])
        let left = try #require(KBody.importModel(parts[0].data, featureID: "i").bounds)
        #expect(simd_length(left.min - SIMD3(-20, -5, 0)) < 1e-4, "the two of them in the middle, on the floor: \(left)")
        let one = try ModelFile(data, name: "Pair", one: true).parts
        #expect(try one.count == 1 && abs(volume(one[0]) - 2000) < 0.01)
    }

    /// Packed, with the shape in a file of its own, moved, in inches: as slicers and other CAD programs write them.
    @Test func aPacked3MFMadeOfPiecesIsRead() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("3D/Objects"), withIntermediateDirectories: true)
        let c = cube(1), head = "<?xml version=\"1.0\"?><model unit=\"inch\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\" xmlns:p=\"http://schemas.microsoft.com/3dmanufacturing/production/2015/06\"><resources>"
        let shape = "<object id=\"1\" type=\"model\"><mesh><vertices>" + c.points.map { "<vertex x=\"\($0.x)\" y=\"\($0.y)\" z=\"\($0.z)\"/>" }.joined()
            + "</vertices><triangles>" + c.triangles.map { "<triangle v1=\"\($0.x)\" v2=\"\($0.y)\" v3=\"\($0.z)\"/>" }.joined() + "</triangles></mesh></object>"
        try Data((head + shape + "</resources><build/></model>").utf8).write(to: dir.appendingPathComponent("3D/Objects/o.model"))
        // Two cubes, one of them mirrored and moved.
        try Data((head + "<object id=\"2\" name=\"Pair.stl\"><components><component p:path=\"/3D/Objects/o.model\" objectid=\"1\"/>"
            + "<component p:path=\"/3D/Objects/o.model\" objectid=\"1\" transform=\"-1 0 0 0 1 0 0 0 1 4 0 0\"/></components></object></resources>"
            + "<build><item objectid=\"2\" transform=\"2 0 0 0 1 0 0 0 1 50 50 0\"/></build></model>").utf8).write(to: dir.appendingPathComponent("3D/3dmodel.model"))
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = dir
        zip.arguments = ["-q", "-r", "m.3mf", "3D"]
        try zip.run(); zip.waitUntilExit()
        let data = try Data(contentsOf: dir.appendingPathComponent("m.3mf")), parts = try ModelFile(data, name: "M").parts
        #expect(parts.count == 1 && parts[0].name == "Pair" && parts[0].repair == nil)
        let inch = 25.4 * 25.4 * 25.4
        #expect(try abs(volume(parts[0]) - 2 * 2 * inch) < 1)
        // Broken off in the middle: a reason, not a crash.
        for n in [10, data.count / 2, data.count - 5] { #expect(throws: KernelError.self) { try ModelFile(data.prefix(n), name: "M") } }
    }

    /// What it is for: a hole and letters in someone else's model.
    @Test func anImportedMeshTakesAHoleAndText() throws {
        var open = cube()
        open.triangles.removeLast(2)
        let part = try ModelFile(open.stl, name: "A").parts[0]
        var d = CADDocument(features: [Feature(id: "i", name: "Import", .importBody(ImportFeature(fileName: "a.stl", data: part.data)))])
        let body = try #require(Regenerator.regenerate(d).body("i"))
        let top = try #require(body.faceNames.first { ((try? body.faceFrame($0))?.normal.z ?? 0) > 0.99 }), frame = try body.faceFrame(top)
        let uv = { (p: SIMD3<Double>) in SIMD2(simd_dot(p - frame.origin, frame.xAxis), simd_dot(p - frame.origin, frame.yAxis)) }
        let at = uv(SIMD3(5, 5, 20)), letters = uv(SIMD3(12, 12, 20))
        d.features.append(Feature(id: "h", name: "Hole", .hole(HoleFeature(face: FaceRef(body: "i", face: top), u: "\(at.x) mm", v: "\(at.y) mm", diameter: "4 mm", depth: nil))))
        var s = Sketch()
        s.addRectangle(letters.x - 2, letters.y - 2, letters.x + 2, letters.y + 2)
        d.features.append(Feature(id: "s", name: "S", .sketch(SketchFeature(plane: .face(FaceRef(body: "i", face: top)), sketch: s))))
        d.features.append(Feature(id: "e", name: "E", .extrude(ExtrudeFeature(sketch: "s", profiles: [ProfileRef(curves: [], hintU: letters.x, hintV: letters.y)],
                                                                             extent: .distance("1 mm"), flipped: true, operation: .cut, target: "i"))))
        let r = Regenerator.regenerate(d)
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(abs((r.body("i")?.volume ?? 0) - (8000 - .pi * 4 * 20 - 16)) < 0.5, "\(r.body("i")?.volume ?? 0)")
    }
}

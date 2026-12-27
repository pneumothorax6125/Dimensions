// A print in more than one colour: painted faces and colours that change on the way up, in Layers and in the printed look.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct PrintColorsTests {
    private static let green = SIMD4<Float>(0.1, 0.6, 0.15, 1), red = SIMD4<Float>(0.85, 0.08, 0.08, 1), blue = SIMD4<Float>(0.1, 0.15, 0.85, 1)
    private nonisolated static var hasBambuStudio: Bool { FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app") }

    /// A 20 mm cube.
    private func cube() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "20 mm")))]
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        return model
    }

    /// The face of the mesh whose middle is farthest along a direction.
    private func face(_ m: BodyMesh, toward d: SIMD3<Double>, _ model: DocumentModel) throws -> Int {
        let body = try #require(model.result?.body(m.id))
        let centers = try m.mesh.faceNames.map { simd_dot(try body.faceCenter($0), d) }
        return try #require(centers.indices.max { centers[$0] < centers[$1] })
    }

    private func name(_ c: SIMD3<Float>) -> String {
        let most = max(c.x, c.y, c.z)
        return most < 0.03 ? "black" : c.x == most && c.x > 1.4 * max(c.y, c.z) ? "red" : c.y == most && c.y > 1.4 * max(c.x, c.z) ? "green"
            : c.z == most && c.z > 1.4 * max(c.x, c.y) ? "blue" : "\(c)"
    }

    /// The colours seen on the front (at 5 and 15 mm up), the right side and the top of the cube, looked at over the front right edge.
    private func seen(_ model: DocumentModel, _ shot: String, settings: RenderSettings?, print: Bool, looks: [[Int: Renderer.FaceLook]] = [],
                      bands: [ColorBands?] = [], beads: [PrintedBeads?] = [], traced: Int? = nil) async throws -> [String] {
        let b = try #require(model.sceneBounds), middle = (b.min + b.max) / 2
        let (picture, renderer, view) = try await RenderViewTests().render(
            model, name: shot, settings: settings, grid: false, print: print, size: NSSize(width: 400, height: 400), yaw: -.pi / 4, pitch: 0.6,
            orthographic: true, distance: 70, materials: [4], colors: [Self.green], roughness: [-1], faceLooks: looks, target: middle,
            printLook: Renderer.PrintLook(layer: 0.2, lineWidth: 0.4), sketches: false, printedBeads: beads, traceSamples: traced, colorBands: bands)
        let scale = Float(picture.width) / Float(view.bounds.width)
        return try [SIMD3(middle.x, b.min.y, 5), SIMD3(middle.x, b.min.y, 15), SIMD3(b.max.x, middle.y, 5), SIMD3(middle.x, middle.y, b.max.z)].map { p in
            let q = try #require(renderer.camera.project(p, viewSize: view.bounds.size))
            var sum = SIMD3<Float>.zero
            for dy in -6...6 { for dx in -6...6 { sum += picture.color(Int(Float(q.x) * scale) + dx, Int(Float(q.y) * scale) + dy) } }
            return name(sum / 169)
        }
    }

    private var printed: RenderSettings {
        var s = RenderSettings.fresh
        s.apply(RenderSettings.Quality.studio)
        s.printedLook = true
        s.noise = 0
        s.bloom = 0
        return s
    }

    /// Layers drew a painted part all in the body's colour.
    @Test func layersShowsAPaintedFaceInItsColour() async throws {
        let model = try await cube(), front = try face(model.visibleMeshes[0], toward: SIMD3(0, -1, 0), model)
        let looks = [[front: Renderer.FaceLook(color: Self.red, material: 0, roughness: -1)]]
        #expect(try await seen(model, "layers-painted", settings: nil, print: true, looks: looks) == ["red", "red", "green", "green"])
    }

    @Test func thePrintedLookChangesColourOnTheWayUp() async throws {
        let model = try await cube()
        let bands = [ColorBands(up: SIMD3(0, 0, 1), low: 0, steps: [.init(height: 10, color: Self.blue)])]
        #expect(try await seen(model, "printed-bands", settings: printed, print: false, bands: bands) == ["green", "blue", "green", "blue"])
    }

    /// The same drawn from a real slice, whose beads were all in the body's colour.
    @Test(.enabled(if: hasBambuStudio)) func realBeadsHaveTheColoursTheyPrintIn() async throws {
        let model = try await cube(), front = try face(model.visibleMeshes[0], toward: SIMD3(0, -1, 0), model)
        let beads = try await PrintedRenderTests.slice(model, painted: ["a"])
        let looks = [[front: Renderer.FaceLook(color: Self.red, material: 0, roughness: -1)]]
        let bands = [ColorBands(up: SIMD3(0, 0, 1), low: 0, steps: [.init(height: 10, color: Self.blue)])]
        #expect(try await seen(model, "beads-painted", settings: printed, print: false, looks: looks, beads: beads) == ["red", "red", "green", "green"])
        #expect(try await seen(model, "beads-bands", settings: printed, print: false, bands: bands, beads: beads) == ["green", "blue", "green", "blue"])
        #expect(try await seen(model, "beads-both", settings: printed, print: false, looks: looks, bands: bands, beads: beads)
                == ["red", "red", "green", "blue"], "a painted face keeps its paint")
        var traced = printed
        traced.apply(RenderSettings.Quality.rayTraced)
        traced.printedLook = true
        #expect(try await seen(model, "beads-traced", settings: traced, print: false, looks: looks, bands: bands, beads: beads, traced: 16)
                == ["red", "red", "green", "blue"], "and so does the ray traced picture")
    }

    /// By a corner, a short bit of one wall's bead lies nearer to the wall next to it: a stripe of the other colour ran up the corner.
    @Test(.enabled(if: hasBambuStudio)) func aBeadByACornerBelongsToTheWallItRunsAlong() async throws {
        let model = try await cube(), body = model.visibleMeshes[0].mesh
        let beads = try #require(try await PrintedRenderTests.slice(model, painted: ["a"]).first ?? nil)
        let mesh = beads.mesh, faces = mesh.faces(of: body), finder = FaceFinder(body)
        let b = try #require(model.sceneBounds), middle = (b.min + b.max) / 2
        var looked = 0, wrong = 0
        for i in 0..<mesh.outerBands where mesh.beside[Int(mesh.indices[i * BeadMesh.bandSize])].w == BeadMesh.wall {
            let p = mesh.middle(ofBand: i), along = mesh.direction(ofBand: i)
            guard abs(along.y) > 0.999, b.max.x - p.x < 0.3 || p.x - b.min.x < 0.3 else { continue }  // along the left or right side
            looked += 1
            let side = finder.face(at: SIMD3(p.x < middle.x ? b.min.x : b.max.x, middle.y, middle.z), wall: true, along: along)
            if faces[i] != side { wrong += 1 }
        }
        #expect(looked > 100 && wrong == 0, "\(wrong) of \(looked)")
    }

    /// The colour changes kept with the part are the ones the printed look gets, measured from the bed.
    @Test func theColourChangesOfThePartReachThePrintedLook() async throws {
        let model = try await cube()
        #expect(model.colorBands(for: model.visibleMeshes).isEmpty)
        model.setPrintChoice("Add Colour Change") { c in
            c.add(ColorChange(body: "a", height: 12, color: BodyColor(hex: "#0000FF")!))
            c.add(ColorChange(body: "a", height: 40, color: BodyColor(hex: "#FF0000")!))
        }
        let bands = try #require(model.colorBands(for: model.visibleMeshes).first ?? nil)
        #expect(bands.steps.map(\.height) == [12], "one over the top of the part never comes")
        #expect(bands.color(at: 11) == nil && bands.color(at: 13) == SIMD4(0, 0, 1, 1))
        #expect(abs(bands.height(of: SIMD3(0, 0, 0))) < 1e-4)
    }

    /// Cut where the colour changes, a face keeps its area and shares its corners along the cut.
    @Test func cuttingAtAColourChangeLeavesNoGap() async throws {
        let mesh = try await cube().visibleMeshes[0].mesh
        let vertices = (0..<mesh.positions.count / 3).map { i in
            FaceVertex(px: mesh.positions[3 * i], py: mesh.positions[3 * i + 1], pz: mesh.positions[3 * i + 2], nx: 0, ny: 0, nz: 1, id: 7)
        }
        let bands = ColorBands(up: SIMD3(0, 0, 1), low: 0, steps: [.init(height: 5, color: Self.red), .init(height: 12.3, color: Self.blue)])
        let cut = vertices.withUnsafeBufferPointer { v in mesh.indices.withUnsafeBufferPointer { bands.cut(v, $0, shift: .zero) } }
        func p(_ i: UInt32) -> SIMD3<Float> { let v = cut.vertices[Int(i)]; return SIMD3(v.px, v.py, v.pz) }
        var area: [String: Float] = [:]
        for t in 0..<cut.source.count {
            let a = p(cut.indices[3 * t]), b = p(cut.indices[3 * t + 1]), c = p(cut.indices[3 * t + 2])
            let key = cut.colors[t] == nil ? "own" : cut.colors[t] == Self.red ? "red" : "blue"
            area[key, default: 0] += simd_length(simd_cross(b - a, c - a)) / 2
            #expect(cut.colors[t] == bands.color(at: (a.z + b.z + c.z) / 3) || a.z == b.z && b.z == c.z)
        }
        #expect(abs(area["own"]! - (400 + 400)) < 0.1 && abs(area["red"]! - 80 * 7.3) < 0.1 && abs(area["blue"]! - (80 * 7.7 + 400)) < 0.1, "\(area)")
    }
}

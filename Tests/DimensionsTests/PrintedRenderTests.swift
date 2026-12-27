// The printed look drawn from the user's own Bambu Studio slice: a small box sliced for real and its beads rendered.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app")))
@MainActor struct PrintedRenderTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// Slices the shown bodies with the real Bambu Studio and waits for the beads.
    static func slice(_ model: DocumentModel, inside: Set<FeatureID> = [], painted: Set<FeatureID> = []) async throws -> [PrintedBeads?] {
        let printed = PrintedModel(debounce: .zero)
        printed.request(model.visibleMeshes, revision: 1, active: true, insideShown: inside, painted: painted)
        let end = Date().addingTimeInterval(120)
        while Date() < end {
            if printed.status == .ready { break }
            if case .failed(let why) = printed.status { Issue.record("slicing failed: \(why)"); break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(printed.status == .ready)
        return printed.beads(for: model.visibleMeshes)
    }

    private func luminance(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)) }

    /// The pencil dock's tray (178.3 mm on a 180 mm bed): Bambu Studio, left to arrange it, turns it 45° on the bed, and beads
    /// moved back by a shift alone then lie across the model instead of on it. The beads must lie where the part is. Boxes and
    /// slabs of the same size are not turned, so this needs the tray itself: it runs where the document is.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Documents/pencil.simplmaker")))
    func aPartAsLongAsTheBedHasItsBeadsAlongItNotTurned() async throws {
        let file = URL(fileURLWithPath: NSHomeDirectory() + "/Documents/pencil.simplmaker")
        let model = DocumentModel(document: try CADDocument.decode(Data(contentsOf: file)))
        try await settle(model)
        let body = try #require(model.visibleMeshes.first { $0.name == "Tray" })
        let (lo, hi) = PrintedModel.bounds(body.mesh)
        let printed = PrintedModel(debounce: .zero)
        printed.request([body], revision: 1, active: true)
        let end = Date().addingTimeInterval(120)
        while Date() < end, printed.status != .ready {
            if case .failed(let why) = printed.status { Issue.record("slicing failed: \(why)"); break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let beads = try #require(printed.beads(for: [body])[0])
        let xs = beads.mesh.vertices.map(\.px), ys = beads.mesh.vertices.map(\.py)
        #expect(abs(xs.min()! - lo.x) < 0.5 && abs(xs.max()! - hi.x) < 0.5 && abs(ys.min()! - lo.y) < 0.5 && abs(ys.max()! - hi.y) < 0.5,
                "beads x \(xs.min()!)…\(xs.max()!), y \(ys.min()!)…\(ys.max()!); part \(lo) to \(hi)")
    }

    /// Far off, where a layer is about a pixel high, the beads' ridges cannot be drawn: lit bead by bead they shimmer as moiré
    /// (bands, bricks and rings that are not on the part). There the printed part must be as smooth as the plain one.
    @Test func farOffThePrintedLookIsAsSmoothAsThePlainPart() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "10 mm")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        let beads = try await Self.slice(model)
        let b = try #require(model.sceneBounds)
        var settings = RenderSettings.fresh
        settings.apply(RenderSettings.Quality.studio)
        settings.noise = 0
        settings.bloom = 0
        let look = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
        let views = RenderViewTests()
        func ripple(printed: Bool) async throws -> Float {
            settings.printedLook = printed
            // Seen low and a little from the side, in perspective, so the layer lines run at a slant across the pixels.
            let (picture, _, _) = try await views.render(
                model, name: "far-\(printed ? "printed" : "plain")", settings: settings, grid: false, size: NSSize(width: 400, height: 300),
                yaw: -.pi / 2.6, pitch: 0.2, orthographic: false, distance: 110, materials: [4], colors: [SIMD4(0.95, 0.42, 0.13, 1)],
                roughness: [-1], target: (b.min + b.max) / 2, printLook: look, sketches: false, printedBeads: printed ? beads : [])
            return RenderLab.ripple(picture)
        }
        let plain = try await ripple(printed: false), printed = try await ripple(printed: true)
        #expect(printed < plain * 1.5 + 0.0005, "the printed part ripples \(printed), the plain one \(plain)")
    }

    @Test func slicedBeadsAreDrawnInPlaceOfTheDrawnLookWithARidgePerLayer() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "10 mm")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        let beads = try await Self.slice(model)
        let sliced = try #require(beads.first ?? nil)
        #expect(sliced.mesh.outerSegments > 100 && sliced.mesh.indices.count > 0)

        let b = try #require(model.sceneBounds)
        // Square on to the front wall (-Y), close enough that a 0.2 mm layer is several pixels high.
        let front = SIMD3<Float>((b.min.x + b.max.x) / 2, b.min.y, (b.min.z + b.max.z) / 2)
        var settings = RenderSettings.fresh
        settings.apply(RenderSettings.Quality.studio)
        settings.printedLook = true
        let look = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
        let views = RenderViewTests()
        func shot(_ name: String, _ beads: [PrintedBeads?]) async throws -> (RenderViewTests.Picture, Renderer, ViewportMTKView) {
            try await views.render(model, name: name, settings: settings, grid: false, size: NSSize(width: 500, height: 500),
                                   yaw: -.pi / 2, pitch: 0.12, orthographic: true, distance: 16, materials: [4],
                                   colors: [SIMD4(0, 0.68, 0.26, 1)], roughness: [-1], target: front, printLook: look,
                                   sketches: false, printedBeads: beads)
        }
        let (drawn, _, _) = try await shot("printed-drawn", [])
        let (real, renderer, view) = try await shot("printed-sliced", beads)

        var difference: Float = 0
        for y in 0..<real.height { for x in 0..<real.width { difference += simd_length(real.color(x, y) - drawn.color(x, y)) } }
        difference /= Float(real.width * real.height)
        #expect(difference > 0.01, "the sliced beads look different from the drawn print look: \(difference)")

        // Down the middle of the wall, from 3 mm above its middle to 3 mm below: one bright ridge and one dark groove per layer.
        let scale = CGFloat(real.width) / view.bounds.width
        let top = try #require(renderer.camera.project(front + SIMD3(0, 0, 3), viewSize: view.bounds.size))
        let bottom = try #require(renderer.camera.project(front - SIMD3(0, 0, 3), viewSize: view.bounds.size))
        let x = Int(top.x * scale), y0 = Int(top.y * scale), y1 = Int(bottom.y * scale)
        let column = (y0...y1).map { luminance(real.color(x, $0)) }
        let layerPixels = Float(y1 - y0) / 30
        let window = max(Int(layerPixels * 2), 3)
        var crossings = 0, spread: Float = 0, last: Float = 0
        for i in window..<(column.count - window) {
            let mean = column[(i - window)...(i + window)].reduce(0, +) / Float(2 * window + 1)
            let v = column[i] - mean
            spread += v * v
            if i > window, (v > 0) != (last > 0) { crossings += 1 }
            last = v
        }
        spread = (spread / Float(column.count - 2 * window)).squareRoot()
        let counted = Float(crossings) / 2, expected = 30 * Float(column.count - 2 * window) / Float(column.count)
        #expect(spread > 0.02, "the ridges show as light and dark bands: \(spread)")
        #expect(abs(counted - expected) < expected * 0.3, "about one ridge per 0.2 mm layer: \(counted), expected \(expected)")
    }

    /// Only for timing (RENDER_TIMING=1): the GPU's time per frame of the Render view (Studio, 1000 × 700) with the sliced beads
    /// and with the drawn print look, on SHOWCASE_PART (or a 100 mm test piece), and what the beads cost to upload and keep.
    @Test func timeTheBeads() async throws {
        guard ProcessInfo.processInfo.environment["RENDER_TIMING"] != nil else { return }
        let document: CADDocument
        if let path = ProcessInfo.processInfo.environment["SHOWCASE_PART"] {
            document = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: path)))
        } else {
            var d = CADDocument()
            d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "100 mm", length: "60 mm", height: "40 mm")))]
            document = d
        }
        let model = DocumentModel(document: document)
        try await settle(model)
        let beads = try await Self.slice(model)
        let count = model.visibleMeshes.count
        let segments = beads.reduce(0) { $0 + ($1?.mesh.outerSegments ?? 0) }
        let triangles = beads.reduce(0) { $0 + ($1?.mesh.indices.count ?? 0) / 3 }
        let vertices = beads.reduce(0) { $0 + ($1?.mesh.vertices.count ?? 0) }
        let bodyTriangles = model.visibleMeshes.reduce(0) { $0 + $1.mesh.indices.count / 3 }
        print("TIMING beads: \(segments) segments, \(vertices) vertices, \(triangles) triangles (the body's faces: \(bodyTriangles))")
        let b = try #require(model.sceneBounds)
        let middle = (b.min + b.max) / 2, size = simd_length(b.max - b.min)
        var settings = RenderSettings.fresh
        settings.apply(RenderSettings.Quality.studio)
        settings.printedLook = true
        let look = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
        for (shot, distance, target) in [("whole", size * 1.6, middle), ("close", size * 0.45, SIMD3(b.max.x, middle.y, b.max.z))] {
            for (label, given) in [("drawn look", [PrintedBeads?]()), ("sliced beads", beads)] {
                let (_, renderer, view) = try await RenderViewTests().render(
                    model, name: "timing", settings: settings, grid: false, size: NSSize(width: 1000, height: 700), yaw: -.pi / 3,
                    pitch: 0.5, orthographic: false, distance: distance, materials: Array(repeating: 4, count: count),
                    colors: Array(repeating: SIMD4(0, 0.68, 0.26, 1), count: count), roughness: Array(repeating: -1, count: count),
                    target: target, printLook: look, sketches: false, printedBeads: given)
                // At the window's own (Retina) size, then at 1000 × 700 pixels.
                for pixels in [view.drawableSize, CGSize(width: 1000, height: 700)] {
                    view.autoResizeDrawable = false
                    view.drawableSize = pixels
                    // Other work on the GPU (the screen, other apps) makes single frames vary a lot: the best of many is the steadiest.
                    var times: [Double] = []
                    for _ in 0..<40 {
                        view.draw(view.bounds)
                        try await Task.sleep(for: .milliseconds(60))
                        times.append(renderer.lastGPUSeconds * 1000)
                    }
                    times.sort()
                    print("TIMING \(shot) \(label): best \(String(format: "%.1f", times[0])) ms, median \(String(format: "%.1f", times[times.count / 2])) ms, worst "
                          + "\(String(format: "%.1f", times.last!)) ms, drawable \(Int(pixels.width))×\(Int(pixels.height))"
                          + (given.isEmpty ? "" : ", upload \(String(format: "%.1f", renderer.lastBeadUploadSeconds * 1000)) ms, "
                             + "buffers \(String(format: "%.1f", Double(renderer.beadBytes) / 1_048_576)) MB"))
                }
            }
        }
    }
}

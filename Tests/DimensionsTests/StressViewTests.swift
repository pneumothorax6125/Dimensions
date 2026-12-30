// The stress test as the part shows it: coloured from blue (barely worked) to red (at the filament's strength), bent when
// asked, gone once the part changes; and the margin sentence under it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Metal
import Testing
@testable import Dimensions

@Suite @MainActor struct StressViewTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A PLA bar 100 × 10 × 10 along X, held at its x-min end with 20 kg hanging on its x-max end, already run.
    private func testedBar() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "bar", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "100 mm",
                                                                                   length: "10 mm", height: "10 mm")))]
        d.bodyFilaments = ["bar": "PLA Basic"]
        let model = DocumentModel(document: d)
        try await settle(model)
        let mesh = try #require(model.meshes.first).mesh
        let xs = stride(from: 0, to: mesh.positions.count, by: 3).map { mesh.positions[$0] }
        func face(atX x: Float) -> Int {
            let t = (0..<mesh.triangleFace.count).first { t in
                (0..<3).allSatisfy { k in abs(mesh.positions[Int(mesh.indices[3 * t + k]) * 3] - x) < 1e-3 }
            }!
            return Int(mesh.triangleFace[t])
        }
        model.click(PickID(body: 0, face: face(atX: xs.min()!)), additive: false)
        model.holdSelectedFaces()
        model.click(PickID(body: 0, face: face(atX: xs.max()!)), additive: false)
        model.pushOnSelectedFaces(amount: 20, unit: .kilograms, direction: .down)
        model.selection = []
        model.printSettings = { BambuStudioProcess(name: "Solid", layerHeight: 0.2, lineWidth: 0.42, infill: 1) }
        model.setWorkspace(.test)
        model.runStressTest()
        await model.stressTask?.value
        try #require(model.stressOutcome != nil, "\(model.stressMessage ?? "")")
        return model
    }

    /// The part from the front (looking along +Y), as the viewport draws it with the stress colours on.
    private func picture(_ model: DocumentModel) async throws -> (pixel: (SIMD3<Float>) -> SIMD3<Int>, column: (Float) -> [SIMD3<Int>]) {
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 560), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.framebufferOnly = false
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.setScene(model.visibleMeshes)
        renderer.setOverlay(model.sketchOverlay())
        renderer.setStress(model.stressOverlay())
        renderer.showAxes = false
        renderer.showGrid = false
        let b = try #require(model.sceneBounds)
        renderer.camera.setStandard(.front)
        renderer.camera.target = (b.min + b.max) / 2
        renderer.camera.distance = 220
        var bytes: [UInt8] = [], width = 0, last: [UInt8] = []
        for _ in 0..<40 {
            view.draw(view.bounds)
            try await Task.sleep(for: .milliseconds(100))
            guard let texture = view.fullSizeTexture else { continue }
            bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
            texture.getBytes(&bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            width = texture.width
            if bytes == last && !ViewportSnapshot.isBlank(bytes) { break }
            last = bytes
        }
        try #require(width > 0)
        withExtendedLifetime(window) {}
        let scale = CGFloat(width) / view.bounds.width, height = bytes.count / 4 / width
        let size = view.bounds.size, camera = renderer.camera
        // BGRA in memory.
        func at(_ x: Int, _ y: Int) -> SIMD3<Int> {
            let i = (y * width + x) * 4
            return SIMD3(Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i]))
        }
        let pixel = { (p: SIMD3<Float>) -> SIMD3<Int> in
            let q = camera.project(p, viewSize: size)!
            return at(Int(q.x * scale), Int(q.y * scale))
        }
        let column = { (x: Float) -> [SIMD3<Int>] in
            let q = camera.project(SIMD3(x, b.min.y, (b.min.z + b.max.z) / 2), viewSize: size)!
            return (0..<height).map { at(Int(q.x * scale), $0) }
        }
        return (pixel, column)
    }

    @Test func theHeldEndIsHotAndTheFreeEndIsCold() async throws {
        let model = try await testedBar()
        let b = try #require(model.sceneBounds)
        let shot = try await picture(model)
        let held = shot.pixel(SIMD3(b.min.x + 3, b.min.y, b.max.z - 1))  // the top of the bar by the wall: pulled hardest
        let free = shot.pixel(SIMD3(b.max.x - 8, b.min.y, (b.min.z + b.max.z) / 2))
        #expect(held.x > held.z, "red, not blue, where it is held: \(held)")
        #expect(free.z > free.x, "blue, not red, at the free end: \(free)")
    }

    /// The colours and the verdict go by the same limit: a weight left on for months counts a share of the strength in both.
    /// The colours went by the whole strength, so a part that "May break" was drawn no hotter than green.
    @Test func theColoursGoByTheVerdictsLimit() async throws {
        let model = try await testedBar()
        let o = try #require(model.stressOutcome), part = try #require(o.parts.first)
        // The hottest spot away from where it is held, which the margin leaves out.
        let b = try #require(model.sceneBounds), hold = b.min.x + 25
        func hottest() throws -> Float {
            let overlay = try #require(model.stressOverlay())
            return try #require(overlay.vertices.filter { $0.px > hold }.map(\.value).max())
        }
        model.mutate("Short Push") { $0.stressTests[0].longTerm = false }
        let short = try hottest(), shortRun = try #require(model.stressOverlay()).run
        model.mutate("Weight Stays On") { $0.stressTests[0].longTerm = true }
        let long = try hottest()
        #expect(abs(long - short / Float(part.material.heldFraction)) < 0.01, "short \(short), long \(long)")
        #expect(try #require(model.stressOverlay()).run != shortRun, "the renderer is told that the colours changed")
    }

    @Test func theBendMovesTheFreeEndDown() async throws {
        let model = try await testedBar()
        let b = try #require(model.sceneBounds)
        func lowestColoured(_ column: [SIMD3<Int>]) -> Int {
            column.indices.last { let c = column[$0]; return max(c.x, c.y, c.z) - min(c.x, c.y, c.z) > 80 } ?? -1
        }
        model.showStressBend = false  // on after a run
        // A little in from the end: bent 30 mm down, the bar's end also comes about 5 mm nearer the wall.
        let straight = lowestColoured(try await picture(model).column(b.max.x - 10))
        model.showStressBend = true
        let bent = lowestColoured(try await picture(model).column(b.max.x - 10))
        #expect(straight > 0)
        #expect(bent > straight + 5, "drawn lower on screen: straight \(straight), bent \(bent)")
    }

    @Test func anEditHidesTheColours() async throws {
        let model = try await testedBar()
        #expect(model.stressOverlay() != nil)
        model.mutate("Longer") { doc in
            if case .primitive(var p) = doc.features[0].kind { p.width = "120 mm"; doc.features[0].kind = .primitive(p) }
        }
        try await settle(model)
        #expect(model.stressStale)
        #expect(model.stressOverlay() == nil, "the renderer is handed no colours")
    }

    @Test func theMarginSentence() {
        let a = StressPanel.marginLines(margin: 3.4, layerMargin: 1.7, bendsTooFar: false)
        #expect(a.verdict == "Tight", "the layers, at 1.7×, decide")
        #expect(a.sentence == "Across the layers 1.7× (about 1.7 times the weight before the layers split apart in a short test)")
        #expect(a.notes == ["In the solid 3.4×: printed parts split along layer lines first."])
        let c = StressPanel.marginLines(margin: 3.4, layerMargin: 5, bendsTooFar: false)
        #expect(c.verdict == "Comfortable")
        #expect(c.sentence == "Safety margin 3.4× (about 3.4 times the weight before it reaches its strength in a short test)")
        #expect(c.notes.isEmpty)
        let b = StressPanel.marginLines(margin: 1.7, layerMargin: .infinity, bendsTooFar: true)
        #expect(b.verdict == "Tight")
        #expect(b.notes == ["It bends a lot; the real part may behave differently."])
        #expect(StressPanel.marginLines(margin: 1.2, layerMargin: 5, bendsTooFar: false).verdict == "May break")
    }

    @Test func theBendLabelIsAReadableNumber() {
        #expect(StressView.readableScale(3.7) == 2)
        #expect(StressView.readableScale(48) == 20)
        #expect(StressView.readableScale(730) == 500)
        #expect(StressView.readableScale(0.3) == 1, "never shrunk")
    }
}

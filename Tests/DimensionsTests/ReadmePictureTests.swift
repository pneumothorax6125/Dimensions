// The README's pictures: whole windows of the app and ray traced pictures, of example parts made for it. Runs only when README_DIR is
// set (it opens windows and checks little):
//   README_DIR=/path/to/dir README_CUBE=/path/to/cube.dimensions swift test --filter ReadmePictureTests
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import SwiftUI
import Testing
import simd
@testable import Dimensions

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["README_DIR"] != nil))
@MainActor struct ReadmePictureTests {
    private var directory: String { ProcessInfo.processInfo.environment["README_DIR"]! }

    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(20))
        for _ in 0..<4000 where !model.isRebuildIdle || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.result?.errors.isEmpty == true, "\(String(describing: model.result?.errors))")
    }

    /// A shelf bracket: a wall plate with two screw holes, an arm, and a brace between them.
    private func bracket() async throws -> DocumentModel {
        var sketch = Sketch()
        func loop(_ name: String, _ points: [(Double, Double)]) -> [EntityID] {
            let ids = points.enumerated().map { sketch.addPoint($1.0, $1.1, id: "\(name)p\($0)") }
            return ids.indices.map { sketch.addLine(ids[$0], ids[($0 + 1) % ids.count], id: "\(name)\($0)") }
        }
        let outside = loop("o", [(0, 0), (9, 0), (110, 78), (110, 90), (0, 90)])
        let inside = loop("i", [(9, 16), (88, 78), (9, 78)])
        var d = CADDocument()
        d.features = [
            Feature(id: "outline", name: "Outline", .sketch(SketchFeature(plane: .xz, sketch: sketch))),
            Feature(id: "bracket", name: "Bracket", .extrude(ExtrudeFeature(
                sketch: "outline", profiles: [ProfileRef(curves: outside + inside, hintU: 4, hintV: 45)], extent: .distance("26 mm")))),
        ]
        d.bodyFilaments = ["bracket": "PLA Basic"]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func cube() async throws -> DocumentModel {
        let path = try #require(ProcessInfo.processInfo.environment["README_CUBE"])
        let model = DocumentModel(document: try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: path))))
        try await settle(model)
        return model
    }

    /// The whole window as the screen shows it.
    private func shoot(_ model: DocumentModel, _ name: String, title: String, yaw: Float = -.pi / 3, pitch: Float = 0.45, zoom: Float = 1,
                       prepare: () async throws -> Void) async throws {
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1440, height: 900),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = NSHostingView(rootView: DocumentWindow(model: model, guide: TutorialGuide(), fileURL: URL(fileURLWithPath: "/\(title).dimensions")))
        window.orderBack(nil)
        defer { window.close() }
        try await settle(model)
        try await prepare()
        try await settle(model)
        try await Task.sleep(for: .seconds(1))
        let view = try #require(model.viewportView), renderer = try #require(view.renderer), b = try #require(model.explodedSceneBounds)
        renderer.camera.yaw = yaw
        renderer.camera.pitch = pitch
        renderer.camera.fit(min: b.min, max: b.max, aspect: 0.9)
        renderer.camera.distance /= zoom
        for _ in 0..<30 {
            view.draw(view.bounds)
            try await Task.sleep(for: .milliseconds(50))
        }
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", directory + "/\(name).png"]
        try shot.run()
        while shot.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        #expect(shot.terminationStatus == 0)
    }

    @Test func strength() async throws {
        let model = try await bracket()
        let mesh = try #require(model.meshes.first).mesh
        Swift.print("README faces \(mesh.faceNames)")
        model.printSettings = { BambuStudioProcess(name: "0.20mm Standard", layerHeight: 0.2, lineWidth: 0.42, infill: 0.15) }
        try await shoot(model, "strength", title: "Shelf Bracket", yaw: -.pi / 2.6, pitch: 0.32, zoom: 1.5) {
            model.openTest(.strength)
            @MainActor func pick(_ face: String) throws { model.click(PickID(body: 0, face: try #require(mesh.faceNames.firstIndex(of: face))), additive: false) }
            try pick("bracket.side.o4")
            model.holdSelectedFaces()
            try pick("bracket.side.o3")
            model.pushOnSelectedFaces(amount: 22, unit: .kilograms, direction: .down)
            model.selection = []
            model.runStressTest()
            await model.stressTask?.value
            #expect(model.stressOutcome != nil, "\(model.stressMessage ?? "")")
        }
    }

    @Test func print() async throws {
        let model = try await cube()
        try await shoot(model, "print", title: "NumPy", zoom: 0.85) {
            model.setWorkspace(.print)
            model.setPrintPreview(true)
        }
    }

    /// The cube path traced to the end, as an export is: smooth, and as it would come off the printer, in the beads Bambu Studio lays.
    @Test(arguments: [false, true]) func rayTraced(printed: Bool) async throws {
        if printed && !FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app") { return }
        let model = try await cube()
        let b = try #require(model.sceneBounds), centre = (b.min + b.max) / 2
        let bodies = model.visibleMeshes
        var settings = RenderSettings.fresh
        settings.apply(RenderSettings.Quality.rayTraced)
        let colours: [SIMD4<Float>?] = bodies.map { body in
            let c = (model.document.bodyColors[body.id] ?? BodyColor(hex: "#F2F2F0")!).components
            return SIMD4(Float(c.0), Float(c.1), Float(c.2), 1)
        }
        settings.printedLook = printed
        let beads = printed ? try await PrintedRenderTests.slice(model, inside: []) : []
        let look = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
        let views = RenderViewTests()
        // The printed one is seen from near by, where its layers show.
        let target = printed ? SIMD3(b.max.x - 14, b.min.y, b.max.z - 14) : centre
        let (picture, _, _) = try await views.render(
            model, name: "raytraced", settings: settings, grid: false, size: NSSize(width: 800, height: 600), yaw: -.pi / 3, pitch: 0.42,
            orthographic: false, distance: simd_length(b.max - b.min) * (printed ? 0.75 : 1.8), materials: Array(repeating: 4, count: bodies.count),
            colors: colours, roughness: Array(repeating: -1, count: bodies.count), target: target, printLook: look, sketches: false,
            printedBeads: beads, traceSamples: Renderer.exportTraceSamples)
        try views.dump(picture, to: directory + (printed ? "/raytraced-printed.png" : "/raytraced.png"))
    }
}
#endif

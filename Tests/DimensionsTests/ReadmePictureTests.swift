// The README's pictures: whole windows of the app and ray traced pictures, of example parts made for it. Runs only when README_DIR is
// set (it opens windows and checks little):
//   README_DIR=/path/to/dir swift test --filter ReadmePictureTests/design
// One at a time: right after the ray traced picture, a window was caught with an older frame in it.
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
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors.map { "\($0)" }.joined(separator: "; ") ?? "no result")")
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

    /// The headphone stand in docs/examples: a base, a post and a saddle that push together. (README_STAND: another copy of it, for when
    /// the one in docs/examples has been tried out in the app.)
    private func stand() async throws -> DocumentModel {
        let file = ProcessInfo.processInfo.environment["README_STAND"].map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/examples/headphone-stand.dimensions")
        let model = DocumentModel(document: try CADDocument.decode(Data(contentsOf: file)))
        try await settle(model)
        return model
    }

    /// The whole window as the screen shows it.
    private func shoot(_ model: DocumentModel, _ name: String, title: String, yaw: Float = -.pi / 3, pitch: Float = 0.45, zoom: Float? = nil,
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
        OpenTabs.shared.wake(window)  // (without an event loop the window never hears that it is in sight)
        defer { window.close() }
        try await settle(model)
        try await prepare()
        try await settle(model)
        try await Task.sleep(for: .seconds(1))
        let view = try #require(model.viewportView), renderer = try #require(view.renderer)
        for _ in 0..<40 {
            // Without a zoom the view is left as the app fits it. Set every time: the app fits it again when a workspace opens.
            if let zoom {
                let b = try #require(model.explodedSceneBounds)
                renderer.camera.yaw = yaw
                renderer.camera.pitch = pitch
                renderer.camera.fit(min: b.min, max: b.max, aspect: 0.9)
                renderer.camera.distance /= zoom
            }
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

    @Test func design() async throws {
        let model = try await stand()
        try await shoot(model, "screenshot", title: "Headphone Stand", yaw: -.pi / 3, pitch: 0.3, zoom: 1.25) {}
    }

    @Test func print() async throws {
        let model = try await stand()
        try await shoot(model, "print", title: "Headphone Stand") {
            model.setWorkspace(.print)
            model.setPrintPreview(true)
        }
    }

    // MARK: Ray traced

    /// A closed smooth curve through points given by angle (a radius for each), as Béziers.
    private func ring(_ sketch: inout Sketch, _ name: String, at c: SIMD2<Double>, count: Int, radius: (Double) -> Double) -> [EntityID] {
        let p = (0..<count).map { i -> SIMD2<Double> in
            let a = 2 * Double.pi * Double(i) / Double(count)
            return c + radius(a) * SIMD2(cos(a), sin(a))
        }
        func point(_ v: SIMD2<Double>, _ id: String) -> EntityID { sketch.addPoint(v.x, v.y, id: id) }
        let ends = p.indices.map { point(p[$0], "\(name)p\($0)") }
        return p.indices.map { i in
            let before = p[(i + count - 1) % count], a = p[i], b = p[(i + 1) % count], after = p[(i + 2) % count]
            let one = point(a + (b - before) / 6, "\(name)a\(i)"), two = point(b - (after - a) / 6, "\(name)b\(i)")
            return sketch.addBezier(start: ends[i], control1: one, control2: two, end: ends[(i + 1) % count], id: "\(name)\(i)")
        }
    }

    /// A twisted vase with soft flutes, open at the top.
    private func vase(_ d: inout CADDocument, _ id: String, at c: SIMD2<Double>, radius: Double, height: Double, turn: Double, flutes: Int = 9) {
        var sketch = Sketch()
        func fluted(_ r: Double) -> (Double) -> Double { { r + 0.075 * radius * cos(Double(flutes) * $0) } }
        let outer = ring(&sketch, "o", at: c, count: flutes * 6, radius: fluted(radius))
        let inner = ring(&sketch, "i", at: c, count: flutes * 6, radius: fluted(radius - 2))
        d.features += [
            Feature(id: id + "_s", name: "Flutes", .sketch(SketchFeature(plane: .xy, sketch: sketch))),
            Feature(id: id, name: "Vase", .twistSweep(TwistSweepFeature(
                sketch: id + "_s", profiles: [ProfileRef(curves: outer + inner, hintU: c.x + radius - 1, hintV: c.y)],
                distance: "\(height) mm", endAngle: "\(turn) deg", pivotU: "\(c.x) mm", pivotV: "\(c.y) mm"))),
            Feature(id: id + "_floor", name: "Floor", .primitive(PrimitiveFeature(
                kind: .cylinder, plane: .xy, u: "\(c.x) mm", v: "\(c.y) mm", height: "2 mm", diameter: "\(2 * radius - 2) mm",
                operation: .join, target: id))),
        ]
        d.hidden.insert(id + "_s")
    }

    /// The samples of an export; fewer while the pictures are being tried out.
    private var samples: Int { ProcessInfo.processInfo.environment["README_SAMPLES"].flatMap(Int.init) ?? Renderer.exportTraceSamples }

    private struct Finish { var material: UInt32 = 4; var hex: String; var roughness: Float = -1 }
    /// Silk filament in the app's own accent colour (`DS.brand`).
    private let silk = Finish(hex: "#5A80F0", roughness: 0.12)

    private func trace(_ model: DocumentModel, _ name: String, finishes: [String: Finish], floor: RenderSettings.Floor, room: RenderSettings.Environment,
                       size: NSSize, yaw: Float, pitch: Float, distance: Float, target: SIMD3<Float>, printed: Bool = false) async throws {
        var settings = RenderSettings.fresh
        settings.apply(RenderSettings.Quality.rayTraced)
        settings.floor = floor
        settings.environment = room
        settings.printedLook = printed
        let looks = try model.visibleMeshes.map { try #require(finishes[$0.id], "no finish for \($0.id)") }
        let beads = printed ? try await PrintedRenderTests.slice(model, inside: []) : []
        let views = RenderViewTests()
        let (picture, _, _) = try await views.render(
            model, name: name, settings: settings, grid: false, size: size, yaw: yaw, pitch: pitch, orthographic: false, distance: distance,
            materials: looks.map(\.material), colors: looks.map { look in
                let c = BodyColor(hex: look.hex)!.components
                return SIMD4(Float(c.0), Float(c.1), Float(c.2), 1)
            }, roughness: looks.map(\.roughness), focus: target, target: target,
            printLook: Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4), sketches: false,
            printedBeads: beads, traceSamples: samples)
        try views.dump(picture, to: directory + "/\(name).png")
    }

    /// The vase from near by, in the beads Bambu Studio lays.
    @Test func printedVase() async throws {
        if !FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app") { return }
        var d = CADDocument()
        vase(&d, "vase", at: SIMD2(0, 0), radius: 24, height: 60, turn: 70)
        let model = DocumentModel(document: d)
        try await settle(model)
        try await trace(model, "raytraced-printed", finishes: ["vase": silk], floor: .charcoal, room: .softboxStudio,
                        size: NSSize(width: 960, height: 600), yaw: -.pi / 2.3, pitch: 0.42, distance: 92, target: SIMD3(0, 0, 46), printed: true)
    }
}
#endif

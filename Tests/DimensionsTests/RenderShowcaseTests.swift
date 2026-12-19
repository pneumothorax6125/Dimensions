// Before-and-after pictures of the Render view: the same part, camera, light and filaments every time, written as PNGs so a
// change to the renderer can be seen side by side. Runs only when SHOWCASE_DIR is set (it is slow, and checks nothing):
//   SHOWCASE_DIR=/path/to/dir [SHOWCASE_PART=/path/to/part.dimensions] swift test --filter RenderShowcaseTests
// Without SHOWCASE_PART it draws a test piece made here: a box with a sloped and a round top, and a cylinder.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SHOWCASE_DIR"] != nil))
@MainActor struct RenderShowcaseTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func part() async throws -> DocumentModel {
        let document: CADDocument
        if let path = ProcessInfo.processInfo.environment["SHOWCASE_PART"] {
            document = try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: path)))
        } else {
            var d = CADDocument()
            d.features = [
                Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "50 mm", length: "40 mm", height: "30 mm"))),
                Feature(id: "s", name: "Sphere1", .primitive(PrimitiveFeature(kind: .sphere, plane: .xy, u: "80 mm", diameter: "36"))),
                Feature(id: "c", name: "Cylinder1", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "-40 mm", height: "40", diameter: "24"))),
            ]
            document = d
        }
        let model = DocumentModel(document: document)
        try await settle(model)
        return model
    }

    /// One filament look: colour, material code (as the viewport passes it: 4 plastic, 1 metal, 2 glass, 3 wood) and roughness.
    struct Look { var name: String; var hex: String; var material: UInt32; var roughness: Float }
    static let looks = [
        Look(name: "pla-basic-bambu-green", hex: "#00AE42", material: 4, roughness: -1),
        Look(name: "pla-matte-charcoal", hex: "#3B3B3B", material: 4, roughness: 0.85),
        Look(name: "pla-silk-gold", hex: "#F4A925", material: 4, roughness: 0.12),
        Look(name: "petg-translucent-blue", hex: "#5C9DD8", material: 2, roughness: -1),
    ]

    @Test func showcase() async throws {
        let dir = ProcessInfo.processInfo.environment["SHOWCASE_DIR"]!
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let model = try await part()
        let bounds = try #require(model.sceneBounds)
        let centre = (bounds.min + bounds.max) / 2
        let size = simd_length(bounds.max - bounds.min)
        let count = model.visibleMeshes.count
        let views = RenderViewTests()

        var realistic = RenderSettings.fresh
        realistic.apply(RenderSettings.Quality.studio)
        var photo = RenderSettings.fresh
        photo.apply(RenderSettings.Quality.studio)  // the old Photo quality is folded into Studio; the file names stay, so before and after line up
        // SHOWCASE_ENVIRONMENT picks another room (a RenderSettings.Environment raw value), to compare them.
        // The Ray Traced quality, path traced to the end as an export is.
        var traced = RenderSettings.fresh
        traced.apply(RenderSettings.Quality.rayTraced)
        if let name = ProcessInfo.processInfo.environment["SHOWCASE_ENVIRONMENT"], let room = RenderSettings.Environment(rawValue: name) {
            realistic.environment = room
            photo.environment = room
            traced.environment = room
        }
        // SHOWCASE_LABELS (a comma-separated list, e.g. "raytraced-print") draws only those cases; without it, all of them.
        let only = ProcessInfo.processInfo.environment["SHOWCASE_LABELS"].map { Set($0.split(separator: ",").map(String.init)) }
        // The printed pictures use the Render view's printed look, with the print settings picked in Bambu Studio on this Mac,
        // and the beads of the part as Bambu Studio really slices it (the inside too, for the translucent filament). Without
        // Bambu Studio they fall back to the drawn print look, as the app does.
        let printLook = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
        var beads: [PrintedBeads?] = []
        if FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app") {
            let start = Date()
            beads = try await PrintedRenderTests.slice(model, inside: Set(model.visibleMeshes.map(\.id)))
            let segments = beads.reduce(0) { $0 + ($1?.mesh.outerSegments ?? 0) }
            let inside = beads.reduce(0) { $0 + ($1?.mesh.innerSegments ?? 0) }
            let slicing = beads.reduce(0) { $0 + ($1?.sliceSeconds ?? 0) }, building = beads.reduce(0) { $0 + ($1?.buildSeconds ?? 0) }
            print("SHOWCASE sliced \(count) bodies in \(String(format: "%.2f", Date().timeIntervalSince(start))) s (Bambu Studio "
                  + "\(String(format: "%.2f", slicing)) s, beads \(String(format: "%.2f", building)) s): \(segments) outside and "
                  + "\(inside) inside segments")
        }

        // SHOWCASE_LOOKS (comma-separated look names) draws only those filaments.
        let looks = ProcessInfo.processInfo.environment["SHOWCASE_LOOKS"].map { Set($0.split(separator: ",").map(String.init)) }
        for look in Self.looks where looks?.contains(look.name) ?? true {
            let c = BodyColor(hex: look.hex)!.components
            let colour = SIMD4(Float(c.0), Float(c.1), Float(c.2), 1)
            for (label, plainSettings, print) in [("realistic", realistic, false), ("realistic-print", realistic, true), ("photo-print", photo, true),
                                                  ("raytraced", traced, false), ("raytraced-print", traced, true)] where only?.contains(label) ?? true {
                var settings = plainSettings
                settings.printedLook = print
                // The whole part, then a close-up of one edge, where layer lines and the top pattern show.
                for (shot, distance, target) in [("whole", size * 1.6, centre), ("close", size * 0.45, SIMD3(bounds.max.x, centre.y, bounds.max.z))] {
                    let started = Date()
                    let (picture, renderer, _) = try await views.render(
                        model, name: "\(look.name)-\(label)-\(shot)", settings: settings, grid: false,
                        size: NSSize(width: 1000, height: 700), yaw: -.pi / 3, pitch: 0.5, orthographic: false,
                        distance: Float(distance), materials: Array(repeating: look.material, count: count),
                        colors: Array(repeating: colour, count: count), roughness: Array(repeating: look.roughness, count: count),
                        target: SIMD3<Float>(Float(target.x), Float(target.y), Float(target.z)), printLook: printLook,
                        sketches: false, printedBeads: print ? beads : [],
                        traceSamples: settings.rayTraced ? Renderer.exportTraceSamples : nil)
                    try views.dump(picture, to: dir + "/\(look.name)-\(label)-\(shot).png")
                    if settings.rayTraced, let t = renderer.pathTracer {
                        Swift.print("SHOWCASE traced \(look.name)-\(shot): \(t.sampleCount) spp in \(String(format: "%.1f", Date().timeIntervalSince(started))) s, "
                              + "\(t.triangleCount) triangles, acceleration structures \(t.accelerationBytes / 1_000_000) MB built in "
                              + "\(String(format: "%.0f", t.lastBuildSeconds * 1000)) ms (GPU), last pass \(t.lastPassSamples) spp in "
                              + "\(String(format: "%.1f", t.lastPassSeconds * 1000)) ms")
                    }
                }
            }
        }
    }

    /// How the Ray Traced quality refines in the view, timed on this Mac: the part printed in the translucent filament (beads and
    /// all), still after a move, drawn frame after frame as the view asks for them. Runs only when SHOWCASE_LABELS has "timing".
    @Test func rayTracedTiming() async throws {
        guard ProcessInfo.processInfo.environment["SHOWCASE_LABELS"]?.contains("timing") == true else { return }
        let model = try await part()
        let bounds = try #require(model.sceneBounds)
        let centre = (bounds.min + bounds.max) / 2
        let count = model.visibleMeshes.count
        var beads: [PrintedBeads?] = []
        if FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app") {
            beads = try await PrintedRenderTests.slice(model, inside: Set(model.visibleMeshes.map(\.id)))
        }
        var traced = RenderSettings.fresh
        traced.apply(RenderSettings.Quality.rayTraced)
        traced.printedLook = true
        let look = Self.looks[3]
        let c = BodyColor(hex: look.hex)!.components
        let colour = SIMD4(Float(c.0), Float(c.1), Float(c.2), 1)
        for size in [NSSize(width: 1000, height: 700), NSSize(width: 2000, height: 1400)] {
            // Drawn once as a still export would be, so the acceleration structures and the room are made before the timing starts.
            let (_, renderer, view) = try await RenderViewTests().render(
                model, name: "timing", settings: traced, grid: false, size: size, yaw: -.pi / 3, pitch: 0.5, orthographic: false,
                distance: Float(simd_length(bounds.max - bounds.min) * 1.6), materials: Array(repeating: look.material, count: count),
                colors: Array(repeating: colour, count: count), roughness: Array(repeating: look.roughness, count: count),
                target: SIMD3<Float>(Float(centre.x), Float(centre.y), Float(centre.z)), sketches: false, printedBeads: beads, traceSamples: 8)
            let tracer = try #require(renderer.pathTracer)
            renderer.traceExport = nil
            // A small turn of the camera is the move; from here the view is still.
            renderer.camera.yaw += 0.01
            let moved = ProcessInfo.processInfo.systemUptime
            view.draw(view.bounds)
            var passTimes: [Double] = [], lastPasses = tracer.passCount
            var at128: Double?
            while renderer.traceRedrawPending && ProcessInfo.processInfo.systemUptime - moved < 60 {
                view.draw(view.bounds)
                tracer.waitUntilDone()
                if tracer.passCount != lastPasses, tracer.lastPassSamples > 0 {
                    passTimes.append(tracer.lastPassSeconds / Double(tracer.lastPassSamples))
                    lastPasses = tracer.passCount
                }
                if at128 == nil, tracer.sampleCount >= 128 { at128 = ProcessInfo.processInfo.systemUptime - moved }
                try await Task.sleep(for: .milliseconds(1))
            }
            let total = ProcessInfo.processInfo.systemUptime - moved
            let perSample = passTimes.sorted()[passTimes.count / 2]
            // Finished: more frames send the GPU nothing.
            let passes = tracer.passCount
            for _ in 0..<10 { view.draw(view.bounds); try await Task.sleep(for: .milliseconds(20)) }
            Swift.print("SHOWCASE timing \(Int(size.width))x\(Int(size.height)): first traced frame "
                        + "\(String(format: "%.0f", (renderer.firstTracedFrameSeconds ?? -1) * 1000)) ms after the move, "
                        + "\(String(format: "%.1f", perSample * 1000)) ms per sample (GPU, median of \(passTimes.count) passes), "
                        + "\(String(format: "%.0f", 1 / perSample)) samples/s, 128 spp at \(String(format: "%.2f", at128 ?? -1)) s, "
                        + "\(tracer.sampleCount) spp at \(String(format: "%.2f", total)) s; after that \(tracer.passCount - passes) passes, "
                        + "redraw pending \(renderer.traceRedrawPending); \(tracer.triangleCount) triangles, "
                        + "\(tracer.accelerationBytes / 1_000_000) MB acceleration structures")
        }
    }
}

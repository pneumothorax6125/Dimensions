// The Render view's known trouble spots, drawn small so a fix can be seen and timed: the printed look from far off (moiré), a
// Ray Traced close-up under soft light (haze), and what a traced sample costs. Runs only when LAB_DIR is set:
//   LAB_DIR=/path/to/dir LAB=moire,soft,speed swift test --filter RenderLabTests
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Testing
import simd
@testable import SimplMaker

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LAB_DIR"] != nil))
@MainActor struct RenderLabTests {
    private static var dir: String { ProcessInfo.processInfo.environment["LAB_DIR"]! }
    private static func wants(_ name: String) -> Bool {
        ProcessInfo.processInfo.environment["LAB"].map { $0.split(separator: ",").contains(Substring(name)) } ?? true
    }
    private static let orange = SIMD4<Float>(0.95, 0.42, 0.13, 1)

    private func stand() async throws -> DocumentModel {
        let path = ProcessInfo.processInfo.environment["SHOWCASE_PART"] ?? NSHomeDirectory() + "/Documents/Mac mini Stand.simplmaker"
        let model = DocumentModel(document: try CADDocument.decode(Data(contentsOf: URL(fileURLWithPath: path))))
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<4000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        return model
    }

    /// The Lighting panel as it was when the traced picture looked hazy: soft light from every side on a slate floor.
    static func softLight(_ quality: RenderSettings.Quality) -> RenderSettings {
        var s = RenderSettings.fresh
        s.apply(quality)
        s.floor = .slate
        s.brightness = 0.5
        s.ambient = 0.32
        s.softness = 0.85
        s.keyLightStrength = 0.5
        s.keyLightSoftness = 0.56
        s.environmentRotation = 190
        s.reflection = 0.2
        s.reflectionBlur = 0
        return s
    }

    /// The printed look seen from far off and low, where a layer is about a pixel high.
    @Test func moire() async throws {
        guard Self.wants("moire") else { return }
        let model = try await stand()
        let bounds = try #require(model.sceneBounds)
        let centre = (bounds.min + bounds.max) / 2, size = simd_length(bounds.max - bounds.min)
        let count = model.visibleMeshes.count
        let beads = try await PrintedRenderTests.slice(model)
        var settings = Self.softLight(.studio)
        settings.printedLook = true
        let printLook = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
        let views = RenderViewTests()
        for (name, factor) in [("far", Float(1.1)), ("mid", 0.55), ("near", 0.25)] {
            let (picture, _, _) = try await views.render(
                model, name: "lab-moire-\(name)", settings: settings, grid: false, size: NSSize(width: 700, height: 300), yaw: -.pi / 2.2,
                pitch: 0.14, orthographic: false, distance: size * factor, materials: Array(repeating: 4, count: count),
                colors: Array(repeating: Self.orange, count: count), roughness: Array(repeating: -1, count: count),
                target: centre, printLook: printLook, sketches: false, printedBeads: beads)
            try views.dump(picture, to: Self.dir + "/moire-\(name).png")
            Swift.print("LAB moire \(name): ripple \(String(format: "%.4f", RenderLab.ripple(picture)))")
        }
    }

    /// A Ray Traced close-up under the soft light, as the view shows it after a few seconds and when finished.
    @Test func soft() async throws {
        guard Self.wants("soft") else { return }
        let model = try await stand()
        let bounds = try #require(model.sceneBounds)
        let centre = (bounds.min + bounds.max) / 2, size = simd_length(bounds.max - bounds.min)
        let count = model.visibleMeshes.count
        let views = RenderViewTests()
        var bare = Self.softLight(.rayTraced)
        bare.bloom = 0
        bare.noise = 0
        bare.vignette = 0
        for (name, settings, samples) in [("studio", Self.softLight(.studio), nil), ("64", Self.softLight(.rayTraced), 64),
                                          ("512", Self.softLight(.rayTraced), 512), ("bare-512", bare, 512)] as [(String, RenderSettings, Int?)] {
            let (picture, _, _) = try await views.render(
                model, name: "lab-soft-\(name)", settings: settings, grid: false, size: NSSize(width: 600, height: 400),
                yaw: -.pi / 3, pitch: 0.75, orthographic: false, distance: size * 0.75, materials: Array(repeating: 4, count: count),
                colors: Array(repeating: Self.orange, count: count), roughness: Array(repeating: -1, count: count),
                target: centre, sketches: false, traceSamples: samples)
            try views.dump(picture, to: Self.dir + "/soft-\(name).png")
        }
    }

    /// What a clean traced picture costs: the noise left after 32 samples (against a 1536-sample picture kept in LAB_DIR from the
    /// first run, so later code is measured against the same one) times what the samples took. Half the figure is a picture
    /// as clean in half the time.
    @Test func efficiency() async throws {
        guard Self.wants("efficiency") else { return }
        let model = try await stand()
        let bounds = try #require(model.sceneBounds)
        let centre = (bounds.min + bounds.max) / 2, size = simd_length(bounds.max - bounds.min)
        let count = model.visibleMeshes.count
        let beads = try await PrintedRenderTests.slice(model)
        let printLook = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
        let views = RenderViewTests()
        for printed in [false, true] {
            for (shot, factor) in [("whole", Float(1.3)), ("close", 0.5)] {
                var settings = Self.softLight(.rayTraced)
                settings.printedLook = printed
                func trace(_ samples: Int) async throws -> (light: [SIMD4<Float>], msPerSample: Double) {
                    let (_, renderer, _) = try await views.render(
                        model, name: "lab-efficiency", settings: settings, grid: false, size: NSSize(width: 300, height: 200), yaw: -.pi / 3,
                        pitch: 0.5, orthographic: false, distance: size * factor, materials: Array(repeating: 4, count: count),
                        colors: Array(repeating: Self.orange, count: count), roughness: Array(repeating: -1, count: count),
                        target: centre, printLook: printLook, sketches: false, printedBeads: printed ? beads : [], traceSamples: samples)
                    let tracer = try #require(renderer.pathTracer)
                    let light = tracer.radiance()
                    return (light, tracer.lastPassSeconds / Double(max(tracer.lastPassSamples, 1)) * 1000)
                }
                let name = "\(printed ? "printed" : "plain")-\(shot)"
                let url = URL(fileURLWithPath: Self.dir + "/reference-\(name).bin")
                var reference: [SIMD4<Float>]
                if let data = try? Data(contentsOf: url) {
                    reference = data.withUnsafeBytes { Array($0.bindMemory(to: SIMD4<Float>.self)) }
                } else {
                    reference = try await trace(1536).light
                    try reference.withUnsafeBytes { Data($0) }.write(to: url)
                }
                let (light, ms) = try await trace(32)
                try #require(light.count == reference.count)
                var error: Double = 0
                for (a, b) in zip(light, reference) {
                    let d = SIMD3(a.x, a.y, a.z) - SIMD3(b.x, b.y, b.z)
                    let l = simd_dot(SIMD3(b.x, b.y, b.z), SIMD3(0.2126, 0.7152, 0.0722))
                    error += Double(simd_dot(d, d) / (l * l + 0.01))
                }
                error /= Double(light.count)
                Swift.print("LAB efficiency \(name): \(String(format: "%.2f", ms)) ms/sample, noise at 32 spp \(String(format: "%.5f", error)), "
                            + "cost \(String(format: "%.4f", ms * error))")
            }
        }
    }

    /// Any part (SHOWCASE_PART) as Studio and Ray Traced draw it with fresh settings, seen from above: to look for what is wrong.
    @Test func look() async throws {
        guard Self.wants("look") else { return }
        let model = try await stand()
        let bounds = try #require(model.sceneBounds)
        let centre = (bounds.min + bounds.max) / 2, size = simd_length(bounds.max - bounds.min)
        let count = model.visibleMeshes.count
        Swift.print("LAB look: \(count) bodies, bounds \(bounds.min) to \(bounds.max)")
        let views = RenderViewTests()
        for (name, quality, samples) in [("studio", RenderSettings.Quality.studio, nil), ("traced", .rayTraced, 128)] as [(String, RenderSettings.Quality, Int?)] {
            var settings = RenderSettings.fresh
            settings.apply(quality)
            // LAB_SETTINGS: a file of the app's own saved render settings, to draw exactly what the app draws.
            if let file = ProcessInfo.processInfo.environment["LAB_SETTINGS"] {
                settings = try JSONDecoder().decode(RenderSettings.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
                settings.rayTraced = quality == .rayTraced
                if ProcessInfo.processInfo.environment["LAB_PLAIN"] != nil { settings.printedLook = false }
                if let soft = ProcessInfo.processInfo.environment["LAB_SOFT"].flatMap(Double.init) { settings.softness = soft }
                if let v = ProcessInfo.processInfo.environment["LAB_CONTACT"].flatMap(Double.init) { settings.contactShadows = v }
                if let v = ProcessInfo.processInfo.environment["LAB_OCC"].flatMap(Double.init) { settings.occlusion = v }
                if ProcessInfo.processInfo.environment["LAB_NOSHADOW"] != nil { settings.shadows = false }
            }
            let beads = settings.printedLook ? try await PrintedRenderTests.slice(model) : []
            Swift.print("LAB look \(name): \(beads.count) sliced bodies, \(beads.compactMap { $0 }.count) with beads")
            for (body, bead) in zip(model.visibleMeshes, beads) {
                let (lo, hi) = PrintedModel.bounds(body.mesh)
                let v = bead?.mesh.vertices ?? []
                Swift.print("LAB body \(body.name): part \(lo) to \(hi); beads x \(v.map(\.px).min() ?? 0)…\(v.map(\.px).max() ?? 0) "
                            + "y \(v.map(\.py).min() ?? 0)…\(v.map(\.py).max() ?? 0) z \(v.map(\.pz).min() ?? 0)…\(v.map(\.pz).max() ?? 0)")
            }
            let printLook = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
            let (picture, _, _) = try await views.render(
                model, name: "lab-look-\(name)", settings: settings, grid: false, size: NSSize(width: 600, height: 500), yaw: -.pi / 4,
                pitch: 0.75, orthographic: false, distance: size * 1.3, materials: Array(repeating: 4, count: count),
                colors: Array(repeating: SIMD4(0.9, 0.9, 0.9, 1), count: count), roughness: Array(repeating: -1, count: count),
                target: centre, printLook: printLook, sketches: false, printedBeads: beads, traceSamples: samples)
            try views.dump(picture, to: Self.dir + "/look-\(name).png")
        }
    }

    /// What one traced sample per pixel costs on the GPU, plain and with the printed beads.
    @Test func speed() async throws {
        guard Self.wants("speed") else { return }
        let model = try await stand()
        let bounds = try #require(model.sceneBounds)
        let centre = (bounds.min + bounds.max) / 2, size = simd_length(bounds.max - bounds.min)
        let count = model.visibleMeshes.count
        let beads = try await PrintedRenderTests.slice(model)
        let printLook = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)
        let views = RenderViewTests()
        for printed in [false, true] {
            for (shot, factor) in [("whole", Float(1.3)), ("close", 0.5)] {
                var settings = Self.softLight(.rayTraced)
                settings.printedLook = printed
                let (picture, renderer, _) = try await views.render(
                    model, name: "lab-speed", settings: settings, grid: false, size: NSSize(width: 600, height: 400), yaw: -.pi / 3,
                    pitch: 0.5, orthographic: false, distance: size * factor, materials: Array(repeating: 4, count: count),
                    colors: Array(repeating: Self.orange, count: count), roughness: Array(repeating: -1, count: count),
                    target: centre, printLook: printLook, sketches: false, printedBeads: printed ? beads : [], traceSamples: 48)
                let tracer = try #require(renderer.pathTracer)
                tracer.waitUntilDone()
                try views.dump(picture, to: Self.dir + "/speed-\(printed ? "printed" : "plain")-\(shot).png")
                Swift.print("LAB speed \(printed ? "printed" : "plain") \(shot) \(picture.width)×\(picture.height): "
                            + "\(String(format: "%.2f", tracer.lastPassSeconds / Double(max(tracer.lastPassSamples, 1)) * 1000)) ms/sample, "
                            + "\(tracer.triangleCount) triangles")
            }
        }
    }
}

enum RenderLab {
    /// How much a picture ripples from pixel to pixel: the mean size of each pixel's difference from the average of its four
    /// neighbours (in luminance, 0 to 1). A smooth or evenly lit surface gives nearly nothing; moiré and stair-stepped lines a lot.
    static func ripple(_ p: RenderViewTests.Picture) -> Float {
        func luma(_ x: Int, _ y: Int) -> Float { simd_dot(p.color(x, y), SIMD3(0.2126, 0.7152, 0.0722)) }
        var sum: Float = 0
        var n = 0
        for y in stride(from: 1, to: p.height - 1, by: 1) {
            for x in stride(from: 1, to: p.width - 1, by: 1) {
                let around = (luma(x - 1, y) + luma(x + 1, y) + luma(x, y - 1) + luma(x, y + 1)) / 4
                sum += abs(luma(x, y) - around)
                n += 1
            }
        }
        return n > 0 ? sum / Float(n) : 0
    }
}

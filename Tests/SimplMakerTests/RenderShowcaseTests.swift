// Before-and-after pictures of the Render view: the same part, camera, light and filaments every time, written as PNGs so a
// change to the renderer can be seen side by side. Runs only when SHOWCASE_DIR is set (it is slow, and checks nothing):
//   SHOWCASE_DIR=/path/to/dir [SHOWCASE_PART=/path/to/part.simplmaker] swift test --filter RenderShowcaseTests
// Without SHOWCASE_PART it draws a test piece made here: a box with a sloped and a round top, and a cylinder.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Testing
import simd
@testable import SimplMaker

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
        if let name = ProcessInfo.processInfo.environment["SHOWCASE_ENVIRONMENT"], let room = RenderSettings.Environment(rawValue: name) {
            realistic.environment = room
            photo.environment = room
        }
        // The printed pictures use the Render view's printed look, with the print settings picked in Bambu Studio on this Mac.
        let printLook = Renderer.PrintLook.render(process: BambuStudioProcess.read(), layer: 0.2, nozzle: 0.4)

        for look in Self.looks {
            let c = BodyColor(hex: look.hex)!.components
            let colour = SIMD4(Float(c.0), Float(c.1), Float(c.2), 1)
            for (label, plainSettings, print) in [("realistic", realistic, false), ("realistic-print", realistic, true), ("photo-print", photo, true)] {
                var settings = plainSettings
                settings.printedLook = print
                // The whole part, then a close-up of one edge, where layer lines and the top pattern show.
                for (shot, distance, target) in [("whole", size * 1.6, centre), ("close", size * 0.45, SIMD3(bounds.max.x, centre.y, bounds.max.z))] {
                    let (picture, _, _) = try await views.render(
                        model, name: "\(look.name)-\(label)-\(shot)", settings: settings, grid: false,
                        size: NSSize(width: 1000, height: 700), yaw: -.pi / 3, pitch: 0.5, orthographic: false,
                        distance: Float(distance), materials: Array(repeating: look.material, count: count),
                        colors: Array(repeating: colour, count: count), roughness: Array(repeating: look.roughness, count: count),
                        target: SIMD3<Float>(Float(target.x), Float(target.y), Float(target.z)), printLook: printLook,
                        sketches: false)
                    try views.dump(picture, to: dir + "/\(look.name)-\(label)-\(shot).png")
                }
            }
        }
    }
}

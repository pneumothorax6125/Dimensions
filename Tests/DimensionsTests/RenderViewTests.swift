// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
import simd
@testable import Dimensions

/// The Render view as drawn: a solid floor in place of the grid, and a light that stays where it is set.
/// Set RENDER_DUMP_DIR to also write each picture there as a PNG.
@Suite @MainActor struct RenderViewTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A 60 × 40 × 30 mm box standing on the floor, and a cylinder beside it.
    private func loaded() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [
            Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "30 mm"))),
            Feature(id: "c", name: "Cylinder1", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "90 mm", height: "30", diameter: "20"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    struct Picture {
        var width: Int, height: Int
        var bgra: [UInt8]
        func color(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let i = (y * width + x) * 4
            return SIMD3(Float(bgra[i + 2]), Float(bgra[i + 1]), Float(bgra[i])) / 255
        }
    }

    func render(_ model: DocumentModel, name: String, settings: RenderSettings?, grid: Bool = true, print: Bool = false, size: NSSize = NSSize(width: 800, height: 560),
                        yaw: Float = -.pi / 3, pitch: Float = 0.55, orthographic: Bool = true,
                        distance: Float = 260, materials: [UInt32] = [], colors: [SIMD4<Float>?] = [], roughness: [Float] = [], focus: SIMD3<Float>? = nil, selected: [UInt32] = [], faceLooks: [[Int: Renderer.FaceLook]] = [], opacity: [Float] = [],
                        target: SIMD3<Float> = SIMD3(45, 20, 15), printLook: Renderer.PrintLook? = nil,
                        sketches: Bool = true, printedBeads: [PrintedBeads?] = [],
                        traceSamples: Int? = nil, colorBands: [ColorBands?] = [], notPrinted: [Bool] = []) async throws -> (Picture, Renderer, ViewportMTKView) {
        let view = ViewportMTKView(frame: NSRect(origin: .zero, size: size), device: nil)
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
        renderer.showGrid = grid
        renderer.showAxes = grid
        renderer.renderSettings = settings
        renderer.printPreview = print
        if let printLook { renderer.renderPrint = printLook }
        renderer.bodyMaterials = materials
        renderer.bodyRoughness = roughness
        renderer.focusPoint = focus
        renderer.selected = selected
        renderer.bodyColors = colors
        renderer.faceLooks = faceLooks
        renderer.bodyOpacity = opacity
        renderer.notPrinted = notPrinted
        renderer.printedBeads = printedBeads
        renderer.colorBands = colorBands
        renderer.sceneBounds = model.sceneBounds
        renderer.camera.orthographic = orthographic
        renderer.camera.target = target
        renderer.camera.distance = distance
        renderer.camera.yaw = yaw
        renderer.camera.pitch = pitch
        // Without sketches the picture shows the part alone, as the Render workspace does (its overlay leaves them out).
        renderer.setOverlay(sketches ? model.sketchOverlay() : SketchOverlay())
        // The Ray Traced quality traces its picture to this many samples in the first frame, as an export does, instead of refining
        // it over many frames while the view stays still.
        if let traceSamples { renderer.traceExport = Renderer.TraceExport(samples: traceSamples, seed: 0) }

        var picture = Picture(width: 0, height: 0, bgra: [])
        var last: [UInt8] = []
        // Only a frame that was drawn counts: a busy GPU skips one now and then, and two reads of the same old frame (the
        // scene not drawn yet) looked settled when the tests alongside kept it busy.
        var drawn = 0
        renderer.onFrame = { _ in drawn += 1 }
        defer { renderer.onFrame = nil }
        for _ in 0..<40 {
            let before = drawn
            view.draw(view.bounds)
            renderer.waitForGPU()
            try await Task.sleep(for: .milliseconds(100))
            guard drawn > before, let texture = view.fullSizeTexture else { continue }
            var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
            texture.getBytes(&bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            picture = Picture(width: texture.width, height: texture.height, bgra: bytes)
            if bytes == last && !ViewportSnapshot.isBlank(bytes) { break }
            last = bytes
        }
        try #require(picture.width > 0, "no frame came at the view's full size")
        if let dir = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] { try dump(picture, to: dir + "/\(name).png") }
        withExtendedLifetime(window) {}
        return (picture, renderer, view)
    }

    func dump(_ p: Picture, to path: String) throws {
        var rgba = p.bgra
        for i in stride(from: 0, to: rgba.count, by: 4) { rgba.swapAt(i, i + 2) }
        let provider = try #require(CGDataProvider(data: Data(rgba) as CFData))
        let image = try #require(CGImage(width: p.width, height: p.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: p.width * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try #require(CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    /// Where a point of the scene lands in the picture, in its pixels.
    private func pixel(of p: SIMD3<Float>, _ picture: Picture, _ renderer: Renderer, _ view: ViewportMTKView) -> (x: Int, y: Int) {
        let q = renderer.camera.project(p, viewSize: view.bounds.size)!
        let scale = CGFloat(picture.width) / view.bounds.width
        return (Int(q.x * scale), Int(q.y * scale))
    }

    @Test func theFloorReplacesTheGridAndTheBackdropIsTheFloorsOwnColour() async throws {
        let model = try await loaded()
        var settings = RenderSettings.quiet
        settings.floor = .white
        let (picture, renderer, view) = try await render(model, name: "studio", settings: settings)
        // A spot of floor well away from the bodies, where the grid used to have its lines, is the floor's lit colour, everywhere the same.
        let a = pixel(of: SIMD3(-10, 80, 0), picture, renderer, view), b = pixel(of: SIMD3(-10, 83, 0), picture, renderer, view)
        let floorA = picture.color(a.x, a.y), floorB = picture.color(b.x, b.y)
        #expect(simd_distance(floorA, floorB) < 0.01, "no grid line crosses the floor")
        #expect(abs(floorA.x - settings.floorColor.x) < 0.04, "the floor is the colour the settings give: \(floorA) vs \(settings.floorColor)")
        // The corner of the picture is floor fading into the backdrop: between the two.
        let corner = picture.color(2, 2)
        #expect(corner.x > settings.backdropColor.x - 0.04 && corner.x < settings.floorColor.x + 0.04, "the backdrop: \(corner)")
    }

    @Test func withoutRenderSettingsTheViewIsAsItWas() async throws {
        let model = try await loaded()
        let (plain, _, _) = try await render(model, name: "plain", settings: nil)
        // The usual background is light in a light appearance and dark in a dark one: take the floor from the other end, so
        // that the two pictures differ whichever this Mac is in.
        var settings = RenderSettings()
        settings.floor = plain.color(2, 2).x > 0.5 ? .charcoal : .white
        let (rendered, _, _) = try await render(model, name: "plain-rendered", settings: settings)
        #expect(abs(plain.color(2, 2).x - rendered.color(2, 2).x) > 0.3, "the usual background, not the floor")
    }

    /// In an orthographic view the camera's `eye` is only a point near the model, so a top seen at a shallow angle can lie
    /// above it. The face must still be shaded as one turned toward the viewer, the same at any distance.
    @Test func aFaceSeenAtAShallowAngleKeepsItsShadeInAnOrthographicView() async throws {
        let model = try await loaded()
        let top = SIMD3<Float>(83, 0, 30)  // on the cylinder's top, near its left rim, which stays in view when close
        func shade(distance: Float) async throws -> Float {
            let (picture, renderer, view) = try await render(model, name: "shallow-\(Int(distance))", settings: .quiet, yaw: -.pi / 3,
                                                             pitch: 0.2, distance: distance)
            #expect(renderer.camera.eye.z < top.z || distance > 100, "the eye is below the top face")
            let q = pixel(of: top, picture, renderer, view)
            return picture.color(q.x, q.y).x
        }
        let far = try await shade(distance: 260), near = try await shade(distance: 60)
        #expect(abs(far - near) < 0.03, "the top is \(far) from far away and \(near) from near: it must not turn dark")
    }

    @Test func theLightStaysWhereItIsSetWhenTheViewTurns() async throws {
        let model = try await loaded()
        var settings = RenderSettings.quiet
        settings.direction = 0     // from the +X side
        settings.height = 20
        settings.brightness = 1.2
        settings.ambient = 0.2
        let lo = try #require(model.sceneBounds).min  // the box's near-bottom corner on the floor
        // Seen from two directions, the box's +X wall is the lit one both times (the highlight on it moves with the view).
        func wallBrightness(yaw: Float) async throws -> (lit: Float, dark: Float) {
            let (picture, renderer, view) = try await render(model, name: "light-\(Int(yaw * 100))", settings: settings, yaw: yaw, pitch: 0.25)
            let lit = pixel(of: SIMD3(lo.x + 60, lo.y + 20, 15), picture, renderer, view)    // the +X wall
            let dark = pixel(of: SIMD3(lo.x + 30, lo.y, 15), picture, renderer, view)    // the -Y wall, which both views see too
            return (picture.color(lit.x, lit.y).x, picture.color(dark.x, dark.y).x)
        }
        let a = try await wallBrightness(yaw: -.pi / 3)
        let b = try await wallBrightness(yaw: -.pi / 6)
        #expect(a.lit > a.dark + 0.1, "the wall toward the light is brighter: \(a)")
        #expect(b.lit > b.dark + 0.1, "and from another side too: \(b)")
    }

    /// A box's shadow falls on the floor away from the light, and not at all without shadows; the floor under the box shows it upside down.
    @Test func bodiesCastShadowsAndShowInTheFloor() async throws {
        let model = try await loaded()
        let lo = try #require(model.sceneBounds).min
        var settings = RenderSettings.quiet
        settings.direction = 0   // the light comes from the +X side: the shadow falls toward -X
        settings.height = 40
        settings.softness = 0.1
        settings.reflection = 0
        func floorBrightness(_ settings: RenderSettings, at p: SIMD3<Float>, name: String) async throws -> Float {
            let (picture, renderer, view) = try await render(model, name: name, settings: settings, yaw: -.pi / 3, pitch: 0.7)
            let q = pixel(of: p, picture, renderer, view)
            return picture.color(q.x, q.y).x
        }
        let inShadow = SIMD3<Float>(lo.x - 12, lo.y + 20, 0), clear = SIMD3<Float>(lo.x + 30, lo.y + 120, 0)
        let shaded = try await floorBrightness(settings, at: inShadow, name: "shadow")
        let open = try await floorBrightness(settings, at: clear, name: "shadow-open")
        #expect(shaded < open - 0.15, "the floor beside the box, away from the light, is in its shadow: \(shaded) vs \(open)")
        settings.shadows = false
        let none = try await floorBrightness(settings, at: inShadow, name: "no-shadow")
        #expect(abs(none - open) < 0.03, "no shadow without shadows: \(none) vs \(open)")

        // The reflection: the floor just in front of the box's foot is darker with it than without.
        settings.shadows = false
        let foot = SIMD3<Float>(lo.x + 30, lo.y - 3, 0)
        settings.reflection = 0
        let bare = try await floorBrightness(settings, at: foot, name: "no-reflection")
        settings.reflection = 1
        let mirrored = try await floorBrightness(settings, at: foot, name: "reflection")
        #expect(mirrored < bare - 0.02, "the floor shows the box: \(mirrored) vs \(bare)")
    }

    /// Blur softens the reflection: along a row through the box's reflection its side edge is a gentler step, while the
    /// foot of the box (where it meets the floor) stays about as dark.
    @Test func theReflectionCanBeBlurred() async throws {
        let model = try await loaded()
        let lo = try #require(model.sceneBounds).min
        var settings = RenderSettings.quiet
        settings.shadows = false
        settings.reflection = 1
        func scan(blur: Double, name: String) async throws -> (steepest: Float, foot: Float) {
            settings.reflectionBlur = blur
            let (picture, renderer, view) = try await render(model, name: name, settings: settings, yaw: -.pi / 3, pitch: 0.7)
            let foot = pixel(of: SIMD3(lo.x + 30, lo.y, 0), picture, renderer, view)
            let corner = pixel(of: SIMD3(lo.x + 60, lo.y, 0), picture, renderer, view)  // the box's lowest point on the screen
            let row = corner.y + 18  // below the box, well down its reflection, where the blur has grown
            var steepest: Float = 0, last = picture.color(max(foot.x - 330, 1), row).x
            for x in max(foot.x - 329, 2)..<min(foot.x + 330, picture.width - 1) {
                let c = picture.color(x, row).x
                steepest = max(steepest, abs(c - last))
                last = c
            }
            return (steepest, picture.color(foot.x, foot.y + 4).x)
        }
        let sharp = try await scan(blur: 0, name: "blur-0")
        let soft = try await scan(blur: 1, name: "blur-1")
        _ = try await scan(blur: 0.5, name: "blur-half")
        #expect(sharp.steepest > 0.015, "the unblurred reflection has an edge: \(sharp.steepest)")
        #expect(soft.steepest < sharp.steepest * 0.7, "the blurred one is gentler: \(soft.steepest) vs \(sharp.steepest)")
    }

    /// Noise is grain over the floor, the backdrop and the bodies alike: flat colour turns grainy, and none at 0.
    @Test func noiseGrainsTheWholeView() async throws {
        let model = try await loaded()
        let lo = try #require(model.sceneBounds).min
        var settings = RenderSettings.quiet
        settings.shadows = false
        settings.reflection = 0
        func grain(_ noise: Double, name: String) async throws -> (floor: Float, body: Float) {
            settings.noise = noise
            let (picture, renderer, view) = try await render(model, name: name, settings: settings, yaw: -.pi / 3, pitch: 0.7)
            /// How much a patch of flat colour varies, as the mean step between neighbouring pixels.
            func roughness(_ centre: (x: Int, y: Int)) -> Float {
                var total: Float = 0, count: Float = 0
                for y in (centre.y - 12)..<(centre.y + 12) {
                    for x in (centre.x - 12)..<(centre.x + 12) {
                        total += abs(picture.color(x + 1, y).x - picture.color(x, y).x)
                        count += 1
                    }
                }
                return total / count
            }
            let floorSpot = pixel(of: SIMD3(lo.x - 40, lo.y + 100, 0), picture, renderer, view)
            let bodySpot = pixel(of: SIMD3(lo.x + 30, lo.y + 20, 30), picture, renderer, view)  // the middle of the box's top
            return (roughness(floorSpot), roughness(bodySpot))
        }
        let quiet = try await grain(0, name: "noise-0")
        let grainy = try await grain(1, name: "noise-1")
        _ = try await grain(0.2, name: "noise-default")
        #expect(quiet.floor < 0.004 && quiet.body < 0.004, "no grain without noise: \(quiet)")
        #expect(grainy.floor > 0.015, "the floor is grainy: \(grainy.floor)")
        #expect(grainy.body > 0.015, "and so is the body: \(grainy.body)")
    }

    /// Export render: the view's picture as PNG data, at the view's full size, the same as what it drew.
    @Test func theViewCanHandOverItsPictureAsAPNG() async throws {
        let model = try await loaded()
        var settings = RenderSettings.quiet
        settings.shadows = false
        let (picture, _, view) = try await render(model, name: "export-source", settings: settings)
        let png: Data? = await withCheckedContinuation { continuation in
            view.exportPNG { continuation.resume(returning: $0) }
        }
        let data = try #require(png, "a picture came back")
        if let dir = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] { try data.write(to: URL(fileURLWithPath: dir + "/export.png")) }
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(rep.pixelsWide == picture.width && rep.pixelsHigh == picture.height, "full size: \(rep.pixelsWide) x \(rep.pixelsHigh)")
        // The middle of the box and a spot of floor are the same colours in the PNG as in the view's own frame.
        for (x, y) in [(picture.width / 4, picture.height / 2), (10, 10), (picture.width - 10, picture.height - 10)] {
            var raw = [Int](repeating: 0, count: 5)
            rep.getPixel(&raw, atX: x, y: y)
            let seen = picture.color(x, y)
            #expect(abs(Float(raw[0]) / 255 - seen.x) < 0.01 && abs(Float(raw[2]) / 255 - seen.z) < 0.01, "pixel \(x),\(y): \(raw) vs \(seen)")
        }
        #expect(view.framebufferOnly, "the view goes back to only displaying its frames")
    }

    /// A saved picture is confirmed as any other export is; it used to be written without a word.
    @Test func aSavedPictureIsConfirmed() async throws {
        let model = try await loaded()
        let (_, _, view) = try await render(model, name: "saved-source", settings: .quiet)
        model.viewportView = view
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        await model.saveImage(format: .png, transparent: false, to: file)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(model.savedFiles == [file])
        #expect(!model.makingPicture)
    }

    /// DIM-82: a body picked to colour it was saved in its highlight colour.
    @Test func aSavedPictureShowsNoSelection() async throws {
        let model = try await loaded()
        let (_, renderer, view) = try await render(model, name: "selected-source", settings: .quiet)
        let before = try #require(await view.exportImage(.png, transparent: false, frames: 1))
        let plain = try #require(NSBitmapImageRep(data: before))
        let faces = model.meshes[0].mesh.faceNames.indices.map { PickID(body: 0, face: $0).raw }
        renderer.selected = faces
        renderer.hovered = faces[0]
        let after = try #require(await view.exportImage(.png, transparent: false, frames: 1))
        let picked = try #require(NSBitmapImageRep(data: after))
        var a = [Int](repeating: 0, count: 5), b = a
        plain.getPixel(&a, atX: plain.pixelsWide / 4, y: plain.pixelsHigh / 2)
        picked.getPixel(&b, atX: plain.pixelsWide / 4, y: plain.pixelsHigh / 2)
        #expect(zip(a, b).allSatisfy { abs($0 - $1) <= 3 }, "the middle of the box: \(a) without a selection, \(b) with one")
        #expect(renderer.selected == faces && renderer.hovered == faces[0], "it stays picked in the view")
    }

    /// The Ray Traced progress was cut off by the toolbar, and pushed the tools after it out of a small window.
    @Test func theRayTracedProgressTakesOneButtonsRoom() {
        for samples in [0, 99, 100] {
            let status = TraceStatus()
            (status.active, status.samples, status.target) = (true, samples, 100)
            #expect(NSHostingView(rootView: TraceIndicator(status: status).fixedSize()).fittingSize == NSSize(width: 28, height: 28))
        }
    }

    /// An empty part was a white screen with a full set of tools.
    @Test func anEmptyPartHasNoRenderTools() async throws {
        #expect(RenderToolbar(model: DocumentModel(document: CADDocument())).sections.isEmpty)
        #expect(try await RenderToolbar(model: loaded()).sections.map(\.id).contains("quality"))
    }

    /// Transparent export: the backdrop and floor are see-through, the body is solid and keeps the colour it has in the opaque picture.
    @Test func aTransparentExportLeavesOutTheBackgroundAndKeepsTheBody() async throws {
        let model = try await loaded()
        var settings = RenderSettings.fresh
        settings.exportQuality = .standard
        let (picture, _, view) = try await render(model, name: "transparent-source", settings: settings)
        let opaque = try #require(await view.exportImage(.png, transparent: false, frames: 1))
        let clear = try #require(await view.exportImage(.png, transparent: true, frames: 1))
        if let dir = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] { try clear.write(to: URL(fileURLWithPath: dir + "/transparent.png")) }
        let solid = try #require(NSBitmapImageRep(data: opaque))
        let rep = try #require(NSBitmapImageRep(data: clear))
        #expect(rep.hasAlpha && rep.pixelsWide == picture.width && rep.pixelsHigh == picture.height)
        func rgba(_ r: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] {
            var raw = [Int](repeating: 0, count: 5)
            r.getPixel(&raw, atX: x, y: y)
            return raw
        }
        for (x, y) in [(5, 5), (picture.width - 5, picture.height - 5), (picture.width / 2, picture.height - 8)] {
            #expect(rgba(rep, x, y)[3] == 0, "background at \(x),\(y) is see-through: \(rgba(rep, x, y))")
        }
        // The middle of the box's top: solid, and the same colour as with the background.
        let (x, y) = (picture.width / 4, picture.height / 2)
        let body = rgba(rep, x, y), plain = rgba(solid, x, y)
        #expect(body[3] == 255, "the body is solid: \(body)")
        #expect(zip(body.prefix(3), plain.prefix(3)).allSatisfy { abs($0 - $1) <= 6 }, "the body's colour is kept: \(body) vs \(plain)")
        #expect(view.renderer?.matte == nil && view.renderer?.jitter == .zero, "the renderer goes back to how it was")
    }

    /// The pictures of an export are drawn apart: the view on screen draws what it drew before, never the black or white one.
    @Test func anExportDoesNotDrawIntoTheViewOnScreen() async throws {
        let model = try await loaded()
        let (picture, renderer, view) = try await render(model, name: "export-apart", settings: RenderSettings.quiet)
        let task = Task { @MainActor in await view.exportImage(.png, transparent: true, frames: 2) }
        // While it runs the view is drawn over and over, as it is when the pointer moves: every frame is the same one.
        for _ in 0..<8 {
            view.draw(view.bounds)
            let texture = try #require(view.fullSizeTexture)
            var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
            texture.getBytes(&bytes, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            #expect(renderer.matte == nil && renderer.jitter == .zero)
            #expect(bytes == picture.bgra, "the view still shows its own picture")
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(await task.value != nil)
    }

    /// The plain 3D view too: the grid and axes are part of the background.
    @Test func aTransparentExportOfThePlainViewHasNoGrid() async throws {
        let model = try await loaded()
        let (picture, _, view) = try await render(model, name: "transparent-plain-source", settings: nil)
        let clear = try #require(await view.exportImage(.png, transparent: true, frames: 1))
        let rep = try #require(NSBitmapImageRep(data: clear))
        var seen = 0
        for y in stride(from: 0, to: picture.height, by: 6) {
            for x in stride(from: 0, to: picture.width / 8, by: 6) {  // the left strip is empty of body
                var raw = [Int](repeating: 0, count: 5)
                rep.getPixel(&raw, atX: x, y: y)
                if raw[3] != 0 { seen += 1 }
            }
        }
        #expect(seen == 0, "nothing but the body is drawn: \(seen) pixels were not see-through")
    }

    @Test func aJPEGExportIsOpaqueAndOfTheViewsSize() async throws {
        let model = try await loaded()
        let (picture, _, view) = try await render(model, name: "jpeg-source", settings: RenderSettings.quiet)
        // JPEG cannot be see-through: asking for it still gives the picture with its background.
        let data = try #require(await view.exportImage(.jpeg, transparent: true, frames: 1))
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(!rep.hasAlpha && rep.pixelsWide == picture.width)
        #expect(data.starts(with: [0xFF, 0xD8]), "a JPEG")
    }

    /// The Render view shows the part alone: no sketch curves, profile fills or construction planes, until a tool needs them.
    @Test func theRenderViewLeavesOutSketchesAndPlanes() async throws {
        var sketch = Sketch()
        let r = sketch.addRectangle(0, 0, 10, 10, lineIDs: ["A", "B", "C", "D"])
        sketch.constrain(.fix(r.corners[0], x: 0, y: 0)); sketch.constrain(.fix(r.corners[2], x: 10, y: 10))
        var d = CADDocument()
        d.features = [
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: sketch))),
            Feature(id: "p", name: "Plane1", .plane(PlaneFeature(base: .xz, offset: "5 mm"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        let before = model.sketchOverlay()
        #expect(!before.inactive.isEmpty && !before.regionIndices.isEmpty && !before.planeIndices.isEmpty, "they show as usual")

        model.setRenderView(true)
        let rendered = model.sketchOverlay()
        #expect(rendered.inactive.isEmpty && rendered.regionIndices.isEmpty && rendered.planeIndices.isEmpty
                && rendered.planeOutline.isEmpty && rendered.planeEdges.isEmpty, "the Render view leaves them out")

        model.pendingTool = .extrude   // a tool waiting for a profile needs the sketch
        #expect(!model.sketchOverlay().regionIndices.isEmpty, "a tool that picks profiles has them back")
        model.pendingTool = nil

        model.setRenderView(false)
        #expect(!model.sketchOverlay().inactive.isEmpty, "and they return when the view is off")
    }

    @Test func noiseStartsAtTenPercent() {
        #expect(RenderSettings().noise == 0.1)
    }

    @Test func aCustomFloorColourIsKeptAndLightsTheFloor() throws {
        var s = RenderSettings()
        s.floor = .custom
        s.customFloor = BodyColor(hex: "#C82828")!
        let back = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(s))
        #expect(back.floor == .custom && back.customFloor == s.customFloor)
        let c = back.floorColor
        #expect(c.x > c.y * 2 && c.x > c.z * 2, "the floor is red: \(c)")
        #expect(!RenderSettings.Floor.presets.contains(.custom))
    }

    @Test func settingsKeptByAnOlderVersionStillLoad() throws {
        let old = #"{"floor":"sand","brightness":1,"direction":-90,"height":40,"ambient":0.3,"showEdges":true}"#
        let s = try JSONDecoder().decode(RenderSettings.self, from: Data(old.utf8))
        #expect(s.floor == .sand && s.showEdges && s.brightness == 1)
        #expect(s.shadows && s.reflection == RenderSettings().reflection, "the newer settings keep their defaults")
    }

    @Test func theLightMatrixTakesInTheWholePartAndTheFloorUnderIt() {
        let lo = SIMD3<Float>(0, 0, 0), hi = SIMD3<Float>(60, 40, 30)
        let light = SIMD3<Float>(0.5, -0.4, 0.77)
        let m = Renderer.lightProjection(toward: light, lo: lo, hi: hi)
        for i in 0..<8 {
            let p = SIMD4<Float>(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z, 1)
            let c = m.matrix * p
            #expect(abs(c.x) <= 1.001 && abs(c.y) <= 1.001 && c.z >= -0.001 && c.z <= 1.001, "corner \(i) lands in the map: \(c)")
        }
        // Floor under the part, along the light, is inside the depth range too.
        let floor = m.matrix * SIMD4<Float>(0, 0, 0, 1)
        #expect(floor.z >= -0.001 && floor.z <= 1.001)
        #expect(m.depth > 30 && m.extent.x > 40)
    }

    @Test func theRenderViewIsOffInSketchAndExclusiveWithThePrintPreview() async throws {
        let model = try await loaded()
        model.setRenderView(true)
        #expect(model.renderView && model.showRenderOptions)
        model.setPrintPreview(true)
        #expect(!model.renderView && model.printPreview)
        model.setRenderView(true)
        #expect(model.renderView && !model.printPreview)
        model.visualStyle = .wireframe
        model.setRenderView(true)
        #expect(model.visualStyle.isShaded, "the render view needs a shaded style")
    }

    @Test func theDialsBearingIsACompassAngleFromAbove() {
        var s = RenderSettings()
        s.direction = 90      // toward +Y: straight up on a dial seen from above
        #expect(abs(s.bearing - 0) < 1e-9)
        s.direction = 0       // toward +X: a quarter turn clockwise
        #expect(abs(s.bearing - 90) < 1e-9)
        s.direction = -90
        #expect(abs(s.bearing - 180) < 1e-9)
        s.direction = 180
        #expect(abs(s.bearing - 270) < 1e-9)
        for b in stride(from: 0.0, to: 360.0, by: 37.0) {   // and back again
            s.bearing = b
            #expect(abs(s.bearing - b) < 1e-9, "\(b)")
            #expect(s.direction > -180 && s.direction <= 180)
        }
    }

    @Test func adjustingALightLeavesThePresetForCustom() {
        var s = RenderSettings()
        #expect(s.matchingPreset == .studio)
        s.apply(.soft)
        #expect(s.matchingPreset == .soft)
        s.brightness += 0.1
        #expect(s.matchingPreset == nil, "Custom")
        s.apply(.dramatic)
        #expect(s.matchingPreset == .dramatic)
        s.softness = 0.9
        #expect(s.matchingPreset == .dramatic, "the shadows' softness is not part of the light")
        s.floor = .sand
        s.reflection = 0
        #expect(s.matchingPreset == .dramatic, "the floor and reflection are not the light")
    }

    /// Only for looking at: the panel drawn to a picture.
    @Test func thePanelAsAPicture() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] else { return }
        let model = DocumentModel(document: CADDocument())
        model.renderSettings.floor = .mid
        model.renderSettings.softness = 0.95
        model.renderSettings.apply(.rayTraced)
        for tab in [RenderPanel.Tab.simple, .advanced] {
        let content = RenderPanel(model: model, tab: tab)
            .padding(30)
            .background(Color(white: 0.16))
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: content)
        host.appearance = NSAppearance(named: .darkAqua)
        let size = host.fittingSize
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir + "/panel-\(tab.rawValue.lowercased()).png"))
        withExtendedLifetime(window) {}
        }
    }

    /// Only for looking at: the Export Image dialog (without a preview: that is made when it is shown in a window).
    @Test func theExportImageDialogAsAPicture() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] else { return }
        let model = DocumentModel(document: CADDocument())
        for render in [false, true] {
            model.renderView = render
            let host = NSHostingView(rootView: ExportImageDialog(model: model).background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir + "/export-dialog-\(render ? "render" : "plain").png"))
            withExtendedLifetime(window) {}
        }
    }

    /// Only for looking at: the Appearance panel with its material row.
    @Test func theAppearancePanelAsAPicture() async throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] else { return }
        let model = try await loaded()
        model.selectBody("a")
        model.setBodyMaterial(.wood, of: ["a"])
        let top = try topFace(of: model, "a")
        for faces in [false, true] {
        if faces {
            model.setFaceMaterial(.metal, of: [top.ref])
            model.selection = [PickID(body: model.meshes.firstIndex { $0.id == "a" }!, face: top.index)]
        }
        for scheme in [(ColorScheme.light, NSAppearance.Name.aqua), (.dark, .darkAqua)] {
            let content = AppearancePanel(model: model)
                .frame(width: 300, height: 640)
                .padding(30)
                .background(Color(white: scheme.0 == .dark ? 0.16 : 0.9))
                .environment(\.colorScheme, scheme.0)
            let host = NSHostingView(rootView: content)
            host.appearance = NSAppearance(named: scheme.1)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme.1)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir + "/appearance-\(faces ? "faces-" : "")\(scheme.0 == .dark ? "dark" : "light").png"))
            withExtendedLifetime(window) {}
        }
        }
    }

    @Test func theRenderViewHidesTheBrowserAndInspectorAndBringsThemBack() async throws {
        let model = try await loaded()
        model.setRenderView(true)
        #expect(!model.showSidebar && !model.showInspector && !model.showTimeline, "the timeline goes too, by default")
        model.showInspector = true  // the user brings one back
        model.setRenderView(true)   // asking again changes nothing
        #expect(model.showInspector)
        model.setRenderView(false)
        #expect(model.showSidebar && model.showInspector && model.showTimeline, "what the render view hid is back when it goes off")
        model.showSidebar = false   // closed by the user before
        model.setRenderView(true)
        model.setRenderView(false)
        #expect(!model.showSidebar, "a panel the user had closed stays closed")
    }

    @Test func aMaterialIsKeptWithAColourThatSuitsIt() async throws {
        let model = try await loaded()
        #expect(model.displayColor(of: "a") == nil)
        model.setBodyMaterial(.wood, of: ["a"])
        #expect(model.displayMaterial(of: "a") == .wood)
        #expect(model.displayColor(of: "a") == BodyColor(hex: "#B5834F"))
        #expect(model.displayMaterial(of: "c") == nil)
        model.setBodyColor(BodyColor(hex: "#112233"), of: ["c"])
        model.setBodyMaterial(.metal, of: ["c"])
        #expect(model.displayColor(of: "c") == BodyColor(hex: "#112233"), "a colour of its own is kept")
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(model.document))
        #expect(back.bodyMaterials == ["a": .wood, "c": .metal])
        model.setBodyMaterial(nil, of: ["c"])
        #expect(model.displayMaterial(of: "c") == nil)
        #expect(!model.isRegenerating, "a material rebuilds nothing")
    }

    @Test func aMaterialIsOneUndoStep() async throws {
        let model = try await loaded()
        let undo = UndoManager()
        model.undoManager = undo
        model.setBodyMaterial(.glass, of: ["a", "c"])
        #expect(model.displayMaterial(of: "a") == .glass && model.displayMaterial(of: "c") == .glass)
        undo.undo()
        #expect(model.displayMaterial(of: "a") == nil && model.displayMaterial(of: "c") == nil)
        #expect(model.displayColor(of: "a") == nil, "the colour that came with it goes too")
    }

    /// Metal, glass, wood and a plain box side by side, each in a colour of its own: looked at as a picture, and checked
    /// for the one thing each must be (metal not flat, glass see-through, wood grained).
    @Test func theMaterialsAsPictures() async throws {
        var d = CADDocument()
        let names = ["plain", "metal", "glass", "wood", "round"]
        d.features = names.enumerated().map { i, n in
            i == 4 ? Feature(id: n, name: n, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "\(i * 70 + 25) mm", v: "25 mm", height: "40", diameter: "40")))
                   : Feature(id: n, name: n, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(i * 70) mm", width: "50 mm", length: "50 mm", height: "40 mm")))
        }
        let model = DocumentModel(document: d)
        try await settle(model)
        let tan = SIMD4<Float>(0.71, 0.51, 0.31, 1)
        let colors: [SIMD4<Float>?] = [SIMD4(0.75, 0.78, 0.82, 1), SIMD4(0.79, 0.8, 0.82, 1), SIMD4(0.75, 0.87, 0.92, 1), tan, SIMD4(0.79, 0.8, 0.82, 1)]
        var settings = RenderSettings.quiet
        settings.reflection = 0
        let plainOnly = try await render(model, name: "materials-off", settings: settings, yaw: -.pi / 5, pitch: 0.5, orthographic: false,
                                         distance: 560, materials: [0, 0, 0, 0, 0], colors: colors, target: SIMD3(150, 25, 15))
        let made = try await render(model, name: "materials", settings: settings, yaw: -.pi / 5, pitch: 0.5, orthographic: false,
                                    distance: 560, materials: [0, 1, 2, 3, 1], colors: colors, target: SIMD3(150, 25, 15))
        func spread(_ shot: (Picture, Renderer, ViewportMTKView), body: Int) -> Float {
            let c = shot.0, r = shot.1, v = shot.2
            let x0 = Float(body * 70)
            var lo = Float.greatestFiniteMagnitude, hi: Float = 0
            // Along the top face of the box.
            for i in 0..<12 {
                let p = SIMD3<Float>(x0 + 5 + Float(i) * 3.5, 25, 40)
                let q = pixel(of: p, c, r, v)
                let l = c.color(q.x, q.y)
                let lum = 0.3 * l.x + 0.59 * l.y + 0.11 * l.z
                lo = min(lo, lum); hi = max(hi, lum)
            }
            return hi - lo
        }
        #expect(spread(made, body: 3) > spread(plainOnly, body: 3) + 0.02, "wood has grain over its top")
        // Glass lets the floor show: a point on the glass box's face is not the colour of the opaque one.
        let g = SIMD3<Float>(2 * 70 + 25, 0, 20)
        let a = pixel(of: g, plainOnly.0, plainOnly.1, plainOnly.2), b = pixel(of: g, made.0, made.1, made.2)
        let opaque = plainOnly.0.color(a.x, a.y), glass = made.0.color(b.x, b.y)
        #expect(simd_length(opaque - glass) > 0.05, "glass is not painted like a plain body")
        let m = pixel(of: SIMD3(70 + 25, 0, 20), made.0, made.1, made.2)
        let mp = pixel(of: SIMD3(70 + 25, 0, 20), plainOnly.0, plainOnly.1, plainOnly.2)
        #expect(simd_length(made.0.color(m.x, m.y) - plainOnly.0.color(mp.x, mp.y)) > 0.05, "metal is not painted like a plain body")
    }

    /// Only for looking at: glass boxes and a glass cylinder in front of a dark box and a wooden one.
    @Test func theGlassAsAPicture() async throws {
        guard ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] != nil else { return }
        var d = CADDocument()
        d.features = [
            Feature(id: "back", name: "back", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "0 mm", width: "40 mm", length: "120 mm", height: "50 mm"))),
            Feature(id: "wood", name: "wood", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "100 mm", width: "40 mm", length: "40 mm", height: "30 mm"))),
            Feature(id: "slab", name: "slab", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "20 mm", v: "-40 mm", width: "90 mm", length: "20 mm", height: "60 mm"))),
            Feature(id: "cyl", name: "cyl", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "70 mm", v: "50 mm", height: "45", diameter: "50"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        let colors: [SIMD4<Float>?] = [SIMD4(0.15, 0.17, 0.2, 1), SIMD4(0.71, 0.51, 0.31, 1), SIMD4(0.75, 0.87, 0.92, 1), SIMD4(0.75, 0.87, 0.92, 1)]
        var settings = RenderSettings.quiet
        settings.showEdges = true
        _ = try await render(model, name: "glass", settings: settings, yaw: -.pi / 5, pitch: 0.45, orthographic: false,
                             distance: 330, materials: [0, 3, 2, 2], colors: colors, target: SIMD3(60, 30, 20))
        settings.apply(.dramatic)
        settings.floor = .charcoal
        _ = try await render(model, name: "glass-dark", settings: settings, yaw: -.pi / 4, pitch: 0.35, orthographic: false,
                             distance: 330, materials: [0, 3, 2, 2], colors: colors, target: SIMD3(60, 30, 20))
    }

    /// Only for timing (RENDER_TIMING=1): GPU time per frame of the render view, by material, on the threaded manifold example.
    @Test func timeTheMaterials() async throws {
        guard ProcessInfo.processInfo.environment["RENDER_TIMING"] != nil else { return }
        let model = DocumentModel(document: .manifoldDemo())
        try await settle(model)
        let count = model.visibleMeshes.count
        let triangles = model.visibleMeshes.reduce(into: 0) { $0 += $1.mesh.indices.count / 3 }
        print("TIMING bodies \(count), triangles \(triangles)")
        let bounds = try #require(model.sceneBounds)
        let middle = (bounds.min + bounds.max) * 0.5
        let size = simd_length(bounds.max - bounds.min)
        for (label, blur) in [("default look", 0.25), ("no blur", 0.0)] {
            var settings = RenderSettings()
            settings.reflectionBlur = blur
            for (name, kind) in [("plain", UInt32(0)), ("metal", 1), ("glass", 2), ("wood", 3)] {
                let (_, renderer, view) = try await render(model, name: "timing", settings: settings, yaw: -.pi / 5, pitch: 0.5,
                                                           orthographic: false, distance: size * 2, materials: Array(repeating: kind, count: count),
                                                           colors: Array(repeating: SIMD4(0.7, 0.5, 0.3, 1), count: count), target: middle)
                var times: [Double] = []
                for _ in 0..<15 {
                    view.draw(view.bounds)
                    try await Task.sleep(for: .milliseconds(150))
                    times.append(renderer.lastGPUSeconds * 1000)
                }
                times.sort()
                print("TIMING \(label) \(name): median \(String(format: "%.1f", times[times.count / 2])) ms, worst \(String(format: "%.1f", times.last!)) ms")
            }
        }
    }

    /// Only for timing (RENDER_TIMING=1): selecting a body while the Appearance panel is open.
    @Test func timeSelectingWithTheAppearancePanel() async throws {
        guard ProcessInfo.processInfo.environment["RENDER_TIMING"] != nil else { return }
        let model = DocumentModel(document: .manifoldDemo())
        try await settle(model)
        model.showAppearance = true
        let host = NSHostingView(rootView: AppearancePanel(model: model).environment(\.colorScheme, .light))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let ids = model.bodies.map(\.id)
        var times: [Double] = []
        for i in 0..<20 {
            let t = Date()
            model.selectBody(ids[i % ids.count])
            try await Task.sleep(for: .milliseconds(1))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            times.append(Date().timeIntervalSince(t) * 1000)
        }
        print("TIMING select with panel (\(ids.count) bodies): \(times.map { String(format: "%.0f", $0) }.joined(separator: " ")) ms")
        withExtendedLifetime(window) {}
    }

    @Test func theTimelineMenusAreNotWorkedOutWhenTheBarIsDrawn() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "base", name: "Box", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10", length: "10", height: "10")))]
        for i in 0..<30 {
            d.features.append(Feature(id: "f\(i)", name: "Fillet\(i)", .fillet(EdgeFeature(edges: [EdgeRef(body: "base", edge: "e\(i)")], size: "1 mm"))))
        }
        let model = DocumentModel(document: d)
        try await settle(model)
        let host = NSHostingView(rootView: TimelineBar(model: model).frame(width: 1200))
        host.frame = NSRect(x: 0, y: 0, width: 1200, height: 60)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        for i in 0..<5 {
            model.selection = []
            model.selectedFeature = "f\(i)"
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
        }
        #expect(model.reorderChecksMade == 0, "drawing the bar worked out \(model.reorderChecksMade) menu checks")
        withExtendedLifetime(window) {}
    }

    @Test func thePresetsSetTheLight() {
        var s = RenderSettings()
        s.apply(.dramatic)
        #expect(s.brightness > RenderSettings().brightness && s.ambient < RenderSettings().ambient)
        s.apply(RenderSettings.Preset.studio)
        #expect(s == RenderSettings())
    }

    /// Only for looking at: a harsh low light on a dark floor, in perspective, as a picture.
    @Test func dramaticLightOnADarkFloor() async throws {
        let model = try await loaded()
        var settings = RenderSettings.quiet
        settings.apply(.dramatic)
        settings.floor = .charcoal
        _ = try await render(model, name: "dramatic", settings: settings, yaw: -.pi / 4, pitch: 0.4, orthographic: false)
        settings.apply(.soft)
        settings.floor = .sand
        settings.showEdges = true
        _ = try await render(model, name: "soft", settings: settings, yaw: -.pi / 3, pitch: 0.9)
    }

    // MARK: quality

    @Test func thePresetsAsPictures() async throws {
        let model = try await loaded()
        for quality in RenderSettings.Quality.allCases {
            var settings = RenderSettings()
            settings.apply(quality)
            settings.noise = 0
            let (picture, _, _) = try await render(model, name: "quality-\(quality.rawValue)", settings: settings, orthographic: false, distance: 220,
                                                   materials: [0, 1], colors: [SIMD4(0.8, 0.45, 0.3, 1), nil])
            #expect(picture.width > 0)
        }
    }

    /// A hollow box sunk below the ground has the floor at its bottom: the picture is the one of the same box standing on the ground,
    /// not one with the floor drawn over the box's sunken inside.
    @Test func aPartBelowTheGroundStandsOnAFloorAtItsBottom() async throws {
        func box(sunk: Double) async throws -> DocumentModel {
            var d = CADDocument()
            d.features = [
                Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "25 mm"))),
                Feature(id: "sh", name: "Shell1", .shell(ShellFeature(body: "a", faces: [FaceRef(body: "a", face: "a.top")], thickness: "2 mm"))),
            ]
            if sunk != 0 { d.features.append(Feature(id: "m", name: "Move1", .move(MoveFeature(bodies: ["a"], dz: "\(-sunk) mm")))) }
            let model = DocumentModel(document: d)
            try await settle(model)
            return model
        }
        var settings = RenderSettings.fresh
        settings.noise = 0
        settings.reflection = 1
        settings.reflectionBlur = 0.65
        let (standing, _, _) = try await render(try await box(sunk: 0), name: "box-standing", settings: settings, yaw: -.pi / 4, pitch: 0.6,
                                                orthographic: false, distance: 150, target: SIMD3(30, 20, 13))
        let (sunk, _, _) = try await render(try await box(sunk: 8), name: "box-sunk", settings: settings, yaw: -.pi / 4, pitch: 0.6,
                                            orthographic: false, distance: 150, target: SIMD3(30, 20, 5))
        try #require(standing.bgra.count == sunk.bgra.count)
        var total = 0
        for i in 0..<standing.bgra.count { total += abs(Int(standing.bgra[i]) - Int(sunk.bgra[i])) }
        let mean = Float(total) / Float(standing.bgra.count) / 255
        #expect(mean < 0.004, "the sunken box looks different from the standing one (mean difference \(mean))")
    }

    @Test func theQualityPresetsAreRecognisedAndLeaveTheLightAlone() {
        var s = RenderSettings()
        #expect(s.matchingQuality == .fast)
        s.direction = 40
        s.apply(RenderSettings.Quality.studio)
        #expect(s.matchingQuality == .studio)
        #expect(s.direction == 40, "a quality preset does not move the light")
        #expect(s.physicalLight && s.occlusion > 0.5 && s.refraction)
        #expect(s.depthOfField == 0, "no quality preset turns the depth blur on")
        s.bloom = 0.9
        #expect(s.matchingQuality == nil, "one advanced change leaves the preset for Custom")
        s.apply(RenderSettings.Quality.studio)
        #expect(s.matchingQuality == .studio)
        #expect(RenderSettings.fresh.matchingQuality == .studio)
    }

    @Test func theQualitiesAreFastStudioAndRayTracedAndTheOldNamesStillWork() {
        #expect(RenderSettings.Quality.allCases.map(\.title) == ["Fast", "Studio", "Ray Traced"])
        #expect(RenderSettings.Quality(named: "simple") == .fast)
        #expect(RenderSettings.Quality(named: "realistic") == .studio)
        #expect(RenderSettings.Quality(named: "photo") == .studio, "Photo is folded into Studio")
        #expect(RenderSettings.Quality(named: "rayTraced") == .rayTraced)
        #expect(RenderSettings.Quality(named: "nonsense") == nil)
    }

    /// A thin thing under a wide, soft light (a cable, a pole): the search for what blocks the light, spread over the whole
    /// width the light could blur to, found the thin thing at some pixels and missed it at their neighbours, and its shadow
    /// came out as a patch of speckles. The shadow must be as smooth as the floor is without it.
    @Test func aThinThingsSoftShadowIsNotSpeckled() async throws {
        // A tray-sized block, and a cable: a thin bar just above the floor, running out from the block's end.
        var d = CADDocument()
        d.features = [
            Feature(id: "a", name: "Block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "-90 mm", v: "0 mm", width: "180 mm", length: "30 mm", height: "20 mm"))),
            Feature(id: "b", name: "Cable", .primitive(PrimitiveFeature(kind: .box, plane: .yz, u: "0 mm", v: "6.5 mm", width: "5.5 mm", length: "10.5 mm", height: "50 mm"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        let bounds = try #require(model.sceneBounds)
        func ripple(shadows: Bool) async throws -> Float {
            // The Lighting panel as it was when the speckles showed: a wide key light from the side, soft shadows at their softest.
            let saved = ##"{"finish":0.5,"occlusion":0.6,"ambient":0.187,"showMeter":false,"vignette":0.2,"keyLightSoftness":0.97,"version":3,"refraction":true,"bloom":0,"softbox":0.35,"direction":-100,"depthOfField":0,"shadows":true,"environment":"softboxStudio","contactShadows":0.6,"exposure":0,"height":50,"customFloor":"#9EBD9E","softness":1,"printedLook":false,"keyLight":true,"physicalLight":true,"brightness":1.489,"environmentIntensity":0.734,"occlusionRadius":0.5,"rayTraced":false,"reflection":0.204,"noise":0.1,"keyLightStrength":0.308,"exportQuality":"high","showEdges":false,"floor":"white","reflectionBlur":0,"environmentRotation":144.9}"##
            var settings = try JSONDecoder().decode(RenderSettings.self, from: Data(saved.utf8))
            settings.contactShadows = shadows ? 0.6 : 0
            settings.noise = 0
            settings.vignette = 0
            settings.shadows = shadows
            let (picture, _, _) = try await render(
                model, name: "thin-shadow-\(shadows)", settings: settings, grid: false, size: NSSize(width: 400, height: 300),
                yaw: -.pi / 4, pitch: 0.75, orthographic: false, distance: 110, target: SIMD3(bounds.max.x - 20, 0, 0), sketches: false)
            // The floor in front of the cable, where its shadow falls.
            let x0 = picture.width * 5 / 16, x1 = picture.width * 13 / 20, y0 = picture.height * 11 / 20, y1 = picture.height * 43 / 60
            var floor = Picture(width: x1 - x0, height: y1 - y0, bgra: [])
            for y in y0..<y1 { floor.bgra += picture.bgra[((y * picture.width + x0) * 4)..<((y * picture.width + x1) * 4)] }
            return RenderLab.ripple(floor)
        }
        let without = try await ripple(shadows: false), with = try await ripple(shadows: true)
        // Speckled it rippled ten times as much as the bare floor (0.0123 against 0.0012); smooth, with the fine grain a soft
        // shadow's edge keeps, under four times.
        #expect(with < without * 5, "ripple with the shadow \(with), without \(without)")
    }

    @Test func rayTracedIsAPresetOfItsOwnWithStudiosSettingsButNoGlow() throws {
        var studio = RenderSettings(), traced = RenderSettings()
        studio.apply(RenderSettings.Quality.studio)
        traced.apply(.rayTraced)
        #expect(traced.rayTraced && !studio.rayTraced)
        #expect(traced.matchingQuality == .rayTraced && studio.matchingQuality == .studio, "picking one does not mark the other")
        var same = traced
        same.rayTraced = false
        #expect(same.bloom == 0 && studio.bloom > 0, "no glow over a traced picture")
        same.bloom = studio.bloom
        #expect(same == studio, "the same settings as Studio, apart from the ray tracing and the glow")
        let back = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(traced))
        #expect(back.matchingQuality == .rayTraced, "kept between launches")
        traced.apply(.fast)
        #expect(!traced.rayTraced, "another quality turns it off")
    }

    @Test func settingsSavedAtTheOldPhotoQualityLoadAsStudio() throws {
        let photo = #"{"physicalLight":true,"exposure":0,"finish":0.6,"softbox":0.5,"occlusion":0.85,"occlusionRadius":0.6,"contactShadows":0.8,"bloom":0.35,"vignette":0.3,"refraction":true,"exportQuality":"maximum","floor":"sand"}"#
        let s = try JSONDecoder().decode(RenderSettings.self, from: Data(photo.utf8))
        #expect(s.matchingQuality == .studio)
        #expect(s.floor == .sand, "the rest is kept")
    }

    @Test func settingsFromBeforeTheQualityPresetsLoadAsSimple() throws {
        let old = #"{"floor":"sand","brightness":0.9,"noise":0.2}"#
        let s = try JSONDecoder().decode(RenderSettings.self, from: Data(old.utf8))
        #expect(s.matchingQuality == .fast)
        #expect(s.floor == .sand && s.environment == RenderSettings().environment && s.exportQuality == .standard)
        let again = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(RenderSettings.fresh))
        #expect(again == RenderSettings.fresh)
    }

    @Test func theUniformsOfTheSimpleLookAreTheOldOnes() {
        // The Studio room is the one the shader always had, so Simple looks as it did.
        let u = Uniforms(viewProj: matrix_identity_float4x4, eye: .zero, viewport: .zero, hovered: 0, selectedCount: 0,
                         faceColor: .zero, faceHoverColor: .zero, faceSelectedColor: .zero, regionColor: .zero)
        let room = RenderSettings.Environment.studio.colors
        #expect(SIMD3(u.envZenith.x, u.envZenith.y, u.envZenith.z) == room.zenith && u.envZenith.w == room.strips)
        #expect(SIMD3(u.envSky.x, u.envSky.y, u.envSky.z) == room.skyHorizon && u.envSky.w == room.key)
        #expect(SIMD3(u.envGroundA.x, u.envGroundA.y, u.envGroundA.z) == room.groundHorizon)
        #expect(SIMD3(u.envGroundB.x, u.envGroundB.y, u.envGroundB.z) == room.groundDown)
        #expect(u.look1.x == 0, "physical light is off")
    }

    @Test func thePhysicalFloorIsTheColourTheSettingsWorkOut() async throws {
        let model = try await loaded()
        var settings = RenderSettings.quiet
        settings.apply(RenderSettings.Quality.studio)
        settings.environment = .studio  // the drawn room, whose floor RenderSettings works out (a photographed one lights it itself)
        settings.vignette = 0
        settings.bloom = 0
        settings.occlusion = 0
        settings.contactShadows = 0
        let (picture, renderer, view) = try await render(model, name: "physical-floor", settings: settings)
        let a = pixel(of: SIMD3(-10, 80, 0), picture, renderer, view)
        let floor = picture.color(a.x, a.y)
        #expect(abs(floor.x - settings.floorColor.x) < 0.04, "the floor: \(floor) vs \(settings.floorColor)")
        #expect(settings.floorColor.x < 1, "the filmic curve keeps a white floor from clipping: \(settings.floorColor)")
    }

    @Test func thePrintedLookIsKeptAndIsNotPartOfTheQuality() throws {
        var s = RenderSettings.fresh
        s.printedLook = true
        let back = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(s))
        #expect(back.printedLook, "kept between launches")
        let old = try JSONDecoder().decode(RenderSettings.self, from: Data(#"{"floor":"sand"}"#.utf8))
        #expect(!old.printedLook, "off in settings kept by an older version")
        #expect(s.matchingQuality == .studio, "turning it on does not leave the quality preset")
    }

    /// Light minus the average of its neighbours, up and down a column of pixels: how strong the finest bands across it are.
    private func banding(_ picture: Picture, x: Int, ys: ClosedRange<Int>) -> Float {
        func luma(_ y: Int) -> Float { let c = picture.color(x, y); return 0.3 * c.x + 0.59 * c.y + 0.11 * c.z }
        var strongest: Float = 0
        for y in ys {
            let around = (1...6).reduce(Float(0)) { $0 + luma(y - $1) + luma(y + $1) } / 12
            strongest = max(strongest, abs(luma(y) - around))
        }
        return strongest
    }

    @Test func thePrintedLookKeepsTheRealisticRenderAndShowsLayerLines() async throws {
        let model = try await loaded()
        var settings = RenderSettings.quiet
        settings.apply(RenderSettings.Quality.studio)
        settings.vignette = 0; settings.bloom = 0; settings.occlusion = 0; settings.contactShadows = 0
        settings.environment = .studio  // the drawn room, whose floor RenderSettings works out
        var printed = settings
        printed.printedLook = true
        // The floor and backdrop are the Render view's, not the design view's background.
        let (whole, renderer, view) = try await render(model, name: "printed-whole", settings: printed, grid: false)
        let a = pixel(of: SIMD3(-10, 80, 0), whole, renderer, view)
        #expect(abs(whole.color(a.x, a.y).x - printed.floorColor.x) < 0.04, "the floor: \(whole.color(a.x, a.y)) vs \(printed.floorColor)")
        // Close to the box's front wall (y = 0, which faces the camera): a plain render is smooth there, a printed one has layer
        // lines, light and dark bands a layer apart.
        let close = SIMD3<Float>(30, 0, 15)
        let (plain, r1, v1) = try await render(model, name: "printed-close-off", settings: settings, grid: false, distance: 30, target: close)
        let (lined, r2, v2) = try await render(model, name: "printed-close-on", settings: printed, grid: false, distance: 30, target: close)
        let p1 = pixel(of: close, plain, r1, v1), p2 = pixel(of: close, lined, r2, v2)
        let smooth = banding(plain, x: p1.x, ys: p1.y - 40...p1.y + 40)
        let bands = banding(lined, x: p2.x, ys: p2.y - 40...p2.y + 40)
        #expect(smooth < 0.01, "a plain wall is smooth: \(smooth)")
        #expect(bands > 0.03, "a printed wall shows its layers: \(bands)")
    }

    /// Hue (degrees) and saturation (0 to 1) of a colour.
    private func hueSaturation(_ c: SIMD3<Float>) -> (hue: Float, saturation: Float) {
        let hi = max(c.x, c.y, c.z), lo = min(c.x, c.y, c.z), d = hi - lo
        guard d > 1e-4, hi > 0 else { return (0, 0) }
        var h: Float
        if hi == c.x { h = (c.y - c.z) / d } else if hi == c.y { h = 2 + (c.z - c.x) / d } else { h = 4 + (c.x - c.y) / d }
        h *= 60
        if h < 0 { h += 360 }
        return (h, d / hi)
    }

    /// A glossy coloured plastic keeps its colour: the room's reflection is narrow bright streaks along the printed lines, not a
    /// pale veil over the whole body.
    @Test func silkPlasticKeepsItsColourWithThePrintedLook() async throws {
        let model = try await loaded()
        var settings = RenderSettings.quiet
        settings.apply(RenderSettings.Quality.studio)
        settings.vignette = 0; settings.bloom = 0
        settings.printedLook = true
        let gold = SIMD4<Float>(0.957, 0.663, 0.145, 1)  // #F4A925, Bambu PLA Silk gold
        let (picture, renderer, view) = try await render(model, name: "silk-gold", settings: settings, grid: false,
                                                         materials: [4, 4], colors: [gold, gold], roughness: [0.12, 0.12])
        // The box (60 × 40 × 30 mm round the origin): its top and the two walls that face the camera.
        var spots: [SIMD3<Float>] = []
        for i in 0..<10 { for j in 0..<6 {
            let u = Float(i) / 9, v = Float(j) / 5
            spots.append(SIMD3(-25 + 50 * u, -15 + 30 * v, 30))
            spots.append(SIMD3(-25 + 50 * u, -20, 3 + 24 * v))
            spots.append(SIMD3(30, -15 + 30 * u, 3 + 24 * v))
        } }
        let mean = spots.reduce(SIMD3<Float>(repeating: 0)) { sum, p in
            let q = pixel(of: p, picture, renderer, view)
            return sum + picture.color(q.x, q.y)
        } / Float(spots.count)
        let (hue, saturation) = hueSaturation(mean)
        let base = hueSaturation(SIMD3(gold.x, gold.y, gold.z))
        #expect(abs(hue - base.hue) < 12, "the body's hue \(hue) is the gold's \(base.hue) (mean colour \(mean))")
        // A matte body of this gold comes out at about 0.72 here (the tone curve and the room's light take some), the washed-out
        // silk was 0.52.
        #expect(saturation > 0.6, "the body stays clearly gold, not cream (the gold's own is \(base.saturation)): saturation \(saturation) (mean colour \(mean))")
    }

    /// How much the brightness changes along a run of points, as the picture shows them: its variance about the straight line
    /// that fits it best, so a slow change of shading across the face does not count, only stripes.
    private func variance(_ points: [SIMD3<Float>], _ picture: Picture, _ renderer: Renderer, _ view: ViewportMTKView) -> Float {
        let values = points.map { p -> Float in
            let q = pixel(of: p, picture, renderer, view)
            let c = picture.color(q.x, q.y)
            return 0.3 * c.x + 0.59 * c.y + 0.11 * c.z
        }
        let n = Float(values.count)
        let xs = values.indices.map { Float($0) }
        let mx = xs.reduce(0, +) / n, my = values.reduce(0, +) / n
        let sxy = zip(xs, values).reduce(Float(0)) { $0 + ($1.0 - mx) * ($1.1 - my) }
        let sxx = xs.reduce(Float(0)) { $0 + ($1 - mx) * ($1 - mx) }
        let slope = sxy / sxx
        return zip(xs, values).reduce(Float(0)) { sum, xv in
            let r = xv.1 - (my + slope * (xv.0 - mx))
            return sum + r * r
        } / n
    }

    /// Bambu Studio's monotonic top is parallel lines one way: along them the brightness hardly changes, across them it goes
    /// light and dark. On a flat top that holds; and on a surface that is nearly flat but curved (here a sphere, 20° off flat)
    /// the layer lines show, not the layer lines and the top's diagonal lines over each other in a crosshatch.
    @Test func aMonotonicTopIsLinesOneWayAndNearlyFlatCurvesDoNotCrosshatch() async throws {
        let boxes = try await loaded()
        var d = CADDocument()
        d.features = [Feature(id: "s", name: "Sphere1", .primitive(PrimitiveFeature(kind: .sphere, plane: .xy, diameter: "80")))]
        let ball = DocumentModel(document: d)
        try await settle(ball)
        var settings = RenderSettings.quiet
        settings.apply(RenderSettings.Quality.studio)
        settings.vignette = 0; settings.bloom = 0; settings.occlusion = 0; settings.contactShadows = 0; settings.shadows = false
        settings.printedLook = true
        let matte = SIMD4<Float>(0.6, 0.6, 0.62, 1)
        /// The variance along the lines over the variance across them, over runs of 3 mm each way from `p`: `along(offset, s)` is
        /// the point `s` mm along a line that lies `offset` mm across from `p`, `across(s)` the point `s` mm across the lines.
        /// A run right on the edge of a groove would flip between groove and line as the pixels round, so the runs along are
        /// taken at a few offsets a fraction of a line apart, and the steadiest counts.
        func ratio(_ model: DocumentModel, at p: SIMD3<Float>, name: String, along: (Float, Float) -> SIMD3<Float>,
                   across: (Float) -> SIMD3<Float>) async throws -> Float {
            let (picture, renderer, view) = try await render(model, name: name, settings: settings, grid: false, distance: 25,
                                                             materials: [4, 4], colors: [matte, matte], roughness: [0.85, 0.85], target: p)
            let steps = (-60...60).map { Float($0) * 0.05 }
            let a = [Float(0.05), 0.15, 0.25, 0.35].map { offset in
                variance(steps.map { along(offset, $0) }, picture, renderer, view)
            }.min()!
            let b = variance(steps.map { across($0) }, picture, renderer, view)
            return a / max(b, 1e-9)
        }
        // The box's top: the lines run along (1, -1).
        let top = SIMD3<Float>(0, 0, 30)
        let lineWay = simd_normalize(SIMD3<Float>(1, -1, 0)), crossWay = simd_normalize(SIMD3<Float>(1, 1, 0))
        let flat = try await ratio(boxes, at: top, name: "monotonic-flat", along: { top + crossWay * $0 + lineWay * $1 },
                                   across: { top + crossWay * $0 })
        #expect(flat < 0.05, "the box's top is lines one way: along / across \(flat)")
        // The sphere, at a point 20° from its top on the side that faces the camera: the layer lines run round it, level, so a
        // run along them turns round the sphere's axis, and a run across goes down the sphere.
        let bounds = try #require(ball.sceneBounds)
        let centre = (bounds.min + bounds.max) / 2, r = (bounds.max.x - bounds.min.x) / 2
        let tilt = Float(20 * Double.pi / 180), heading = -Float.pi / 3
        func onBall(_ polar: Float, _ azimuth: Float) -> SIMD3<Float> {
            centre + r * SIMD3(sin(polar) * cos(azimuth), sin(polar) * sin(azimuth), cos(polar))
        }
        let curved = try await ratio(ball, at: onBall(tilt, heading), name: "monotonic-curved",
                                     along: { onBall(tilt + $0 / r, heading + $1 / (r * sin(tilt + $0 / r))) },
                                     across: { onBall(tilt + $0 / r, heading) })
        #expect(curved < 0.05, "a nearly flat curve shows one set of lines: along / across \(curved)")
    }

    @Test func occlusionDarkensTheFloorAtTheFootOfABody() async throws {
        let model = try await loaded()
        var off = RenderSettings.quiet
        off.apply(RenderSettings.Quality.studio)
        off.vignette = 0; off.bloom = 0; off.contactShadows = 0; off.shadows = false
        var on = off
        on.occlusion = 1
        let bounds = try #require(model.sceneBounds)
        // Spots on the floor a few mm outside the part's footprint, on every side; the one that is seen darkest because of occlusion.
        let middle = (bounds.min + bounds.max) / 2
        var spots: [SIMD3<Float>] = []
        for dx in [Float(-1), 0, 1] { for dy in [Float(-1), 0, 1] where dx != 0 || dy != 0 {
            spots.append(SIMD3(dx < 0 ? bounds.min.x - 4 : dx > 0 ? bounds.max.x + 4 : middle.x, dy < 0 ? bounds.min.y - 4 : dy > 0 ? bounds.max.y + 4 : middle.y, 0))
        } }
        func floors(_ settings: RenderSettings, name: String) async throws -> [Float] {
            let (picture, renderer, view) = try await render(model, name: name, settings: settings, orthographic: false)
            return spots.map { let q = pixel(of: $0, picture, renderer, view); return picture.color(q.x, q.y).x }
        }
        let without = try await floors(off, name: "occlusion-off")
        let with = try await floors(on, name: "occlusion-on")
        let darkening = zip(without, with).map { $0 - $1 }
        #expect(darkening.max()! > 0.03, "darker at the foot: \(darkening)")
    }

    @Test func theVignetteDarkensTheCornersAndTheGlowStaysWithinWhite() async throws {
        let model = try await loaded()
        var plain = RenderSettings.quiet
        plain.apply(RenderSettings.Quality.studio)
        plain.vignette = 0; plain.bloom = 0
        var shaded = plain
        shaded.vignette = 1
        shaded.bloom = 1
        let (a, _, _) = try await render(model, name: "vignette-off", settings: plain)
        let (b, _, _) = try await render(model, name: "vignette-on", settings: shaded)
        #expect(b.color(3, 3).x < a.color(3, 3).x - 0.05, "darker corner: \(b.color(3, 3)) vs \(a.color(3, 3))")
        let mid = (a.width / 2, a.height / 2)
        #expect(simd_distance(a.color(mid.0, mid.1), b.color(mid.0, mid.1)) < 0.25, "the middle is hardly touched")
    }

    @Test func depthBlurSoftensWhatIsOutOfFocusAndKeepsThePartSharp() async throws {
        let model = try await loaded()
        var sharp = RenderSettings.quiet
        sharp.apply(RenderSettings.Quality.studio)
        sharp.vignette = 0; sharp.bloom = 0; sharp.occlusion = 0; sharp.contactShadows = 0
        var blurred = sharp
        blurred.depthOfField = 1
        let (a, _, _) = try await render(model, name: "dof-off", settings: sharp, yaw: -.pi / 3, pitch: 0.35, orthographic: false, distance: 150)
        let (b, _, _) = try await render(model, name: "dof-on", settings: blurred, yaw: -.pi / 3, pitch: 0.35, orthographic: false, distance: 150)
        // The horizon-side floor far behind the part is blurred, so an edge there (the floor fading) is the same or softer: compare
        // the total variation of a row near the top of the picture.
        func variation(_ p: Picture, row: Int) -> Float {
            var sum: Float = 0
            for x in 1..<p.width { sum += abs(p.color(x, row).x - p.color(x - 1, row).x) }
            return sum
        }
        #expect(b.width == a.width)
        #expect(variation(b, row: 8) <= variation(a, row: 8) + 0.01)
    }

    /// Show edges drew its lines over the finished picture, so a line far behind the sharp spot stayed sharp on a blurred part.
    @Test(arguments: [false, true]) func depthBlurSoftensTheEdgesToo(rayTraced: Bool) async throws {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Bar", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "160 mm", height: "20 mm")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        let b = try #require(model.sceneBounds), middle = (b.min + b.max) / 2
        let front = SIMD3(middle.x, b.min.y, b.max.z), back = SIMD3(middle.x, b.max.y, b.max.z)
        var settings = RenderSettings.quiet
        settings.apply(rayTraced ? RenderSettings.Quality.rayTraced : .studio)
        settings.vignette = 0; settings.bloom = 0; settings.noise = 0
        /// How strongly the lines show across the front and the back edge, and how much of them there is in all.
        func lines(blur: Double) async throws -> (front: (peak: Float, sum: Float), back: (peak: Float, sum: Float)) {
            settings.depthOfField = blur
            var pictures: [Picture] = [], at: [(x: Int, y: Int)] = []
            for edges in [false, true] {
                settings.showEdges = edges
                let (picture, renderer, view) = try await render(
                    model, name: "edges-\(edges)-blur-\(blur)-traced-\(rayTraced)", settings: settings, grid: false, size: NSSize(width: 400, height: 400),
                    yaw: -.pi / 2, pitch: 0.6, orthographic: true, distance: 240, focus: front, target: middle, sketches: false,
                    traceSamples: rayTraced ? 32 : nil)
                pictures.append(picture)
                let scale = Float(picture.width) / Float(view.bounds.width)
                at = try [front, back].map { p in
                    let q = try #require(renderer.camera.project(p, viewSize: view.bounds.size))
                    return (Int(Float(q.x) * scale), Int(Float(q.y) * scale))
                }
            }
            let found = at.map { p -> (peak: Float, sum: Float) in
                // Averaged along the line, so the grain of a traced picture does not count.
                let across = (-24...24).map { dy -> Float in
                    (-30...30).reduce(Float(0)) { $0 + simd_reduce_add(pictures[0].color(p.x + $1, p.y + dy) - pictures[1].color(p.x + $1, p.y + dy)) / 183 }
                }
                return (across.map(abs).max()!, abs(across.reduce(0, +)))
            }
            return (found[0], found[1])
        }
        let sharp = try await lines(blur: 0), blurred = try await lines(blur: 1)
        #expect(sharp.back.peak > 0.1, "there is a line at the back: \(sharp)")
        #expect(blurred.front.peak > sharp.front.peak * 0.7, "where it is in focus the line stays: \(blurred) against \(sharp)")
        #expect(blurred.back.peak < sharp.back.peak * 0.5, "far from the focus it is soft: \(blurred) against \(sharp)")
        #expect(blurred.back.sum > sharp.back.sum * 0.4, "soft, not gone: \(blurred) against \(sharp)")
    }

    @Test func anExportMadeFromSeveralPicturesIsAPNGOfTheViewsSize() async throws {
        let model = try await loaded()
        var settings = RenderSettings.fresh
        settings.exportQuality = .high
        let (picture, _, view) = try await render(model, name: "export-source", settings: settings)
        nonisolated(unsafe) var result: Data?
        nonisolated(unsafe) var finished = false
        view.exportPNG(frames: 4) { data in
            result = data
            finished = true
        }
        for _ in 0..<400 where !finished { try await Task.sleep(for: .milliseconds(25)) }
        let png = try #require(result)
        let image = try #require(NSBitmapImageRep(data: png))
        #expect(image.pixelsWide == picture.width && image.pixelsHigh == picture.height)
    }


    /// Only for looking at: the materials and the glass under each quality preset.
    @Test func theQualityPresetsOnMaterialsAndGlassAsPictures() async throws {
        guard ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] != nil else { return }
        var d = CADDocument()
        let names = ["plain", "metal", "wood", "round"]
        d.features = names.enumerated().map { i, n in
            i == 3 ? Feature(id: n, name: n, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "\(i * 70 + 25) mm", v: "25 mm", height: "40", diameter: "40")))
                   : Feature(id: n, name: n, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(i * 70) mm", width: "50 mm", length: "50 mm", height: "40 mm")))
        }
        let model = DocumentModel(document: d)
        try await settle(model)
        let colors: [SIMD4<Float>?] = [SIMD4(0.75, 0.78, 0.82, 1), SIMD4(0.79, 0.8, 0.82, 1), SIMD4(0.71, 0.51, 0.31, 1), SIMD4(0.95, 0.75, 0.3, 1)]
        for quality in RenderSettings.Quality.allCases {
            var settings = RenderSettings()
            settings.apply(quality)
            settings.noise = 0
            _ = try await render(model, name: "materials-\(quality.rawValue)", settings: settings, yaw: -.pi / 5, pitch: 0.5, orthographic: false,
                                 distance: 520, materials: [0, 1, 3, 1], colors: colors, target: SIMD3(125, 25, 15))
        }

        var g = CADDocument()
        g.features = [
            Feature(id: "back", name: "back", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "0 mm", width: "40 mm", length: "120 mm", height: "50 mm"))),
            Feature(id: "wood", name: "wood", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "100 mm", width: "40 mm", length: "40 mm", height: "30 mm"))),
            Feature(id: "slab", name: "slab", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "20 mm", v: "-40 mm", width: "90 mm", length: "20 mm", height: "60 mm"))),
            Feature(id: "cyl", name: "cyl", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "70 mm", v: "50 mm", height: "45", diameter: "50"))),
        ]
        let glassModel = DocumentModel(document: g)
        try await settle(glassModel)
        let glassColors: [SIMD4<Float>?] = [SIMD4(0.15, 0.17, 0.2, 1), SIMD4(0.71, 0.51, 0.31, 1), SIMD4(0.75, 0.87, 0.92, 1), SIMD4(0.75, 0.87, 0.92, 1)]
        for quality in RenderSettings.Quality.allCases {
            var settings = RenderSettings()
            settings.apply(quality)
            settings.noise = 0
            _ = try await render(glassModel, name: "glass-\(quality.rawValue)", settings: settings, yaw: -.pi / 5, pitch: 0.45, orthographic: false,
                                 distance: 330, materials: [0, 3, 2, 2], colors: glassColors, target: SIMD3(60, 30, 20))
        }
    }


    @Test func anEmptyPartRendersInEveryQuality() async throws {
        let model = DocumentModel(document: CADDocument())
        try await settle(model)
        for quality in RenderSettings.Quality.allCases {
            var settings = RenderSettings.quiet
            settings.apply(quality)
            let (picture, _, _) = try await render(model, name: "empty-\(quality.rawValue)", settings: settings)
            #expect(picture.width > 0)
        }
    }

    /// Only for timing (RENDER_TIMING=1): GPU time per frame of each quality preset, on the box and cylinder.
    @Test func timeTheQualityPresets() async throws {
        guard ProcessInfo.processInfo.environment["RENDER_TIMING"] != nil else { return }
        let model = try await loaded()
        for quality in RenderSettings.Quality.allCases {
            var settings = RenderSettings()
            settings.apply(quality)
            let (_, renderer, view) = try await render(model, name: "timing-\(quality.rawValue)", settings: settings, orthographic: false,
                                                       materials: [0, 2])
            var times: [Double] = []
            for _ in 0..<10 {
                view.draw(view.bounds)
                try await Task.sleep(for: .milliseconds(50))
                times.append(renderer.lastGPUSeconds * 1000)
            }
            print("RENDER-TIMING \(quality.rawValue): median \(String(format: "%.2f", times.sorted()[times.count / 2])) ms (800x560 view)")
        }
    }


    @Test func plasticHasARoughnessThatTheMaterialStartsWith() async throws {
        let model = try await loaded()
        let undo = UndoManager()
        model.undoManager = undo
        // Each change is its own undo group once the run loop has turned.
        func step(_ change: () -> Void) async throws {
            change()
            try await Task.sleep(for: .milliseconds(60))
        }
        try await step { model.setBodyMaterial(.plastic, of: ["a"]) }
        #expect(model.displayMaterial(of: "a") == .plastic)
        #expect(model.displayRoughness(of: "a") == BodyMaterial.plastic.defaultRoughness)
        #expect(model.displayColor(of: "a") == BodyColor(hex: "#E6E4DE"))
        model.previewBodyRoughness(0.9, of: ["a"])
        #expect(model.displayRoughness(of: "a") == 0.9, "the slider shows at once")
        #expect(model.document.bodyRoughness["a"] == nil, "but the part has not changed yet")
        try await step { model.setBodyRoughness(0.9, of: ["a"]) }
        #expect(model.document.bodyRoughness["a"] == 0.9 && model.roughnessPreview == nil)
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(model.document))
        #expect(back.bodyRoughness == ["a": 0.9] && back.bodyMaterials == ["a": .plastic])
        undo.undo()
        #expect(model.displayRoughness(of: "a") == BodyMaterial.plastic.defaultRoughness, "setting it is one undo step")
        try await step { model.setBodyRoughness(0.1, of: ["a"]) }
        try await step { model.setBodyMaterial(.glass, of: ["a"]) }
        #expect(model.displayRoughness(of: "a") == nil && model.document.bodyRoughness["a"] == nil, "glass has none, and a new material starts afresh")
        model.setBodyMaterial(.metal, of: ["c"])
        #expect(model.displayRoughness(of: "c") == BodyMaterial.metal.defaultRoughness, "metal has one too")
        #expect(!model.isRegenerating, "a roughness rebuilds nothing")
    }

    @Test func aRoughnessCopiesWithTheBody() throws {
        let copied = CopiedBody(name: "x", color: nil, material: .plastic, roughness: 0.7, step: Data())
        let back = try JSONDecoder().decode(CopiedBody.self, from: JSONEncoder().encode(copied))
        #expect(back.roughness == 0.7 && back.material == .plastic)
    }

    /// Only for looking at: plastic from glossy to matte under each quality, next to a plain body.
    @Test func plasticFromGlossyToMatteAsPictures() async throws {
        guard ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] != nil else { return }
        var d = CADDocument()
        d.features = (0..<5).map { i in
            Feature(id: "p\(i)", name: "p\(i)", .primitive(PrimitiveFeature(kind: i == 4 ? .box : .cylinder, plane: .xy, u: "\(i * 60) mm", v: "0 mm",
                                                                               width: "40 mm", length: "40 mm", height: "40", diameter: "40")))
        }
        let model = DocumentModel(document: d)
        try await settle(model)
        let red = SIMD4<Float>(0.8, 0.12, 0.1, 1)
        for quality in [RenderSettings.Quality.fast, .studio] {
            var settings = RenderSettings()
            settings.apply(quality)
            settings.noise = 0
            _ = try await render(model, name: "plastic-\(quality.rawValue)", settings: settings, yaw: -.pi / 6, pitch: 0.4, orthographic: false,
                                 distance: 460, materials: [4, 4, 4, 4, 0], colors: Array(repeating: red, count: 5),
                                 roughness: [0, 0.25, 0.55, 1, -1], target: SIMD3(120, 0, 15))
        }
    }

    @Test func aClickRayFindsWhereToFocus() async throws {
        let model = try await loaded()
        // Straight down onto the box's top (the box is 30 mm high), and past everything onto the floor.
        let top = try #require(model.focusPoint(origin: SIMD3(0, 0, 200), direction: SIMD3(0, 0, -1)))
        #expect(abs(top.z - 30) < 0.01, "the part first: \(top)")
        let floor = try #require(model.focusPoint(origin: SIMD3(-200, -200, 100), direction: simd_normalize(SIMD3(1, 1, -1))))
        #expect(abs(floor.z) < 1e-6, "else the floor: \(floor)")
        #expect(model.focusPoint(origin: SIMD3(0, 0, 200), direction: SIMD3(0, 0, 1)) == nil, "a ray into the sky finds nothing")
    }

    @Test func pickingTheFocusSwitchesTheBlurOnAndAutoGoesBack() async throws {
        let model = try await loaded()
        model.renderSettings.depthOfField = 0
        model.togglePickingRenderFocus()
        #expect(model.pickingRenderFocus)
        model.setRenderFocus(SIMD3(1, 2, 3))
        #expect(!model.pickingRenderFocus && model.renderFocusPoint == SIMD3(1, 2, 3))
        #expect(model.renderSettings.depthOfField > 0, "choosing the sharp spot turns the blur on")
        model.setRenderFocus(nil)
        #expect(model.renderFocusPoint == nil)
    }

    @Test func theFocusPointMovesTheSharpDistance() async throws {
        let model = try await loaded()
        var settings = RenderSettings.quiet
        settings.apply(RenderSettings.Quality.studio)
        settings.vignette = 0; settings.bloom = 0; settings.occlusion = 0; settings.contactShadows = 0
        settings.depthOfField = 1
        // Focus on the floor at the middle of the view, then on the floor far away: the box's edge is sharp in the first, blurred in the second.
        // The steepest change across one point of the view, whatever the screen's scale: on a 2× screen an edge spreads over
        // a few pixels, and the step between two pixels came out the same small amount sharp or blurred.
        func edge(_ p: Picture, at q: (x: Int, y: Int), scale: Int) -> Float {
            var steepest: Float = 0
            for x in (q.x - 14 * scale)..<(q.x + 14 * scale) {
                steepest = max(steepest, abs(p.color(x + scale, q.y).x - p.color(x, q.y).x))
            }
            return steepest
        }
        let spots: [SIMD3<Float>] = [SIMD3(45, 20, 0), SIMD3(400, 400, 0)]
        var seen: [Float] = []
        for focus in spots {
            let (picture, renderer, view) = try await render(model, name: "focus-\(Int(focus.x))", settings: settings, yaw: -.pi / 3, pitch: 0.35,
                                                              orthographic: false, distance: 150, focus: focus)
            let scale = max(Int((CGFloat(picture.width) / view.bounds.width).rounded()), 1)
            seen.append(edge(picture, at: pixel(of: SIMD3(30, -20, 15), picture, renderer, view), scale: scale))
        }
        #expect(seen[0] > seen[1] * 1.3, "the box's edge is sharper when the focus is near it: \(seen)")
    }


    @Test func aSelectedBodyShowsNoOutlineInTheRenderViewUnlessEdgesAreOn() async throws {
        let model = try await loaded()
        var settings = RenderSettings.quiet
        let whole = [PickID(wholeBody: 0).raw]
        /// The pixels across the box's vertical front corner (a few either side), and the two faces that meet there.
        func acrossTheBoxEdge(_ settings: RenderSettings, name: String) async throws -> (edge: [SIMD3<Float>], faces: [SIMD3<Float>]) {
            let (p, renderer, view) = try await render(model, name: name, settings: settings, selected: whole)
            let q = pixel(of: SIMD3(30, -20, 15), p, renderer, view)
            return ((q.x - 3...q.x + 3).map { p.color($0, q.y) }, [p.color(q.x - 14, q.y), p.color(q.x + 14, q.y)])
        }
        settings.showEdges = false
        let without = try await acrossTheBoxEdge(settings, name: "outline-selected")
        settings.showEdges = true
        let with = try await acrossTheBoxEdge(settings, name: "outline-edges-on")
        // The selected body is tinted either way. The outline is a line lighter than both faces it separates (the
        // selection's own blue), so look for the brightest blue along the corner, not for a dark line.
        let facesBlue = without.faces.map(\.z).max()!
        #expect(without.edge.map(\.z).max()! <= facesBlue + 0.03, "without Show edges the corner is only the two faces meeting")
        #expect(with.edge.map(\.z).max()! > facesBlue + 0.1, "with Show edges on the outline is drawn along the corner")
    }


    /// Only for looking at a part of the user's: RENDER_FILE=path.dimensions RENDER_DUMP_DIR=dir.
    @Test func aPartFromAFileAsAPicture() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["RENDER_FILE"], env["RENDER_DUMP_DIR"] != nil else { return }
        var doc = try JSONDecoder().decode(CADDocument.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        for id in (env["RENDER_HIDE"] ?? "").split(separator: ",") { doc.hidden.insert(String(id)) }
        if let recolor = env["RENDER_RECOLOR"] {  // id=#hex
            let parts = recolor.split(separator: "=")
            if parts.count == 2, let c = BodyColor(hex: String(parts[1])) { doc.bodyColors[String(parts[0])] = c }
        }
        let model = DocumentModel(document: doc)
        try await settle(model)
        let meshes = model.visibleMeshes
        let materials: [UInt32] = meshes.map { m in
            switch model.displayMaterial(of: m.id) { case nil: 0; case .metal: 1; case .glass: 2; case .wood: 3; case .plastic: 4 }
        }
        let colors: [SIMD4<Float>?] = meshes.map { m in
            model.displayColor(of: m.id).map { let (r, g, b) = $0.components; return SIMD4(Float(r), Float(g), Float(b), 1) }
        }
        let roughness: [Float] = meshes.map { m in model.displayRoughness(of: m.id).map { Float($0) } ?? -1 }
        let b = try #require(model.sceneBounds)
        let mid = (b.min + b.max) / 2
        var settings = RenderSettings()
        settings.apply(env["RENDER_QUALITY"].flatMap { RenderSettings.Quality(named: $0) } ?? .studio)
        settings.noise = 0
        if env["RENDER_NO_REFRACTION"] != nil { settings.refraction = false }
        if env["RENDER_NO_AO"] != nil { settings.occlusion = 0; settings.contactShadows = 0 }
        _ = try await render(model, name: env["RENDER_NAME"] ?? "file", settings: settings, yaw: -.pi / 4, pitch: 0.6, orthographic: true,
                             distance: simd_length(b.max - b.min) * Float(env["RENDER_ZOOM"].flatMap { Double($0) } ?? 1.4), materials: materials, colors: colors, roughness: roughness,
                             target: mid + SIMD3<Float>(Float(env["RENDER_DX"].flatMap { Double($0) } ?? 0), Float(env["RENDER_DY"].flatMap { Double($0) } ?? 0), 0))
    }

    @Test func glassBendsTheFloorBehindItAndIsDarkerWhereItIsThick() async throws {
        let model = try await loaded()
        var plain = RenderSettings.quiet
        plain.apply(RenderSettings.Quality.studio)
        plain.refraction = false
        var bent = plain
        bent.refraction = true
        let colors: [SIMD4<Float>?] = [SIMD4(0.75, 0.88, 0.95, 1), nil]
        let (a, renderer, view) = try await render(model, name: "glass-plain", settings: plain, materials: [2, 0], colors: colors)
        let (b, _, _) = try await render(model, name: "glass-refracted", settings: bent, materials: [2, 0], colors: colors)
        #expect(a.width == b.width)
        // The top of the glass box: bent, it shows the floor under it through the glass, as lit there and darker for the thickness.
        let q = pixel(of: SIMD3(0, 0, 30), a, renderer, view)
        #expect(simd_distance(a.color(q.x, q.y), b.color(q.x, q.y)) > 0.015,
                "refraction changes what the glass shows: \(a.color(q.x, q.y)) vs \(b.color(q.x, q.y))")
    }

    // MARK: faces with a look of their own

    /// The persistent name and index of a body's top face, found by its normal.
    private func topFace(of model: DocumentModel, _ id: FeatureID) throws -> (ref: FaceRef, index: Int) {
        let m = try #require(model.meshes.first { $0.id == id })
        for t in 0..<m.mesh.triangleFace.count {
            let v = Int(m.mesh.indices[t * 3]) * 3
            if m.mesh.normals[v + 2] > 0.99 {
                let index = Int(m.mesh.triangleFace[t])
                return (FaceRef(body: id, face: m.mesh.faceNames[index]), index)
            }
        }
        throw TestFailure("no top face")
    }
    struct TestFailure: Error { var message: String; init(_ m: String) { message = m } }

    @Test func aFaceHasALookOfItsOwnAndTheRestOfTheBodyKeepsItsOwn() async throws {
        let model = try await loaded()
        let top = try topFace(of: model, "a").ref
        let red = try #require(BodyColor(hex: "#D23B30"))
        model.setBodyColor(BodyColor(hex: "#112233"), of: ["a"])
        model.setFaceColor(red, of: [top])
        #expect(model.displayColor(of: top) == red)
        #expect(model.displayColor(of: "a") == BodyColor(hex: "#112233"), "the body is left as it was")
        #expect(model.displayColor(of: FaceRef(body: "a", face: "nothing")) == BodyColor(hex: "#112233"), "another face follows the body")
        #expect(!model.isRegenerating, "a face's colour rebuilds nothing")
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(model.document))
        #expect(back.faceAppearance == ["a": [top.face: FaceAppearance(color: red)]])
        let looks = model.faceLooks(for: model.visibleMeshes)
        let index = try topFace(of: model, "a").index
        #expect(looks.count == 2 && looks[0][index] != nil && looks[0].count == 1 && looks[1].isEmpty)
        model.resetFaces([top])
        #expect(model.document.faceAppearance.isEmpty, "a face with nothing of its own is not kept")
        #expect(model.displayColor(of: top) == BodyColor(hex: "#112233"))
    }

    @Test func aFaceMaterialIsOneUndoStepAndFollowsTheBodyUntilGivenOne() async throws {
        let model = try await loaded()
        let undo = UndoManager()
        undo.groupsByEvent = false  // no run loop turns in a test: each change is its own step
        model.undoManager = undo
        let top = try topFace(of: model, "a").ref
        func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }
        step { model.setBodyMaterial(.metal, of: ["a"]) }
        #expect(model.displayMaterial(of: top) == .metal, "a face has its body's material until given its own")
        step { model.setFaceMaterial(.wood, of: [top]) }
        #expect(model.displayMaterial(of: top) == .wood && model.displayMaterial(of: "a") == .metal)
        #expect(model.displayColor(of: top) != nil)
        step { model.setFaceMaterial(nil, of: [top]) }
        #expect(model.displayMaterial(of: top) == nil, "plain on a metal body")
        undo.undo()
        #expect(model.displayMaterial(of: top) == .wood)
        undo.undo()
        #expect(model.displayMaterial(of: top) == .metal)
    }

    @Test func aFaceCanHaveItsOwnRoughness() async throws {
        let model = try await loaded()
        let top = try topFace(of: model, "a").ref
        #expect(model.displayRoughness(of: top) == nil, "a plain face has none")
        model.setFaceMaterial(.metal, of: [top])
        #expect(model.displayRoughness(of: top) == BodyMaterial.metal.defaultRoughness)
        model.setFaceRoughness(0.9, of: [top])
        #expect(model.displayRoughness(of: top) == 0.9)
        #expect(model.displayRoughness(of: "a") == nil)
    }

    @Test func aColouredFaceIsDrawnInItsColourAndTheOthersAreNot() async throws {
        let model = try await loaded()
        let top = try topFace(of: model, "a")
        let red = try #require(BodyColor(hex: "#D23B30"))
        model.setFaceColor(red, of: [top.ref])
        func shot(_ faces: Bool) async throws -> (Picture, Renderer, ViewportMTKView) {
            let r = try await render(model, name: faces ? "face-colour" : "face-colour-off", settings: nil, grid: false)
            return r
        }
        // The same view with and without the face's look.
        let renderedWith = try await renderWithFaceLooks(model, looks: model.faceLooks(for: model.visibleMeshes))
        let renderedWithout = try await renderWithFaceLooks(model, looks: [])
        // The middle of the top face, and of a side face: from the mesh, whatever the box's origin.
        let mesh = try #require(model.meshes.first { $0.id == "a" }).mesh
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for v in 0..<(mesh.positions.count / 3) {
            let q = SIMD3(mesh.positions[v * 3], mesh.positions[v * 3 + 1], mesh.positions[v * 3 + 2])
            lo = simd_min(lo, q); hi = simd_max(hi, q)
        }
        let p = SIMD3<Float>((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, hi.z), side = SIMD3<Float>((lo.x + hi.x) / 2, lo.y, (lo.z + hi.z) / 2)
        let a = pixel(of: p, renderedWith.0, renderedWith.1, renderedWith.2), b = pixel(of: p, renderedWithout.0, renderedWithout.1, renderedWithout.2)
        let with = renderedWith.0.color(a.x, a.y), without = renderedWithout.0.color(b.x, b.y)
        #expect(with.x > with.z + 0.2, "the top face is red: \(with) at \(a)")
        #expect(abs(without.x - without.z) < 0.1, "without the look it is grey")
        let c = pixel(of: side, renderedWith.0, renderedWith.1, renderedWith.2), d = pixel(of: side, renderedWithout.0, renderedWithout.1, renderedWithout.2)
        #expect(simd_length(renderedWith.0.color(c.x, c.y) - renderedWithout.0.color(d.x, d.y)) < 0.02, "the side is as it was")
        _ = try await shot(true)
    }

    /// In the Render view a face of wood on a metal body is drawn as wood (grained) while the rest of the body stays metal.
    @Test func aWoodenFaceOnAMetalBodyIsGrainedInTheRenderView() async throws {
        let model = try await loaded()
        let top = try topFace(of: model, "a")
        model.setBodyMaterial(.metal, of: ["a"])
        model.setFaceMaterial(.wood, of: [top.ref])
        var settings = RenderSettings.quiet
        settings.reflection = 0
        let looks = model.faceLooks(for: model.visibleMeshes)
        #expect(looks[0][top.index]?.material == 3)
        let colors: [SIMD4<Float>?] = [SIMD4(0.79, 0.8, 0.82, 1), nil]
        let shot = try await render(model, name: "face-wood", settings: settings, yaw: -.pi / 5, pitch: 0.5, orthographic: false,
                                    distance: 260, materials: [1, 0], colors: colors, faceLooks: looks)
        let mesh = try #require(model.meshes.first { $0.id == "a" }).mesh
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for v in 0..<(mesh.positions.count / 3) {
            let q = SIMD3(mesh.positions[v * 3], mesh.positions[v * 3 + 1], mesh.positions[v * 3 + 2])
            lo = simd_min(lo, q); hi = simd_max(hi, q)
        }
        let mid = (lo + hi) / 2
        var woodLum: [Float] = [], x = lo.x + 4
        while x < hi.x - 4 {
            let q = pixel(of: SIMD3(x, mid.y, hi.z), shot.0, shot.1, shot.2)
            let c = shot.0.color(q.x, q.y)
            woodLum.append(0.3 * c.x + 0.59 * c.y + 0.11 * c.z)
            x += 2
        }
        let spread = (woodLum.max() ?? 0) - (woodLum.min() ?? 0)
        let c = shot.0.color(pixel(of: SIMD3(mid.x, mid.y, hi.z), shot.0, shot.1, shot.2).x, pixel(of: SIMD3(mid.x, mid.y, hi.z), shot.0, shot.1, shot.2).y)
        let tan = SIMD3<Float>(0.71, 0.51, 0.31)
        #expect(c.x > c.z + 0.05 || spread > 0.02, "the top is wood-coloured or grained: \(c), spread \(spread), tan \(tan)")
    }

    /// In the Render view a body with opacity below 100 % lets the floor and what stands behind it show through, casts a fainter
    /// shadow, and shows fainter in the floor's reflection, a more see-through one more so.
    @Test func aSeeThroughBodyShowsWhatIsBehindItAndCastsAFainterShadowInTheRenderView() async throws {
        let model = try await loaded()
        let lo = try #require(model.sceneBounds).min
        var settings = RenderSettings.quiet
        settings.direction = 0
        settings.height = 40
        settings.softness = 0.1
        settings.reflection = 1
        func shot(_ opacity: Float, name: String) async throws -> (Picture, Renderer, ViewportMTKView) {
            try await render(model, name: name, settings: settings, yaw: -.pi / 3, pitch: 0.7, opacity: [opacity, 1])
        }
        let solid = try await shot(1, name: "opaque"), faint = try await shot(0.3, name: "see-through-30"), fainter = try await shot(0.1, name: "see-through-10")
        func lum(_ s: (Picture, Renderer, ViewportMTKView), _ p: SIMD3<Float>) -> Float {
            let q = pixel(of: p, s.0, s.1, s.2)
            let c = s.0.color(q.x, q.y)
            return 0.3 * c.x + 0.59 * c.y + 0.11 * c.z
        }
        let mesh = try #require(model.meshes.first { $0.id == "a" }).mesh
        var hi = SIMD3<Float>(repeating: -.infinity)
        for v in 0..<(mesh.positions.count / 3) { hi = simd_max(hi, SIMD3(mesh.positions[v * 3], mesh.positions[v * 3 + 1], mesh.positions[v * 3 + 2])) }
        let centre = SIMD3<Float>((lo.x + hi.x) / 2, (lo.y + hi.y) / 2, 0)
        let top = SIMD3<Float>(centre.x, centre.y, hi.z)
        // The shadow beside the box, away from the light, and the floor in the open.
        let inShadow = SIMD3<Float>(lo.x - 12, lo.y + 20, 0), open = SIMD3<Float>(lo.x + 30, lo.y + 120, 0)
        let shadowSolid = lum(solid, open) - lum(solid, inShadow), shadowFaint = lum(faint, open) - lum(faint, inShadow)
        let shadowFainter = lum(fainter, open) - lum(fainter, inShadow)
        #expect(shadowSolid > 0.1, "an opaque body casts a shadow: \(shadowSolid)")
        #expect(shadowFaint < shadowSolid - 0.03 && shadowFaint > 0.01, "a body at 30 % casts a fainter one: \(shadowFaint) vs \(shadowSolid)")
        #expect(shadowFainter < shadowFaint, "and at 10 % a fainter still: \(shadowFainter) vs \(shadowFaint)")
        // Seen through: the top of the box is much nearer the floor's brightness than when opaque.
        let floorTone = lum(solid, open)
        #expect(abs(lum(faint, top) - floorTone) < abs(lum(solid, top) - floorTone) - 0.05,
                "the top is see-through: \(lum(faint, top)) vs opaque \(lum(solid, top)), floor \(floorTone)")
        _ = centre
    }

    /// Draws the loaded part in the plain view with these faces' looks.
    private func renderWithFaceLooks(_ model: DocumentModel, looks: [[Int: Renderer.FaceLook]]) async throws -> (Picture, Renderer, ViewportMTKView) {
        try await render(model, name: looks.isEmpty ? "faces-off" : "faces-on", settings: nil, grid: false, orthographic: false, faceLooks: looks)
    }
}

private extension RenderSettings {
    /// The default settings without grain, so the pictures' flat colours stay flat for the tests that compare pixels.
    static var quiet: RenderSettings {
        var s = RenderSettings()
        s.noise = 0
        return s
    }

}

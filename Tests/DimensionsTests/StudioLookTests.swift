// The everyday view's studio light: steel that shows its shape, colours that stay themselves, a shadow on the ground, and what it costs.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Metal
import MetalKit
import SwiftUI
import Testing
import simd
@testable import Dimensions

@MainActor @Suite(.serialized) struct StudioLookTests {
    private struct Picture {
        var w: Int, h: Int, bytes: [UInt8]
        /// Where a point of the model lies in the picture.
        var place: (SIMD3<Float>) -> SIMD2<Int> = { _ in .zero }
        func rgb(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let i = (min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)) * 4
            return SIMD3(Float(bytes[i + 2]), Float(bytes[i + 1]), Float(bytes[i])) / 255
        }
    }

    /// A plate with a rod and a ball on it, and a box beside them.
    private func part() async throws -> DocumentModel {
        func piece(_ id: String, _ p: PrimitiveFeature, _ op: BodyOperation = .newBody) -> Feature {
            var p = p
            p.operation = op
            return Feature(id: id, name: id, .primitive(p))
        }
        let model = DocumentModel(document: CADDocument(features: [
            piece("plate", PrimitiveFeature(kind: .box, plane: .xy, width: "120 mm", length: "80 mm", height: "12 mm")),
            piece("rod", PrimitiveFeature(kind: .cylinder, plane: .xy, height: "60 mm", diameter: "36 mm")),
        ]))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.result?.errors.isEmpty == true)
        return model
    }

    private func draw(_ model: DocumentModel, studio: Bool, dark: Bool = false, colors: [SIMD4<Float>?] = [], pitch: Float = 0.5, yaw: Float = -.pi / 3,
                      style: VisualStyle = .shaded, hovered: UInt32 = 0, meshes: [BodyMesh]? = nil,
                      size: NSSize = NSSize(width: 900, height: 620), near: (target: SIMD3<Float>, distance: Float)? = nil,
                      grid: Bool = true, overlay: SketchOverlay? = nil) async throws -> (picture: Picture, seconds: Double) {
        let view = ViewportMTKView(frame: NSRect(origin: .zero, size: size), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.framebufferOnly = false
        view.isPaused = true
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.setScene(meshes ?? model.visibleMeshes)
        renderer.sceneBounds = model.explodedSceneBounds
        if let overlay { renderer.setOverlay(overlay) }
        renderer.palette = .make(dark: dark, increaseContrast: false)
        renderer.showGrid = grid
        renderer.studioLook = studio
        renderer.visualStyle = style
        renderer.hovered = hovered
        renderer.bodyColors = colors
        renderer.camera.yaw = yaw
        renderer.camera.pitch = pitch
        let b = try #require(model.explodedSceneBounds)
        renderer.camera.fit(min: b.min, max: b.max, aspect: Float(size.width / size.height))
        if let near {
            renderer.camera.target = near.target
            renderer.camera.distance = near.distance
        }
        let c = renderer.palette.background
        view.clearColor = MTLClearColor(red: Double(c.x), green: Double(c.y), blue: Double(c.z), alpha: 1)
        var picture: Picture?, best = Double.infinity
        for _ in 0..<40 {
            view.draw(view.bounds)
            renderer.waitForGPU()
            try await Task.sleep(for: .milliseconds(8))
            if let t = view.fullSizeTexture {
                if picture != nil { best = min(best, renderer.lastGPUSeconds) }
                var bytes = [UInt8](repeating: 0, count: t.width * t.height * 4)
                t.getBytes(&bytes, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
                let camera = renderer.camera, w = t.width, h = t.height
                picture = Picture(w: w, h: h, bytes: bytes) { world in
                    let p = camera.project(world, viewSize: CGSize(width: w, height: h)) ?? .zero
                    return SIMD2(Int(p.x), Int(p.y))
                }
            }
        }
        return (try #require(picture), best)
    }

    private func save(_ p: Picture, _ name: String) throws {
        guard let dir = ProcessInfo.processInfo.environment["STUDIO_DIR"] else { return }
        var bytes = p.bytes
        let context = try #require(CGContext(data: &bytes, width: p.w, height: p.h, bitsPerComponent: 8, bytesPerRow: p.w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        let image = try #require(context.makeImage())
        let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    private func luma(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.3, 0.59, 0.11)) }

    /// The pictures to look at, with STUDIO_DIR set.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_DIR"] != nil)) func pictures() async throws {
        let model = try await part()
        let red = SIMD4<Float>(0.82, 0.18, 0.16, 1)
        try save(try await draw(model, studio: false).picture, "light-plain")
        try save(try await draw(model, studio: true).picture, "light-studio")
        try save(try await draw(model, studio: false, dark: true).picture, "dark-plain")
        try save(try await draw(model, studio: true, dark: true).picture, "dark-studio")
        try save(try await draw(model, studio: true, colors: [nil, red]).picture, "light-studio-red")
        try save(try await draw(model, studio: true, yaw: 0.7).picture, "light-studio-turned")
    }

    /// The arrow that sizes a step (a double-click on it) was orange, dashed and ringed in black: it is one solid line in the accent
    /// colour, also over a part in that same blue.
    @Test(arguments: [false, true]) func theSizeArrowIsASolidLineInTheAccentColour(dark: Bool) async throws {
        let model = DocumentModel(document: .demo())
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.editFeature("plate")
        let overlay = model.sketchOverlay()
        let shaft = try #require(overlay.handle.first, "the step has an arrow")
        let accent = ViewportPalette.dragger()
        for (name, colors) in [("grey", []), ("blue", Array(repeating: accent, count: model.meshes.count)),
                               ("white", Array(repeating: SIMD4<Float>(1, 1, 1, 1), count: model.meshes.count))] as [(String, [SIMD4<Float>?])] {
            let p = try await draw(model, studio: true, dark: dark, colors: colors, overlay: overlay).picture
            try save(p, "arrow-\(name)-\(dark ? "dark" : "light")")
            let a = SIMD3(shaft.ax, shaft.ay, shaft.az), b = SIMD3(shaft.bx, shaft.by, shaft.bz)
            let from = p.place(a), to = p.place(b)
            #expect(abs(to.y - from.y) > 40, "long enough on screen to tell a line from dashes")
            for k in 1...30 {
                let c = p.place(a + (b - a) * Float(k) / 60)  // the first half: clear of the head
                let seen = p.rgb(c.x, c.y)
                #expect(simd_length(seen - SIMD3(accent.x, accent.y, accent.z)) < 0.06, "\(name), \(k) of 60: \(seen)")
            }
        }
    }

    /// The headphone stand in docs/examples: a tall post in a rounded collar on a base.
    private func stand() async throws -> DocumentModel {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/examples/headphone-stand.dimensions")
        let model = DocumentModel(document: try CADDocument.decode(Data(contentsOf: file)))
        for _ in 0..<4000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.result?.errors.isEmpty == true)
        return model
    }

    /// Near by, the stand's shades are clean: the flat floor of its tray has no stains, though the foot of the collar is still a little darker
    /// than the base round it, as a corner is.
    @Test func theCornersAreShadedWithoutStains() async throws {
        let p = try await nearTheCollar(try await stand())
        func light(_ x: Float, _ y: Float, _ z: Float) -> Float {
            let c = p.place(SIMD3(x, y, z))
            var sum: Float = 0
            for dy in -2...2 { for dx in -2...2 { sum += luma(p.rgb(c.x + dx, c.y + dy)) } }
            return sum / 25
        }
        // Along the middle of the tray's floor the light changes slowly; the edge of a stain is a step (0.014 when there were some).
        let floor = stride(from: Float(-40), through: 40, by: 2).map { light($0, -31, 10) }
        #expect(zip(floor, floor.dropFirst()).allSatisfy { abs($0 - $1) < 0.011 }, "\(floor)")
        // The base in front of the collar's foot, against the base far from it.
        let foot = light(0, -7, 16), open = light(-46, 0, 16)
        #expect(foot < open - 0.012, "\(foot) against \(open)")
        #expect(foot > open - 0.07, "\(foot) against \(open)")
    }

    /// The soft shadow on the ground has no grain: next to each other, its spots are as good as the same.
    @Test func theGroundShadowHasNoGrain() async throws {
        let model = try await stand()
        let p = try await draw(model, studio: true, pitch: 0.6, yaw: -.pi / 3, size: NSSize(width: 1000, height: 524), near: (SIMD3(8, 5, 22), 150),
                               grid: false).picture
        var worst: Float = 0
        for x: Float in stride(from: 75, through: 150, by: 15) {
            for y: Float in stride(from: 40, through: 140, by: 20) {
                let c = p.place(SIMD3(x, y, 0))
                guard c.x > 20, c.y > 20, c.x < p.w - 20, c.y < p.h - 20 else { continue }
                var sum: Float = 0
                for dy in -12...12 {
                    for dx in -12...12 {
                        func at(_ i: Int, _ j: Int) -> Float { luma(p.rgb(c.x + dx + i, c.y + dy + j)) }
                        let bump = at(0, 0) - (at(-6, 0) + at(6, 0) + at(0, -6) + at(0, 6)) / 4
                        sum += bump * bump
                    }
                }
                worst = max(worst, (sum / 625).squareRoot())
            }
        }
        #expect(worst > 0 && worst < 0.0022, "\(worst)")
    }

    private func nearTheCollar(_ model: DocumentModel) async throws -> Picture {
        let blue = SIMD4<Float>(0x5A / 255, 0x80 / 255, 0xF0 / 255, 1), pale = SIMD4<Float>(0xE9 / 255, 0xEC / 255, 0xF2 / 255, 1)
        return try await draw(model, studio: true, colors: model.visibleMeshes.map { $0.id == "post" ? pale : blue }, pitch: 0.6, yaw: -.pi / 3,
                              size: NSSize(width: 1000, height: 524), near: (SIMD3(8, 5, 22), 150)).picture
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["STUDIO_DIR"] != nil)) func collarPicture() async throws {
        try save(try await nearTheCollar(try await stand()), ProcessInfo.processInfo.environment["STUDIO_NAME"] ?? "collar")
    }

    /// The stand without colours of its own, or in light greys with a white post, from the front: how much its post differs from light
    /// to dark across its front and its rounded edges.
    private func plainStand(pale: Bool) async throws -> (picture: Picture, across: [Float]) {
        let model = try await stand()
        let grey = SIMD4<Float>(0xC9 / 255, 0xCD / 255, 0xD2 / 255, 1), white = SIMD4<Float>(0xE9 / 255, 0xEC / 255, 0xF2 / 255, 1)
        let colors = model.visibleMeshes.map { pale ? ($0.id == "post" ? white : grey) : nil }
        let p = try await draw(model, studio: true, colors: colors, pitch: 0.2, yaw: -.pi / 2.6,
                               size: NSSize(width: 800, height: 900)).picture
        let b = try #require(model.visibleMeshes.first { $0.id == "post" }).mesh
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        for i in stride(from: 0, to: b.positions.count, by: 3) {
            let v = SIMD3(b.positions[i], b.positions[i + 1], b.positions[i + 2])
            lo = simd_min(lo, v); hi = simd_max(hi, v)
        }
        // A row of pixels across the post, well above its slot, from inside one outline to the other (at the outline it is always darker).
        let z = lo.z + (hi.z - lo.z) * 0.68
        let spots = [SIMD3(lo.x, lo.y, z), SIMD3(hi.x, lo.y, z), SIMD3(lo.x, hi.y, z), SIMD3(hi.x, hi.y, z)].map(p.place)
        let from = spots.map(\.x).min()! + 20, to = spots.map(\.x).max()! - 20, y = spots.map(\.y).reduce(0, +) / 4
        let row = stride(from: from, through: to, by: 2).map { p.rgb($0, y) }
        return (p, row.filter { $0.z - $0.x < 0.15 }.map(luma))  // not the blue axis that runs down it
    }

    /// Grey and white parts looked like polished metal, a rod with rounded edges most of all, though they are printed in plastic.
    /// They keep a soft shine: the shape still shows.
    @Test(arguments: [false, true]) func aGreyPartDoesNotLookLikeMetal(pale: Bool) async throws {
        let (p, across) = try await plainStand(pale: pale)
        try save(p, (ProcessInfo.processInfo.environment["STUDIO_NAME"] ?? "stand") + (pale ? "-pale" : "-plain"))
        let change = try #require(across.max()) - (try #require(across.min()))
        #expect(change < 0.18, "streaks as on metal: \(change), \(across)")
        #expect(change > 0.05, "no shine left: \(change)")
    }

    /// A white part looked silver: its tops were light, but its sides mid grey. From every side the whole of it is light, and still
    /// darker at the sides than on top, so that its shape shows.
    @Test(arguments: [Float(-2.2), -1, 0.2, 1.4, 2.6]) func aWhitePartLooksWhite(yaw: Float) async throws {
        let model = try await stand(), white = SIMD4<Float>(0xE9 / 255, 0xEC / 255, 0xF2 / 255, 1)
        func picture(_ color: SIMD4<Float>) async throws -> Picture {
            try await draw(model, studio: true, colors: model.visibleMeshes.map { _ in color }, pitch: 0.55, yaw: yaw,
                           size: NSSize(width: 700, height: 800), grid: false).picture
        }
        let p = try await picture(white), red = try await picture(SIMD4(0.8, 0.1, 0.1, 1))
        try save(p, (ProcessInfo.processInfo.environment["STUDIO_NAME"] ?? "stand") + "-white\(yaw)")
        // The part is where the same picture in red is red; its light from dark to bright, without its shaded corners and brightest spots.
        var light: [Float] = []
        for y in stride(from: 0, to: p.h, by: 3) {
            for x in stride(from: 0, to: p.w, by: 3) where red.rgb(x, y).x > red.rgb(x, y).z + 0.2 { light.append(luma(p.rgb(x, y))) }
        }
        light.sort()
        try #require(light.count > 5000)
        let dark = light[light.count / 10], bright = light[light.count * 9 / 10]
        #expect(dark > 0.7, "grey sides: \(dark) to \(bright)")
        #expect(bright > dark + 0.06 && bright < 0.93, "\(dark) to \(bright)")
    }

    /// A pure white round part had a top, a wall and a hollow in as good as the same white, hard to tell apart: from every side the wall is
    /// clearly darker than the top, and both than the background.
    @Test(arguments: [Float(-2.2), -1, 0.2, 1.4, 2.6]) func aWhitePartCanBeMadeOut(yaw: Float) async throws {
        func round(_ id: String, _ height: String, _ diameter: String, _ op: BodyOperation = .newBody) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: height, diameter: diameter, operation: op,
                                                                  target: op == .cut ? "cup" : nil)))
        }
        let model = DocumentModel(document: CADDocument(features: [round("cup", "60 mm", "60 mm"), round("hollow", "61 mm", "36 mm", .cut)]))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        let p = try await draw(model, studio: true, colors: [SIMD4(1, 1, 1, 1)], pitch: 0.5, yaw: yaw, size: NSSize(width: 700, height: 700), grid: false).picture
        try save(p, (ProcessInfo.processInfo.environment["STUDIO_NAME"] ?? "cup") + "-cup\(yaw)")
        // The eye is at yaw round the part: the wall and the rim toward it, a little beside the middle.
        func light(_ r: Float, _ turn: Float, _ z: Float) -> Float {
            let c = p.place(SIMD3(r * cos(yaw + turn), r * sin(yaw + turn), z))
            return luma(p.rgb(c.x, c.y))
        }
        for turn: Float in [-0.5, 0.15, 0.5] {
            let wall = light(30, turn, 30), top = light(24, turn, 60)
            #expect(top > wall + 0.08, "at \(turn): the top \(top), the wall \(wall)")
            #expect(wall > 0.68 && top < 0.93, "at \(turn): the top \(top), the wall \(wall)")
        }
    }

    /// The plate's flat top mirrors the room, so it goes from darker to lighter across; the plain shading gives it one grey.
    @Test func aFlatFaceMirrorsTheRoom() async throws {
        let model = try await part()
        func change(_ p: Picture) -> Float {
            abs(luma(p.rgb(p.w * 600 / 1800, p.h * 700 / 1240)) - luma(p.rgb(p.w * 1200 / 1800, p.h * 780 / 1240)))
        }
        let plain = try await draw(model, studio: false).picture, studio = try await draw(model, studio: true).picture
        #expect(change(plain) < 0.01, "\(change(plain))")
        #expect(change(studio) > 0.05, "\(change(studio))")
    }

    /// From no side does the top wash out into the light background: seen from where the big lamp shines back, it once did.
    @Test func theTopNeverWashesOut() async throws {
        let model = try await part()
        for yaw: Float in [0.2, 0.7, 1.2, 2.4, 4] {
            let p = try await draw(model, studio: true, yaw: yaw).picture
            let top = luma(p.rgb(p.w * 860 / 1800, p.h * 440 / 1240))
            #expect(top < 0.86 && top > 0.45, "\(top) at \(yaw)")
        }
    }

    /// Toward the upright edge where the plate's long and short sides meet, both get lighter, softly: no step on the way.
    @Test func anOuterCornerCatchesTheLight() async throws {
        let model = try await part()
        for dark in [false, true] {
            let p = try await draw(model, studio: true, dark: dark).picture
            let y = p.h * 960 / 1240, x = p.w * 1110 / 1800
            for side in [-1, 1] {
                let toward = stride(from: 32, through: 4, by: -1).map { luma(p.rgb(x + side * $0, y)) }
                #expect(toward.last! > toward.first! + 0.02, "\(toward)")
                #expect(zip(toward, toward.dropFirst()).allSatisfy { abs($0 - $1) < 0.02 }, "\(toward)")
            }
        }
    }

    /// A black edge line stands alone: the thin light line under it once stuck out beside it in broken white dashes.
    @Test func noLightDashesBesideABlackLine() async throws {
        let model = try await part()
        func lightest(_ p: Picture) -> Float {  // along the plate's long upper edge: how much lighter than both faces it gets
            var most: Float = -1
            for x in stride(from: 480, through: 1060, by: 4) {
                let y = 739 + (x - 427) * 189 / 683
                func at(_ y: Int) -> Float { luma(p.rgb(p.w * x / 1800, p.h * y / 1240)) }
                let faces = max(at(y - 10), at(y + 10))
                for near in y - 5...y + 5 { most = max(most, at(near) - faces) }
            }
            return most
        }
        for dark in [false, true] {
            let pointedAt = try await draw(model, studio: true, dark: dark, style: .standard, hovered: PickID(body: 0, face: 0).raw).picture
            let always = try await draw(model, studio: true, dark: dark, style: .shadedWithVisibleEdges).picture
            try save(pointedAt, dark ? "dark-pointed-at" : "light-pointed-at")
            #expect(lightest(pointedAt) < 0.045, "\(lightest(pointedAt))")  // (the soft fade alone is up to 0.04)
            #expect(lightest(always) < 0.045, "\(lightest(always))")
        }
    }

    /// A white round box with a lid of its own on it, and a hole in the lid.
    private func whiteBox() async throws -> (model: DocumentModel, meshes: [BodyMesh]) {
        func round(_ id: String, _ height: String, _ diameter: String, _ op: BodyOperation = .newBody, on target: String? = nil) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: height, diameter: diameter, operation: op, target: target)))
        }
        let model = DocumentModel(document: CADDocument(features: [
            round("box", "40 mm", "100 mm"), round("lid", "10 mm", "100 mm"), round("hole", "10 mm", "14 mm", .cut, on: "lid"),
        ]))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.result?.errors.isEmpty == true)
        var meshes = model.visibleMeshes
        #expect(meshes.count == 2)
        // Up onto the box, and turned a little: the flat pieces the two round walls are drawn with do not line up, as with real lids.
        let c = cos(Float(0.021)), s = sin(Float(0.021))
        func moved(_ a: [Float], up: Float) -> [Float] {
            var out = a
            for i in stride(from: 0, to: a.count, by: 3) {
                let x = a[i], y = a[i + 1]
                out[i] = x * c - y * s
                out[i + 1] = x * s + y * c
                out[i + 2] += up
            }
            return out
        }
        meshes[1].mesh.positions = moved(meshes[1].mesh.positions, up: 40)
        meshes[1].mesh.normals = moved(meshes[1].mesh.normals, up: 0)
        meshes[1].mesh.segments = moved(meshes[1].mesh.segments, up: 40)
        return (model, meshes)
    }

    /// No thin bright line along a white part's edges, and no white specks along the seam of its lid: "I don't want that sharpness".
    @Test func aWhitePartHasNoSharpLightLines() async throws {
        let (model, meshes) = try await whiteBox(), white = SIMD4<Float>(0.93, 0.93, 0.93, 1)
        for (style, name) in [(VisualStyle.standard, "white-box"), (.shadedWithVisibleEdges, "white-box-lines")] {
            let p = try await draw(model, studio: true, colors: [white, white], style: style, meshes: meshes).picture
            try save(p, name)
            var sharp = 0, most: Float = 0, spots: [String] = []
            for x in Array(p.w * 34 / 100..<p.w * 44 / 100) + Array(p.w * 56 / 100..<p.w * 66 / 100) {
                for y in p.h * 40 / 100..<p.h * 66 / 100 {  // the lid's near half, the rim and the wall, not the floor
                    let over = luma(p.rgb(x, y)) - max(luma(p.rgb(x, y - 7)), luma(p.rgb(x, y + 7)))
                    most = max(most, over)
                    if over > 0.045 { sharp += 1; spots.append("\(x),\(y)") }
                }
            }
            print("SHARP \(name): \(sharp) pixels, most \(most) \(spots.prefix(12))")
            #expect(sharp == 0, "\(sharp) pixels, most \(most), in \(name)")
        }
    }

    /// A round white top with a shallow dish in it: the top stays short of white, and the dish can be told from the flat round it.
    @Test func aWhiteTopKeepsItsShape() async throws {
        var positions: [Float] = [], normals: [Float] = [], indices: [UInt32] = []
        let around = 180, slope: Float = 0.14, high: Float = 20
        // Two rings of faces, each with corners of its own, so that the edge between them is sharp: the dish, and the flat round it.
        for (from, to, steep) in [(Float(4), Float(26), slope), (26, 48, 0)] {
            let start = UInt32(positions.count / 3)
            for i in 0...around {
                let a = Float(i) / Float(around) * 2 * .pi, out = SIMD2(cos(a), sin(a)), n = simd_normalize(SIMD3(-steep * out.x, -steep * out.y, 1))
                for r in [from, to] {
                    positions += [r * out.x, r * out.y, high - steep * (26 - r)]
                    normals += [n.x, n.y, n.z]
                }
                if i < around {
                    let k = start + UInt32(i * 2)
                    indices += [k, k + 1, k + 2, k + 2, k + 1, k + 3]
                }
            }
        }
        let mesh = Mesh(positions: positions, normals: normals, indices: indices, triangleFace: [UInt32](repeating: 0, count: indices.count / 3),
                        segments: [], segmentEdge: [], faceNames: ["top"], edgeNames: [])
        let model = try await part(), white = SIMD4<Float>(0.95, 0.95, 0.95, 1)
        for (dark, yaw) in [(false, -Float.pi / 3), (false, 0.7), (true, -Float.pi / 3)] {
            let p = try await draw(model, studio: true, dark: dark, colors: [white], pitch: 0.7, yaw: yaw,
                                   meshes: [BodyMesh(index: 0, id: "top", name: "top", mesh: mesh)]).picture
            try save(p, "white-dish-\(dark ? "dark" : "light")-\(yaw)")
            func light(_ r: Float, _ a: Float) -> Float {
                let c = p.place(SIMD3(r * cos(a), r * sin(a), high - (r < 26 ? slope * (26 - r) : 0)))
                return luma(p.rgb(c.x, c.y))
            }
            let angles = (0..<12).map { (Float($0) + 0.5) * .pi / 6 }  // none of them behind the blue axis
            let flat = angles.map { light(36, $0) }, dish = angles.map { light(17, $0) }
            #expect(flat.max()! < 0.92 && flat.min()! > 0.75, "\(flat)")
            #expect(zip(flat, dish).map { abs($0 - $1) }.max()! > 0.04, "\(flat) against \(dish)")
        }
    }

    // MARK: the workspaces

    /// The app's own view of the part in the workspace it is in, told what ContentView tells it.
    private struct Shown: View {
        let model: DocumentModel, studio: Bool
        var body: some View {
            ViewportView(model: model, sceneRevision: model.sceneRevision, overlayRevision: model.overlayRevision, highlighted: model.highlighted,
                         picked: model.selection, fitRevision: model.fitRevision, cameraRevision: 0, orthographic: false,
                         visualStyle: model.visualStyle, printPreview: model.printPreview,
                         renderSettings: model.renderView ? RenderSettings() : nil, studioLook: studio,
                         sectionPlane: model.sectionClip, explodeOffsets: model.explodeOffsets, sketchSlice: model.sketchSlicePlane,
                         showGrid: true, showConstraints: true)
        }
    }

    /// The picture of a workspace, and where the plate's upright corner nearest the viewer (its middle) is in it.
    private func shown(_ model: DocumentModel, studio: Bool, dark: Bool = false) async throws -> (picture: Picture, corner: SIMD2<Int>) {
        let host = NSHostingView(rootView: Shown(model: model, studio: studio)), size = CGSize(width: 900, height: 620)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)  // not the Mac's own, which may turn dark in the evening
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let view = try #require(model.viewportView), renderer = try #require(view.renderer), b = try #require(model.explodedSceneBounds)
        #expect(renderer.studioLook == studio)
        view.framebufferOnly = false
        renderer.camera.yaw = -.pi / 3
        renderer.camera.pitch = 0.5
        renderer.camera.fit(min: b.min, max: b.max, aspect: Float(size.width / size.height))
        var picture: Picture?
        for _ in 0..<40 {
            view.draw(view.bounds)
            renderer.waitForGPU()
            try await Task.sleep(for: .milliseconds(8))
            guard let t = view.fullSizeTexture else { continue }
            var bytes = [UInt8](repeating: 0, count: t.width * t.height * 4)
            t.getBytes(&bytes, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
            picture = Picture(w: t.width, h: t.height, bytes: bytes)
        }
        let p = try #require(picture), eye = renderer.camera.eye
        // The plate where it is drawn: Print lays the bodies out on the bed.
        let plate = model.visibleMeshes[0].mesh.positions, offset = model.explodeOffsets.first ?? .zero
        var corner = SIMD3<Float>(repeating: .infinity)
        for i in stride(from: 0, to: plate.count, by: 3) {
            let at = SIMD3(plate[i], plate[i + 1], plate[i + 2]) + offset
            if simd_distance(at, eye) < simd_distance(corner, eye) { corner = at }  // the nearest is the corner's top
        }
        corner.z -= 6
        let at = try #require(renderer.camera.project(corner, viewSize: view.bounds.size)), scale = CGFloat(p.w) / view.bounds.width
        return (p, SIMD2(Int(at.x * scale), Int(at.y * scale)))
    }

    /// Where parts are worked on, whichever the workspace, its corners fade softly to light and have no sharp line.
    @Test(arguments: ["design", "strength", "motion", "print", "split", "mold"], [false, true])
    func cornersAreSoftInEveryWorkspace(_ name: String, dark: Bool) async throws {
        let model = try await part()
        switch name {
        case "strength": model.openTest(.strength)
        case "motion": model.openTest(.motion)
        case "print": model.setWorkspace(.print)
        case "split": model.setWorkspace(.print); model.setWorkspace(.split)
        case "mold": model.setWorkspace(.mold)
        default: model.setWorkspace(.design)
        }
        let (p, c) = try await shown(model, studio: true, dark: dark), plain = try await shown(model, studio: false, dark: dark)
        try save(p, "workspace-\(name)\(dark ? "-dark" : "")")
        #expect(p.bytes != plain.picture.bytes)
        for side in [-1, 1] {
            let toward = stride(from: 16, through: 3, by: -1).map { luma(p.rgb(c.x + side * $0, c.y)) }
            let without = luma(plain.picture.rgb(c.x + side * 3, c.y)) - luma(plain.picture.rgb(c.x + side * 16, c.y))
            #expect(toward.last! > toward.first! + 0.015, "\(name): \(toward)")
            #expect(without < 0.01, "\(name): \(without)")  // it is the studio light that does it
            #expect(zip(toward, toward.dropFirst()).allSatisfy { abs($0 - $1) < 0.02 }, "\(name): \(toward)")
        }
        // A line is a jump from one pixel to the next, right on the corner; the light itself may be brighter in the dark look than in the light one.
        let over = (c.x - 10...c.x + 10).map { luma(p.rgb($0, c.y)) }
        #expect(zip(over, over.dropFirst()).allSatisfy { abs($0 - $1) < 0.015 }, "\(name): \(over)")
        #expect(over.max()! < max(over.first!, over.last!) + 0.06, "\(name): \(over)")
    }

    /// Render and Print's Layers have a light of their own: the switch changes not a pixel there.
    @Test(arguments: ["render", "layers"]) func viewsWithTheirOwnLightAreLeftAlone(_ name: String) async throws {
        let model = try await part()
        model.setWorkspace(name == "render" ? .render : .print)
        if name == "layers" { model.setPrintPreview(true) }
        #expect(name == "render" ? model.renderView : model.printPreview)
        let studio = try await shown(model, studio: true).picture, plain = try await shown(model, studio: false).picture
        try save(studio, "workspace-\(name)")
        #expect(studio.bytes == plain.bytes)
    }

    /// The ground just beside the plate, on the side away from the light, is darker than the plain background.
    @Test func thePartThrowsAShadow() async throws {
        let model = try await part()
        let plain = try await draw(model, studio: false).picture, studio = try await draw(model, studio: true).picture
        func beside(_ p: Picture) -> Float { luma(p.rgb(p.w * 1290 / 1800, p.h * 880 / 1240)) }
        #expect(beside(studio) < beside(plain) - 0.05, "\(beside(studio)) against \(beside(plain))")
    }

    /// Turning the part makes no new shadow; changing what stands there does.
    @Test func theShadowIsMadeOnceUntilThePartChanges() async throws {
        let model = try await part(), size = NSSize(width: 300, height: 200)
        let view = ViewportMTKView(frame: NSRect(origin: .zero, size: size), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.isPaused = true
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.studioLook = true
        renderer.visualStyle = .shaded
        renderer.setScene(model.visibleMeshes)
        renderer.sceneBounds = model.explodedSceneBounds
        func frames() async throws {
            for i in 0..<10 {
                renderer.camera.yaw += Float(i) * 0.05
                view.draw(view.bounds)
                renderer.waitForGPU()
                try await Task.sleep(for: .milliseconds(8))
            }
        }
        try await frames()
        #expect(renderer.groundShadowsMade == 1)
        renderer.setScene(model.visibleMeshes)  // the same bodies again, as after a rebuild that changed nothing
        try await frames()
        #expect(renderer.groundShadowsMade == 1)
        renderer.setScene(Array(model.visibleMeshes.prefix(1)))
        try await frames()
        #expect(renderer.groundShadowsMade == 2)
    }

    /// A red body is still red, and the background gets a different top while its lower half stays as it was.
    @Test func coloursStayAndTheBackgroundChangesOnlyAtTheTop() async throws {
        let model = try await part(), red = SIMD4<Float>(0.82, 0.18, 0.16, 1)
        let p = try await draw(model, studio: true, colors: [red, red]).picture, middle = p.rgb(p.w / 2, p.h / 2)
        #expect(middle.x > middle.y * 1.8 && middle.x > middle.z * 1.8, "\(middle)")
        let plain = try await draw(model, studio: false).picture, studio = try await draw(model, studio: true).picture
        #expect(abs(luma(plain.rgb(4, 4)) - luma(studio.rgb(4, 4))) > 0.05)
        #expect(abs(luma(plain.rgb(4, plain.h - 6)) - luma(studio.rgb(4, studio.h - 6))) < 0.02)
    }

    /// A renderer starts without it, and in wireframe it changes not a pixel.
    @Test func onlyShadedViewsGetIt() async throws {
        #expect(Renderer()?.studioLook == false)
        let model = try await part()
        let plain = try await draw(model, studio: false, style: .wireframe).picture, studio = try await draw(model, studio: true, style: .wireframe).picture
        #expect(plain.bytes == studio.bytes)
    }

    /// What it costs on a big window; printed, and far under the 16 ms of a frame.
    @Test func itIsQuickEnoughToTurnThePart() async throws {
        let model = try await part(), size = NSSize(width: 1500, height: 950)
        let plain = try await draw(model, studio: false, size: size).seconds, studio = try await draw(model, studio: true, size: size).seconds
        print("STUDIO GPU ms: plain \(plain * 1000), studio \(studio * 1000)")
        #expect(studio < 0.012)
    }

    /// The same with a million triangles (a wavy ball the size of the part), as an imported scan has.
    @Test func aHeavyPartTurnsToo() async throws {
        let model = try await part(), size = NSSize(width: 1500, height: 950)
        let across = 1000, down = 500
        var positions: [Float] = [], normals: [Float] = [], indices: [UInt32] = []
        for j in 0...down {
            for i in 0...across {
                let a = Float(i) / Float(across) * 2 * .pi, b = Float(j) / Float(down) * .pi
                let n = SIMD3<Float>(sin(b) * cos(a), sin(b) * sin(a), cos(b)), p = n * (28 + 1.5 * sin(a * 20) * sin(b * 20)) + SIMD3(0, 0, 30)
                positions += [p.x, p.y, p.z]
                normals += [n.x, n.y, n.z]
                if i < across, j < down {
                    let k = UInt32(j * (across + 1) + i), l = k + UInt32(across + 1)
                    indices += [k, l, k + 1, k + 1, l, l + 1]
                }
            }
        }
        let mesh = Mesh(positions: positions, normals: normals, indices: indices, triangleFace: [UInt32](repeating: 0, count: indices.count / 3),
                        segments: [], segmentEdge: [], faceNames: ["ball"], edgeNames: [])
        let ball = [BodyMesh(index: 0, id: "ball", name: "ball", mesh: mesh)]
        let plain = try await draw(model, studio: false, meshes: ball, size: size).seconds
        let studio = try await draw(model, studio: true, meshes: ball, size: size)
        try save(studio.picture, "light-studio-ball")
        print("STUDIO GPU ms, a million triangles: plain \(plain * 1000), studio \(studio.seconds * 1000)")
        #expect(studio.seconds < 0.016)
    }
}

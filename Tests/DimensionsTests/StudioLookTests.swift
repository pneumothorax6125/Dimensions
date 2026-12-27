// The everyday view's studio light: steel that shows its shape, colours that stay themselves, a shadow on the ground, and what it costs.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Metal
import MetalKit
import Testing
import simd
@testable import Dimensions

@MainActor @Suite(.serialized) struct StudioLookTests {
    private struct Picture {
        var w: Int, h: Int, bytes: [UInt8]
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
                      style: VisualStyle = .shaded, meshes: [BodyMesh]? = nil, size: NSSize = NSSize(width: 900, height: 620)) async throws -> (picture: Picture, seconds: Double) {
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
        renderer.palette = .make(dark: dark, increaseContrast: false)
        renderer.showGrid = true
        renderer.studioLook = studio
        renderer.visualStyle = style
        renderer.bodyColors = colors
        renderer.camera.yaw = yaw
        renderer.camera.pitch = pitch
        let b = try #require(model.explodedSceneBounds)
        renderer.camera.fit(min: b.min, max: b.max, aspect: Float(size.width / size.height))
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
                picture = Picture(w: t.width, h: t.height, bytes: bytes)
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

    /// The upright edge where the plate's long and short sides meet is a thin line lighter than both of them.
    @Test func anOuterCornerCatchesTheLight() async throws {
        let model = try await part()
        for dark in [false, true] {
            let p = try await draw(model, studio: true, dark: dark).picture
            let y = p.h * 960 / 1240, x = p.w * 1110 / 1800, away = p.w * 24 / 1800
            let line = (x - 4...x + 4).map { luma(p.rgb($0, y)) }.max()!
            let sides = max(luma(p.rgb(x - away, y)), luma(p.rgb(x + away, y)))
            #expect(line > sides + 0.06, "\(line) against \(sides)")
        }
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

// The Ray Traced quality: the path tracer against answers known on paper, the controller that decides when to trace, and the
// Render view and its export with the tracer on.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Metal
import Testing
import simd
@testable import Dimensions

/// The tracer on its own: simple shapes in an even white room, where the light that comes back is known exactly.
@Suite(.serialized) struct PathTracerTests {
    /// A sphere of `radius` round the origin as FaceVertex triangles, normals pointing out.
    static func sphere(radius: Float, rings: Int = 48, segments: Int = 96) -> (vertices: [FaceVertex], indices: [UInt32]) {
        var v: [FaceVertex] = [], idx: [UInt32] = []
        for r in 0...rings {
            let theta = Float(r) / Float(rings) * .pi
            for s in 0...segments {
                let phi = Float(s) / Float(segments) * 2 * .pi
                let n = SIMD3<Float>(sin(theta) * cos(phi), sin(theta) * sin(phi), cos(theta))
                let p = n * radius
                v.append(FaceVertex(px: p.x, py: p.y, pz: p.z, nx: n.x, ny: n.y, nz: n.z, id: 0))
            }
        }
        let row = UInt32(segments + 1)
        for r in 0..<UInt32(rings) {
            for s in 0..<UInt32(segments) {
                let a = r * row + s, b = a + row
                idx += [a, b, a + 1, a + 1, b, b + 1]
            }
        }
        return (v, idx)
    }

    /// A box between `lo` and `hi`, each side its own four corners with the side's outward normal.
    static func box(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> (vertices: [FaceVertex], indices: [UInt32]) {
        var v: [FaceVertex] = [], idx: [UInt32] = []
        for axis in 0..<3 {
            for side in [Float(-1), 1] {
                var n = SIMD3<Float>.zero
                n[axis] = side
                let u = (axis + 1) % 3, w = (axis + 2) % 3
                let base = UInt32(v.count)
                for corner in 0..<4 {
                    var p = SIMD3<Float>.zero
                    p[axis] = side < 0 ? lo[axis] : hi[axis]
                    p[u] = corner & 1 == 0 ? lo[u] : hi[u]
                    p[w] = corner & 2 == 0 ? lo[w] : hi[w]
                    v.append(FaceVertex(px: p.x, py: p.y, pz: p.z, nx: n.x, ny: n.y, nz: n.z, id: 0))
                }
                idx += [base, base + 1, base + 3, base, base + 3, base + 2]
            }
        }
        return (v, idx)
    }

    /// An orthographic camera at `eye` looking at `target`, showing `half` mm either side of the middle.
    static func camera(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>, half: Float) -> PathTracer.Camera {
        let f = simd_normalize(target - eye), s = simd_normalize(simd_cross(f, up)), u = simd_cross(s, f)
        let view = simd_float4x4(columns: (SIMD4(s.x, u.x, -f.x, 0), SIMD4(s.y, u.y, -f.y, 0), SIMD4(s.z, u.z, -f.z, 0),
                                           SIMD4(-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1)))
        let near: Float = 1, far: Float = 1000
        let projection = simd_float4x4(columns: (SIMD4(1 / half, 0, 0, 0), SIMD4(0, 1 / half, 0, 0),
                                                 SIMD4(0, 0, 1 / (near - far), 0), SIMD4(0, 0, near / (near - far), 1)))
        return PathTracer.Camera(invViewProj: (projection * view).inverse, eye: eye, forward: f, right: s, up: u, orthographic: true)
    }

    /// Traces one mesh in an even white room and returns the light of every pixel (rgb, and how much of it is backdrop in a).
    static func trace(_ mesh: (vertices: [FaceVertex], indices: [UInt32]), look: PathTracer.Look, camera: PathTracer.Camera,
                      size: Int = 64, samples: Int = 512, floor: PathTracer.Floor? = nil,
                      keyLight: PathTracer.AreaLight? = nil) throws -> [SIMD4<Float>] {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let tracer = try #require(PathTracer(device: device), "this Mac traces rays")
        let vertices = try #require(mesh.vertices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
        let indices = try #require(mesh.indices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
        tracer.setScene([PathTracer.Piece(vertices: vertices, indices: indices, start: 0, count: mesh.indices.count, look: look)])
        tracer.setEnvironment(id: "white", width: 16, height: 8, pixels: [Float](repeating: 1, count: 16 * 8 * 3), upperOnly: floor != nil)
        var frame = PathTracer.Frame(camera: camera, width: size, height: size, floor: floor)
        frame.keyLight = keyLight
        var done = 0
        while done < samples {
            let n = min(16, samples - done)
            tracer.trace(frame, samples: n, fresh: done == 0)
            done += n
        }
        let light = tracer.radiance()
        try #require(light.count == size * size, "the tracer gave one value per pixel")
        return light
    }

    /// Traces one mesh in an even white room (no floor) and returns the mean light of the pixels within `inner` of the middle.
    static func traceInWhiteRoom(_ mesh: (vertices: [FaceVertex], indices: [UInt32]), look: PathTracer.Look, camera: PathTracer.Camera,
                                 size: Int = 64, samples: Int = 512, inner: Int = 6,
                                 keyLight: PathTracer.AreaLight? = nil) throws -> (middle: SIMD3<Float>, corner: SIMD4<Float>) {
        let light = try trace(mesh, look: look, camera: camera, size: size, samples: samples, keyLight: keyLight)
        var sum = SIMD3<Float>.zero, count: Float = 0
        for y in (size / 2 - inner)..<(size / 2 + inner) {
            for x in (size / 2 - inner)..<(size / 2 + inner) {
                let c = light[y * size + x]
                sum += SIMD3(c.x, c.y, c.z)
                count += 1
            }
        }
        return (sum / count, light[0])
    }

    /// The white furnace: a white diffuse sphere in an even white room sends back exactly the room's light (nothing is lost or made).
    @Test func aWhiteDiffuseSphereInAWhiteRoomIsAsBrightAsTheRoom() throws {
        let camera = Self.camera(eye: SIMD3(0, -100, 0), target: .zero, up: SIMD3(0, 0, 1), half: 12)
        let look = PathTracer.Look(kind: .lambert, color: SIMD3(repeating: 1), roughness: 1)
        let (middle, corner) = try Self.traceInWhiteRoom(Self.sphere(radius: 10), look: look, camera: camera)
        for c in 0..<3 { #expect(abs(middle[c] - 1) < 0.01, "the sphere sends back the room's light: \(middle)") }
        #expect(corner.w > 0.99, "a ray that misses everything is backdrop: \(corner)")
    }

    /// A polished metal sphere seen head-on reflects the room times its reflectance at normal incidence (its colour).
    @Test func aPolishedMetalReflectsItsColourHeadOn() throws {
        let camera = Self.camera(eye: SIMD3(0, -100, 0), target: .zero, up: SIMD3(0, 0, 1), half: 12)
        let f0 = SIMD3<Float>(0.9, 0.6, 0.3)
        let look = PathTracer.Look(kind: .metal, color: f0, roughness: 0)
        let (middle, _) = try Self.traceInWhiteRoom(Self.sphere(radius: 10), look: look, camera: camera, samples: 64, inner: 2)
        for c in 0..<3 { #expect(abs(middle[c] - f0[c]) < 0.01 * f0[c] + 0.003, "the mirror shows F0: \(middle) vs \(f0)") }
    }

    /// A clear glass slab seen straight through, in a white room: the reflections off both faces and the light let through (with the
    /// tint taken on inside, Beer-Lambert) add up as the textbook's slab sums say, with every inner reflection counted.
    @Test func aGlassSlabLetsThroughAndReflectsAsTheSlabFormulaSays() throws {
        let camera = Self.camera(eye: SIMD3(0, 0, 100), target: .zero, up: SIMD3(0, 1, 0), half: 12)
        let thickness: Float = 2
        // A tint of 0.5 over 2 mm: crossing the slab once lets half through.
        let look = PathTracer.Look(kind: .glass, color: SIMD3(repeating: 0.5), roughness: 0, absorption: thickness)
        let (middle, _) = try Self.traceInWhiteRoom(Self.box(SIMD3(-60, -60, -thickness / 2), SIMD3(60, 60, thickness / 2)), look: look,
                                                    camera: camera, samples: 2048, inner: 4)
        let r: Float = 0.04, t: Float = 0.5  // reflectance of one face head-on at n = 1.5, and the slab's inner transmittance
        let denominator = 1 - r * r * t * t
        let reflected = r + (1 - r) * (1 - r) * t * t * r / denominator
        let through = (1 - r) * (1 - r) * t / denominator
        let expected = reflected + through
        for c in 0..<3 { #expect(abs(middle[c] - expected) < 0.015, "slab: \(middle[c]) vs \(expected)") }
    }

    // MARK: the key light

    /// A white diffuse face turned straight at the key light, in the white room: the softbox adds the irradiance it was made for
    /// (albedo / π of it), and takes away the room's light it hides (its projected solid angle of the room), no more and no less.
    @Test func aFaceTurnedToTheKeyLightGetsTheIrradianceItWasMadeFor() throws {
        let camera = Self.camera(eye: SIMD3(0, 0, 100), target: .zero, up: SIMD3(0, 1, 0), half: 24)
        let albedo: Float = 0.8
        let look = PathTracer.Look(kind: .lambert, color: SIMD3(repeating: albedo), roughness: 1)
        let top = Self.box(SIMD3(-40, -40, -10), SIMD3(40, 40, 0))
        let irradiance: Float = 2
        let key = PathTracer.AreaLight.softbox(toward: SIMD3(0, 0, 1), from: .zero, distance: 100, half: 15,
                                               irradiance: SIMD3(repeating: irradiance))
        let (off, _) = try Self.traceInWhiteRoom(top, look: look, camera: camera, inner: 3)
        let (on, _) = try Self.traceInWhiteRoom(top, look: look, camera: camera, inner: 3, keyLight: key)
        let hidden = key.projectedSolidAngle(distance: 100)
        let expected = albedo * (1 - hidden / .pi) + albedo * irradiance / .pi
        for c in 0..<3 { #expect(abs(off[c] - albedo) < 0.01, "without the key, the white room alone: \(off[c])") }
        for c in 0..<3 { #expect(abs(on[c] - expected) < 0.015 * expected, "with it: \(on[c]) vs \(expected)") }
    }

    /// A post on the floor with the key light to one side at 45°: the floor in the post's shadow gets none of the key's light, the
    /// floor out in the open gets it, so with the key on the shadow is clearly darker than the open floor.
    @Test func theFloorInAShadowOfTheKeyLightIsDarker() throws {
        let camera = Self.camera(eye: SIMD3(0, 0, 100), target: .zero, up: SIMD3(0, 1, 0), half: 40)
        let look = PathTracer.Look(kind: .lambert, color: SIMD3(repeating: 0.5), roughness: 1)
        let post = Self.box(SIMD3(-5, -5, 0), SIMD3(5, 5, 20))
        let floor = PathTracer.Floor(color: SIMD3(repeating: 0.6), height: 0, fadeStart: 1000, fadeEnd: 2000)
        let key = PathTracer.AreaLight.softbox(toward: SIMD3(1, 0, 1), from: SIMD3(0, 0, 10), distance: 150, half: 10,
                                               irradiance: SIMD3(repeating: 3))
        // One pixel is a millimetre; the middle row runs along y = 0. The post's shadow falls toward -x, over x = -5 to -25.
        func mean(_ light: [SIMD4<Float>], x: Int) -> Float {
            var sum: Float = 0
            for row in 38..<42 { for col in (x + 40 - 2)..<(x + 40 + 2) { sum += light[row * 80 + col].x } }
            return sum / 16
        }
        let off = try Self.trace(post, look: look, camera: camera, size: 80, samples: 256, floor: floor)
        let on = try Self.trace(post, look: look, camera: camera, size: 80, samples: 256, floor: floor, keyLight: key)
        let shadowOff = mean(off, x: -15), openOff = mean(off, x: 15)
        let shadowOn = mean(on, x: -15), openOn = mean(on, x: 15)
        #expect(openOn - openOff > 0.3, "the open floor is lit by the key: \(openOff) to \(openOn)")
        #expect(shadowOn < openOn * 0.75, "the shadow is darker than the open floor: \(shadowOn) vs \(openOn)")
        #expect(abs(shadowOn - shadowOff) < 0.1 * (openOn - openOff), "the shadow gets none of the key: \(shadowOff) to \(shadowOn)")
    }

    /// A glossy floor mirrors the bodies standing on it, and not the lights: a softbox mirrored in the floor is a blown-out patch
    /// across the picture. Seen at 45° from the front, the floor's mirror image at the middle is a wall, and nearer the camera
    /// (past the wall's top) it would be the softbox.
    @Test func aGlossyFloorMirrorsTheBodiesAndNotTheKeyLight() throws {
        let camera = Self.camera(eye: SIMD3(0, -100, 100), target: .zero, up: SIMD3(0, 0, 1), half: 40)
        let look = PathTracer.Look(kind: .lambert, color: SIMD3(repeating: 0.5), roughness: 1)
        let wall = Self.box(SIMD3(-40, 30, 0), SIMD3(40, 34, 50))
        // From the floor at (0, -40, 0) the mirror image lies along (0, 1, 1), over the wall: the softbox stands right there.
        let toward = simd_normalize(SIMD3<Float>(0, 1, 1))
        let key = PathTracer.AreaLight.softbox(toward: toward, from: SIMD3(0, -40, 0), distance: 150, half: 15, irradiance: SIMD3(repeating: 3))
        func floor(coat: Float) -> PathTracer.Floor {
            PathTracer.Floor(color: SIMD3(repeating: 0.1), height: 0, coat: coat, roughness: 0.05, fadeStart: 1000, fadeEnd: 2000)
        }
        let glossy = try Self.trace(wall, look: look, camera: camera, size: 80, samples: 256, floor: floor(coat: 0.3), keyLight: key)
        let matt = try Self.trace(wall, look: look, camera: camera, size: 80, samples: 256, floor: floor(coat: 0), keyLight: key)
        let brightest = glossy.map(\.x).max() ?? 0
        #expect(brightest < 3, "no pixel shows the softbox (its light is \(key.radiance.x)): the brightest is \(brightest)")
        func middle(_ light: [SIMD4<Float>]) -> Float {
            var sum: Float = 0
            for row in 38..<42 { for col in 38..<42 { sum += light[row * 80 + col].x } }
            return sum / 16
        }
        #expect(middle(glossy) > middle(matt) * 1.2, "the wall shows in the glossy floor: \(middle(glossy)) vs \(middle(matt)) matt")
    }

    /// The softbox's light is set by the irradiance it gives: a bigger one (softer shadows) is dimmer per square millimetre, by its
    /// projected solid angle, and a face turned to it gets the same either way.
    @Test func aSoftboxIsAsBrightAsItsIrradianceAsks() {
        let small = PathTracer.AreaLight.softbox(toward: SIMD3(0, -1, 1), from: .zero, distance: 200, half: 10, irradiance: SIMD3(repeating: 1))
        let large = PathTracer.AreaLight.softbox(toward: SIMD3(0, -1, 1), from: .zero, distance: 200, half: 80, irradiance: SIMD3(repeating: 1))
        #expect(abs(small.radiance.x * small.projectedSolidAngle(distance: 200) - 1) < 1e-4)
        #expect(abs(large.radiance.x * large.projectedSolidAngle(distance: 200) - 1) < 1e-4)
        #expect(large.radiance.x < small.radiance.x / 30, "spread over 64 times the area: \(small.radiance.x) vs \(large.radiance.x)")
        let n = simd_normalize(simd_cross(small.halfU, small.halfV))
        #expect(simd_distance(n, -simd_normalize(SIMD3<Float>(0, -1, 1))) < 1e-5, "it faces the part")
        #expect(simd_distance(small.center, simd_normalize(SIMD3<Float>(0, -1, 1)) * 200) < 1e-3)
    }
}

/// When the Ray Traced quality traces and when it draws the raster picture, with a clock the test turns.
@Suite struct TraceProgressTests {
    @Test func movingShowsRasterStillTracesAndAChangeStartsOver() {
        var p = TraceProgress<Int>()
        p.target = 8
        #expect(p.step(1, now: 0) == .raster(again: 0.15), "a new view draws raster first")
        guard case .raster(let again) = p.step(1, now: 0.05) else { Issue.record("still settling"); return }
        #expect(abs(again - 0.1) < 1e-9, "and asks again once 150 ms have passed")
        #expect(p.step(1, now: 0.16) == .trace(fresh: true), "still for 150 ms: tracing starts afresh")
        p.added(1)
        #expect(p.step(1, now: 0.2) == .trace(fresh: false), "and goes on adding samples")
        p.added(4)
        #expect(p.samples == 5)
        #expect(p.step(2, now: 0.21) == .raster(again: 0.15), "a change goes back to raster at once")
        #expect(p.samples == 0, "and starts the count over")
        #expect(p.step(2, now: 0.3) == .raster(again: 0.15 - 0.09), "still settling after the change")
        #expect(p.step(2, now: 0.4) == .trace(fresh: true))
        p.added(8)
        #expect(p.step(2, now: 0.5) == .done, "the target reached: finished")
        #expect(p.isFinished)
        #expect(p.step(2, now: 9) == .done, "and it stays finished, asking for nothing, while nothing changes")
    }

    @Test func aTimeBudgetEndsRefiningToo() {
        var p = TraceProgress<Int>()
        p.target = 1_000_000
        p.budget = 1
        _ = p.step(7, now: 0)
        #expect(p.step(7, now: 0.2) == .trace(fresh: true))
        p.added(3)
        #expect(p.step(7, now: 0.9) == .trace(fresh: false))
        p.added(3)
        #expect(p.step(7, now: 1.3) == .done, "a second of tracing is the budget")
    }

    @Test func framesTakeAsManySamplesAsFitTheirTime() {
        var p = TraceProgress<Int>()
        p.target = 100
        p.frameBudget = 0.03
        #expect(p.samplesForNextFrame(secondsPerSample: nil) == 1, "the first traced frame comes as soon as it can")
        #expect(p.samplesForNextFrame(secondsPerSample: 0.005) == 6)
        #expect(p.samplesForNextFrame(secondsPerSample: 0.0001) == 16, "at most 16 a frame")
        #expect(p.samplesForNextFrame(secondsPerSample: 1) == 1, "at least one")
        _ = p.step(1, now: 0)
        _ = p.step(1, now: 1)
        p.added(97)
        #expect(p.samplesForNextFrame(secondsPerSample: 0.0001) == 3, "never past the target")
    }

    @Test func aPictureTracedForExportIsShownWithoutTracingAgain() {
        var p = TraceProgress<Int>()
        p.target = 512
        p.adopt(3, samples: 1024, now: 5)
        #expect(p.step(3, now: 5.01) == .done)
        #expect(p.step(4, now: 5.02) == .raster(again: 0.15), "another view still starts over")
    }
}

/// The Render view with the Ray Traced quality, drawn as the app draws it.
@Suite(.serialized) @MainActor struct RayTracedRenderTests {
    private func loaded() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [
            Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "30 mm"))),
            Feature(id: "c", name: "Cylinder1", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "90 mm", height: "30", diameter: "20"))),
        ]
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        return model
    }

    private func pixel(of p: SIMD3<Float>, _ picture: RenderViewTests.Picture, _ renderer: Renderer, _ view: ViewportMTKView) -> (x: Int, y: Int) {
        let q = renderer.camera.project(p, viewSize: view.bounds.size)!
        let scale = CGFloat(picture.width) / view.bounds.width
        return (Int(q.x * scale), Int(q.y * scale))
    }

    private static func luma(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)) }

    /// Ray Traced is not Studio drawn again: the picture differs, the floor is darker right at the foot of the box than out in the open
    /// (a contact shadow, from the box hiding half the sky there), and the open floor and the backdrop stay as Studio has them, so
    /// switching between the two does not jump.
    @Test func rayTracedDiffersFromStudioAndHasAContactShadow() async throws {
        let model = try await loaded()
        var studio = RenderSettings.fresh
        studio.noise = 0
        var traced = studio
        traced.apply(RenderSettings.Quality.rayTraced)
        traced.noise = 0
        let views = RenderViewTests()
        let (raster, _, _) = try await views.render(model, name: "traced-studio", settings: studio)
        let (picture, renderer, view) = try await views.render(model, name: "traced", settings: traced, traceSamples: 256)
        let tracer = try #require(renderer.pathTracer, "the Ray Traced quality made a path tracer")
        #expect(tracer.sampleCount >= 256, "the picture is the traced one: \(tracer.sampleCount) samples")
        var difference: Float = 0
        for i in stride(from: 0, to: picture.bgra.count, by: 4) {
            for c in 0..<3 { difference += abs(Float(picture.bgra[i + c]) - Float(raster.bgra[i + c])) }
        }
        difference /= Float(picture.bgra.count / 4 * 3) * 255
        #expect(difference > 0.01, "Ray Traced differs from Studio: \(difference)")
        // The box stands from (0, 0) to (60, 40). Right in front of its middle, a millimetre out, against 40 mm out. The key light
        // shines on that side of the box by default, filling in the darkening there, so the room's own contact shadow is looked
        // for without it (the key light's shadows have their own tests).
        var unkeyed = traced
        unkeyed.keyLight = false
        let (sky, _, _) = try await views.render(model, name: "traced-no-key", settings: unkeyed, traceSamples: 256)
        let foot = pixel(of: SIMD3(30, -1, 0), picture, renderer, view)
        let open = pixel(of: SIMD3(30, -40, 0), picture, renderer, view)
        let skyFoot = Self.luma(sky.color(foot.x, foot.y)), skyOpen = Self.luma(sky.color(open.x, open.y))
        #expect(skyFoot < skyOpen * 0.85, "the floor at the foot of the box is darker: \(skyFoot) vs \(skyOpen)")
        let inOpen = Self.luma(picture.color(open.x, open.y))
        let openStudio = Self.luma(raster.color(open.x, open.y))
        #expect(abs(inOpen - openStudio) < 0.08, "the open floor is as bright as in Studio: \(inOpen) vs \(openStudio)")
        let corner = Self.luma(picture.color(2, 2)), cornerStudio = Self.luma(raster.color(2, 2))
        #expect(abs(corner - cornerStudio) < 0.03, "the backdrop is Studio's: \(corner) vs \(cornerStudio)")
        // Finished: another frame of the same view traces nothing more, and no frame is asked for.
        let passes = tracer.passCount
        renderer.traceExport = nil
        view.draw(view.bounds)
        #expect(tracer.passCount == passes, "a finished picture sends the GPU no more work")
        #expect(!renderer.traceRedrawPending, "and asks for no more frames")
    }

    /// A traced picture gets no film grain laid over it: grain over a picture that is still gathering samples reads as noise that
    /// never clears. So the Grain setting changes nothing in it.
    @Test func aTracedPictureHasNoGrainOverIt() async throws {
        let model = try await loaded()
        var clean = RenderSettings.fresh
        clean.apply(RenderSettings.Quality.rayTraced)
        clean.noise = 0
        var grainy = clean
        grainy.noise = 1
        let views = RenderViewTests()
        let size = NSSize(width: 200, height: 140)
        let (a, _, _) = try await views.render(model, name: "traced-clean", settings: clean, size: size, traceSamples: 256)
        let (b, _, _) = try await views.render(model, name: "traced-grain", settings: grainy, size: size, traceSamples: 256)
        var difference: Float = 0
        for i in stride(from: 0, to: a.bgra.count, by: 4) { for c in 0..<3 { difference += abs(Float(a.bgra[i + c]) - Float(b.bgra[i + c])) } }
        difference /= Float(a.bgra.count / 4 * 3)
        #expect(difference < 1, "with Grain at 100% the traced picture differs by \(difference) levels on average")
    }

    /// Ray Traced sets no glow: over a traced picture, whose plastic is as bright as the light makes it, the glow lifted the whole
    /// part into a haze. Studio keeps its glow. Settings kept at the Ray Traced quality of before (with Studio's glow) follow, so
    /// the toolbar still marks them Ray Traced; a glow set by hand stays.
    @Test func rayTracedSetsNoGlowAndSettingsKeptAtItFollow() throws {
        var traced = RenderSettings.fresh
        traced.apply(RenderSettings.Quality.rayTraced)
        #expect(traced.bloom == 0 && traced.matchingQuality == .rayTraced)
        var studio = RenderSettings.fresh
        studio.apply(RenderSettings.Quality.studio)
        #expect(studio.bloom == 0.25 && studio.matchingQuality == .studio)
        var kept = studio
        kept.rayTraced = true
        kept.version = 2
        let back = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(kept))
        #expect(back.bloom == 0 && back.matchingQuality == .rayTraced && back.version == RenderSettings.currentVersion)
        kept.bloom = 0.6
        let own = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(kept))
        #expect(own.bloom == 0.6 && own.matchingQuality == nil, "a glow set by hand is kept")
    }

    /// In the view, as the app draws it (no export): raster while it moves, then traced in place frame after frame once it has
    /// been still, up to the target, and then nothing more for the GPU.
    @Test func aStillViewRefinesInPlaceAndThenStops() async throws {
        let model = try await loaded()
        var traced = RenderSettings.fresh
        traced.apply(RenderSettings.Quality.rayTraced)
        let (_, renderer, view) = try await RenderViewTests().render(model, name: "traced-live", settings: traced,
                                                                     size: NSSize(width: 200, height: 140), traceSamples: 1)
        let tracer = try #require(renderer.pathTracer)
        renderer.traceExport = nil
        var now = 100.0
        renderer.traceClock = { now }
        renderer.camera.yaw += 0.05
        view.draw(view.bounds)
        let moved = tracer.passCount
        #expect(renderer.traceRedrawPending, "a moved view asks to be drawn again")
        now += 0.05
        view.draw(view.bounds)
        #expect(tracer.passCount == moved, "not yet still long enough: the raster picture, nothing traced")
        for _ in 0..<2000 where renderer.traceRedrawPending {
            now += 0.2
            view.draw(view.bounds)
            tracer.waitUntilDone()
        }
        #expect(tracer.sampleCount >= renderer.traceProgress.target, "traced to the target: \(tracer.sampleCount) samples")
        let passes = tracer.passCount
        view.draw(view.bounds)
        #expect(tracer.passCount == passes && !renderer.traceRedrawPending, "then the GPU is left alone")
    }

    /// The toolbar's count, as the app drives the view: the view paused and drawn only when it is marked for display (as AppKit's
    /// display cycle does, once a screen refresh), with the real clock. While it refines, the count shown keeps up with the samples
    /// traced (a few times a second), and once finished it shows the finished picture's count, not "Refining…".
    @Test func theToolbarCountKeepsUpWhileTheViewRefines() async throws {
        let model = try await loaded()
        var traced = RenderSettings.fresh
        traced.apply(RenderSettings.Quality.rayTraced)
        // Large enough that refining takes a few seconds, so the count has time to be shown several times on the way.
        let (_, renderer, view) = try await RenderViewTests().render(model, name: "traced-count", settings: traced,
                                                                     size: NSSize(width: 600, height: 420), traceSamples: 1)
        let tracer = try #require(renderer.pathTracer)
        renderer.traceExport = nil
        let status = TraceStatus()
        renderer.traceStatus = status
        // As ViewportView sets it up: drawn on demand, never by a timer of its own.
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.camera.yaw += 0.05
        view.needsDisplay = true
        var shownWhileRefining: Set<Int> = []
        // Done only once the moved view has started refining: before its first frame is drawn nothing is pending yet, and
        // the count of the picture from before the move (1) looked finished when the tests alongside delayed that frame.
        var refining = false
        let start = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - start < 120 {
            // One screen refresh: AppKit draws the views marked for display, and only those.
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(16))
            if status.refining { refining = true }
            if status.refining && status.samples > 0 { shownWhileRefining.insert(status.samples) }
            if refining && !renderer.traceRedrawPending && tracer.sampleCount > 0 { break }
        }
        #expect(tracer.sampleCount >= renderer.traceProgress.target, "the view kept drawing until it was traced to the target: \(tracer.sampleCount)")
        #expect(shownWhileRefining.count >= 2, "the count moved on while refining: it showed \(shownWhileRefining.sorted())")
        #expect(!status.refining && status.samples == tracer.sampleCount,
                "finished, the toolbar shows the picture's \(tracer.sampleCount) samples: it shows \(status.samples), refining \(status.refining)")
        withExtendedLifetime(window) {}
    }

    /// A picture whose time ran out before its samples did is finished too: the toolbar must not go on saying "Refining…".
    @Test func aPictureFinishedByItsTimeIsShownFinished() async throws {
        let model = try await loaded()
        var traced = RenderSettings.fresh
        traced.apply(RenderSettings.Quality.rayTraced)
        let (_, renderer, view) = try await RenderViewTests().render(model, name: "traced-budget", settings: traced,
                                                                     size: NSSize(width: 200, height: 140), traceSamples: 1)
        let tracer = try #require(renderer.pathTracer)
        renderer.traceExport = nil
        let status = TraceStatus()
        renderer.traceStatus = status
        var now = 100.0
        renderer.traceClock = { now }
        renderer.camera.yaw += 0.05
        view.draw(view.bounds)
        now += 0.2
        view.draw(view.bounds)
        tracer.waitUntilDone()
        #expect(tracer.sampleCount > 0 && tracer.sampleCount < renderer.traceProgress.target, "one pass traced: \(tracer.sampleCount)")
        now += 31  // past the 30 s a picture may take
        view.draw(view.bounds)
        #expect(!renderer.traceRedrawPending, "the time is up: no more frames")
        #expect(!status.refining && status.samples == tracer.sampleCount,
                "shown finished with \(tracer.sampleCount) samples: shows \(status.samples), refining \(status.refining)")
    }

    /// DIM-83: at Ray Traced the export's Quality did nothing; Standard is the quick one there too.
    @Test func aStandardExportAtRayTracedTakesFewerSamples() async throws {
        let model = try await loaded()
        var traced = RenderSettings.fresh
        traced.apply(RenderSettings.Quality.rayTraced)
        let (_, renderer, view) = try await RenderViewTests().render(model, name: "traced-standard-export", settings: traced,
                                                                     size: NSSize(width: 160, height: 112), traceSamples: 16)
        _ = try #require(await view.exportImage(.png, transparent: false, frames: RenderSettings.ExportQuality.standard.frames))
        let tracer = try #require(renderer.pathTracer)
        #expect(tracer.sampleCount < Renderer.exportTraceSamples, "\(tracer.sampleCount) samples")
    }

    /// An export at Ray Traced is traced to the end: two exports, each with its own samples, come out all but the same.
    @Test func anExportAtRayTracedIsConverged() async throws {
        let model = try await loaded()
        var traced = RenderSettings.fresh
        traced.apply(RenderSettings.Quality.rayTraced)
        traced.noise = 0
        let (_, renderer, view) = try await RenderViewTests().render(model, name: "traced-export-view", settings: traced,
                                                                     size: NSSize(width: 400, height: 280), traceSamples: 16)
        let first = try #require(await view.exportImage(.png, transparent: false, frames: traced.exportQuality.frames))
        let tracer = try #require(renderer.pathTracer)
        #expect(tracer.sampleCount >= Renderer.exportTraceSamples, "the export is traced to \(Renderer.exportTraceSamples) samples")
        let second = try #require(await view.exportImage(.png, transparent: false, frames: traced.exportQuality.frames))
        if let dir = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] {
            try first.write(to: URL(fileURLWithPath: dir + "/traced-export-1.png"))
            try second.write(to: URL(fileURLWithPath: dir + "/traced-export-2.png"))
        }
        let a = try #require(NSBitmapImageRep(data: first)), b = try #require(NSBitmapImageRep(data: second))
        #expect(a.pixelsWide == b.pixelsWide && a.pixelsHigh == b.pixelsHigh)
        var total = 0, worst = 0, changed = 0
        var pa = [Int](repeating: 0, count: 5), pb = [Int](repeating: 0, count: 5)
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide {
                a.getPixel(&pa, atX: x, y: y)
                b.getPixel(&pb, atX: x, y: y)
                for c in 0..<3 {
                    let d = abs(pa[c] - pb[c])
                    total += d
                    worst = max(worst, d)
                    if d > 0 { changed += 1 }
                }
            }
        }
        let mean = Double(total) / Double(a.pixelsWide * a.pixelsHigh * 3)
        #expect(changed > 0, "the two exports are independent estimates (their own samples)")
        #expect(mean < 1.0, "converged: the two differ by \(mean) levels on average (worst \(worst))")
    }
}

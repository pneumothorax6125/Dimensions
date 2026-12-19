// The Render view's photographed rooms: reading Radiance .hdr files, baking one on the GPU into the light the shaders read, the
// settings that choose and turn it, and what it does to a metal body.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Metal
import Testing
import simd
@testable import SimplMaker

@Suite(.serialized) @MainActor struct HDRIEnvironmentTests {
    // MARK: reading .hdr

    /// A Radiance file of the given RGBE pixels (rows from the top). With `encoded`, each channel of a scanline is written as one
    /// run when all its bytes are the same and as one literal stretch when not, so both kinds of run are read.
    private func radiance(width: Int, height: Int, encoded: Bool, pixel: (Int, Int) -> [UInt8]) -> Data {
        var d = Data("#?RADIANCE\nFORMAT=32-bit_rle_rgbe\nEXPOSURE=1.0\n\n-Y \(height) +X \(width)\n".utf8)
        for y in 0..<height {
            let row = (0..<width).map { pixel($0, y) }
            if encoded {
                d += [2, 2, UInt8(width >> 8), UInt8(width & 255)]
                for c in 0..<4 {
                    let bytes = row.map { $0[c] }
                    if Set(bytes).count == 1 { d += [UInt8(128 + width), bytes[0]] } else { d += [UInt8(width)] + bytes }
                }
            } else {
                for p in row { d += p }
            }
        }
        return d
    }

    @Test func aRunLengthEncodedHDRDecodesToTheKnownPixel() throws {
        // Red varies along a row (a literal stretch), green per row, blue and the exponent are the same everywhere (runs).
        let data = radiance(width: 16, height: 2, encoded: true) { x, y in [UInt8(x * 16), UInt8(y * 100), 32, 129] }
        let image = try RadianceHDR.decode(data)
        #expect(image.width == 16 && image.height == 2)
        // RGBE (48, 100, 32, 129): each mantissa times 2^(129 - 136).
        #expect(image.pixel(3, 1) == SIMD3(0.375, 0.78125, 0.25))
        #expect(image.pixel(15, 0) == SIMD3(240.0 / 128, 0, 0.25))
    }

    @Test func aFlatHDRDecodesAndAZeroExponentIsBlack() throws {
        // Narrower than 8 pixels a scanline cannot be run-length encoded.
        let data = radiance(width: 4, height: 3, encoded: false) { x, y in x == 2 && y == 1 ? [200, 200, 200, 0] : [128, 64, 32, 130] }
        let image = try RadianceHDR.decode(data)
        #expect(image.pixel(0, 0) == SIMD3(2, 1, 0.5))
        #expect(image.pixel(2, 1) == .zero, "an exponent of 0 is black, whatever the mantissas")
    }

    @Test func somethingElseIsNotTakenForAnHDR() {
        #expect(throws: RadianceHDR.DecodeError.notRadiance) { try RadianceHDR.decode(Data("P6\n1 1\n255\n".utf8)) }
    }

    @Test func everyBundledHDRIReads() throws {
        for environment in RenderSettings.Environment.photographed {
            let asset = try #require(environment.hdri)
            let image = try #require(HDRILibrary.image(asset.file), "\(asset.file) is bundled and reads")
            #expect(image.width == 1024 && image.height == 512)
            #expect(image.pixels.allSatisfy { $0.isFinite && $0 >= 0 })
            #expect(image.pixels.max()! > 1, "\(asset.file) has lights brighter than white")
        }
    }

    // MARK: baking

    private func baker() throws -> EnvironmentBaker {
        let device = try #require(MTLCreateSystemDefaultDevice())
        return try #require(EnvironmentBaker(device: device))
    }

    /// A picture of the given light in every direction.
    private func picture(width: Int, height: Int, _ light: (SIMD3<Float>) -> SIMD3<Float>) -> HDRImage {
        var pixels = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let c = light(EnvironmentLight.direction(u: (Float(x) + 0.5) / Float(width), v: (Float(y) + 0.5) / Float(height)))
                let i = (y * width + x) * 3
                pixels[i] = c.x; pixels[i + 1] = c.y; pixels[i + 2] = c.z
            }
        }
        return HDRImage(width: width, height: height, pixels: pixels)
    }

    @Test func theIrradianceOfAConstantEnvironmentIsItsColour() throws {
        let colour = SIMD3<Float>(0.8, 0.5, 0.2)
        let light = try #require(try baker().bake(picture(width: 256, height: 128) { _ in colour }, file: "constant"))
        #expect(light.keyLight == .zero, "nothing stands out of an even room, so there is no key")
        #expect(simd_distance(light.ambient(SIMD3(0, 0, 1)), colour) < 0.01, "a face turned up sees all of the upper half")
        // With a floor of the same colour below, every face sees the same light all round: the colour itself.
        for n in [SIMD3<Float>(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, -1, 0), simd_normalize(SIMD3<Float>(1, 1, 1)), SIMD3(0, 0, -1)] {
            let e = light.diffuse(n, floor: colour)
            #expect(simd_distance(e, colour) < 0.01, "toward \(n): \(e)")
        }
    }

    @Test func thePrefilteredCubesSharpestLevelIsThePictureItself() throws {
        // A smooth room whose colour tells the direction: a face or axis turned the wrong way shows as the wrong colour.
        func room(_ d: SIMD3<Float>) -> SIMD3<Float> { (SIMD3(repeating: 0.6) + 0.4 * d) * 2 }
        let b = try baker()
        let light = try #require(b.bake(picture(width: 512, height: 256, room), file: "gradient"))
        var directions: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1)]
        var seed: UInt64 = 12345
        func random() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) * 2 - 1 }
        while directions.count < 200 {
            let d = SIMD3(random(), random(), random())
            if simd_length(d) > 0.1 && simd_length(d) <= 1 { directions.append(simd_normalize(d)) }
        }
        let seen = b.sample(light, directions: directions, level: 0)
        #expect(seen.count == directions.count)
        let worst = zip(directions, seen).map { simd_distance(room($0), $1) }.max() ?? .infinity
        #expect(worst < 0.03, "mip 0 is the picture: worst difference \(worst)")
        // The roughest level is the picture blurred: a direction sees a mix of its neighbours, closer to the room's average.
        let rough = b.sample(light, directions: [SIMD3(0, 0, 1)], level: Float(EnvironmentBaker.levels - 1))
        #expect(rough.first.map { $0.z < room(SIMD3(0, 0, 1)).z - 0.05 } == true, "the roughest level is blurred: \(rough)")
    }

    @Test func theBundledStudioHasAKeyAboveTheFloorAndIsScaledToTheDrawnStudio() throws {
        let asset = try #require(RenderSettings.Environment.softboxStudio.hdri)
        let image = try #require(HDRILibrary.image(asset.file))
        let b = try baker()
        let light = try #require(b.bake(image, file: asset.file))
        // What each bundled room bakes to, for looking at: the time it takes, and how its light splits between key and the rest.
        for environment in RenderSettings.Environment.photographed {
            let file = try #require(environment.hdri).file
            let picture = try #require(HDRILibrary.image(file))
            let l = try #require(b.bake(picture, file: file))
            let k = l.normalisation
            func lum(_ c: SIMD3<Float>) -> String { String(format: "%.2f", simd_dot(c * k, SIMD3(0.2126, 0.7152, 0.0722))) }
            print("HDRI-BAKE \(file): \(String(format: "%.1f", l.seconds * 1000)) ms in all, \(String(format: "%.1f", l.gpuSeconds * 1000)) ms on the GPU;"
                  + " key at \(l.keyDirection) of \(lum(l.keyLight)), up \(lum(l.ambient(SIMD3(0, 0, 1)))), sides"
                  + " \(lum(l.ambient(SIMD3(1, 0, 0)))) \(lum(l.ambient(SIMD3(-1, 0, 0)))) \(lum(l.ambient(SIMD3(0, 1, 0)))) \(lum(l.ambient(SIMD3(0, -1, 0))))")
        }
        #expect(simd_reduce_max(light.keyLight) > 0, "a studio's softbox stands out as the key")
        #expect(light.keyDirection.z > 0, "and it is above the floor")
        let up = (light.ambient(SIMD3(0, 0, 1)) + light.keyLight * max(light.keyDirection.z, 0)) * light.normalisation
        #expect(abs(simd_dot(up, SIMD3(0.2126, 0.7152, 0.0722)) - EnvironmentBaker.upLight) < 0.01)
        let shadow = light.keyDirection(turned: 90)
        #expect(shadow.z >= sin(Float(15) * .pi / 180) - 1e-4 && shadow.z <= sin(Float(75) * .pi / 180) + 1e-4)
    }

    // MARK: settings

    @Test func theHDRISettingsAreKeptAndOlderSettingsLoadWithTheirDefaults() throws {
        var s = RenderSettings.fresh
        #expect(s.environment == .softboxStudio && s.usesHDRI, "the Studio quality is lit by a photographed studio")
        s.environment = .warmStudio
        s.environmentRotation = 135
        s.environmentIntensity = 1.4
        let back = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(s))
        #expect(back.environment == .warmStudio && back.environmentRotation == 135 && back.environmentIntensity == 1.4)
        let old = try JSONDecoder().decode(RenderSettings.self, from: Data(#"{"floor":"sand","environment":"sunset"}"#.utf8))
        #expect(old.environment == .sunset && old.environmentRotation == 0 && old.environmentIntensity == 1)
        // A room from a newer version is not known here: the rest of the settings still load.
        let newer = try JSONDecoder().decode(RenderSettings.self, from: Data(#"{"floor":"sand","environment":"moonBase"}"#.utf8))
        #expect(newer.floor == .sand && newer.environment == RenderSettings().environment)
        var fast = RenderSettings.fresh
        fast.apply(RenderSettings.Quality.fast)
        #expect(!fast.usesHDRI, "the Fast quality draws the room instead")
    }

    /// Settings saved before the photographed rooms came kept the drawn Studio room, the default then, so Studio and Ray Traced never
    /// showed the photographed light. They load with the photographed studio; everything the user chose stays as it was (the slate
    /// floor is a swatch picked by hand, never a default, so it stays too).
    @Test func settingsSavedBeforeThePhotographedRoomsLoadWithThePhotographedStudio() throws {
        let saved = ##"{"direction":-100,"showMeter":false,"customFloor":"#9EBD9E","reflectionBlur":0.45,"environmentIntensity":1,"noise":0.1,"finish":0.5,"brightness":0.5,"softness":0.85,"physicalLight":true,"exportQuality":"high","shadows":true,"softbox":0.35,"showEdges":false,"environmentRotation":0,"refraction":true,"vignette":0.2,"bloom":0.25,"occlusionRadius":0.5,"ambient":0.7,"exposure":0,"reflection":0.35,"height":65,"depthOfField":0.7,"contactShadows":0.6,"occlusion":0.6,"rayTraced":true,"floor":"slate","printedLook":true,"environment":"studio"}"##
        let s = try JSONDecoder().decode(RenderSettings.self, from: Data(saved.utf8))
        #expect(s.environment == RenderSettings.fresh.environment && s.usesHDRI, "the drawn default room became the photographed studio: \(s.environment)")
        #expect(s.floor == .slate, "a floor picked by hand is kept")
        #expect(s.printedLook && s.rayTraced && s.depthOfField == 0.7 && s.brightness == 0.5, "the user's other choices are kept")
        #expect(s.matchingQuality == .rayTraced, "and the quality is still Ray Traced")
        // Saved again, it stays: and a drawn studio picked on purpose in this version is not taken away.
        var chosen = RenderSettings.fresh
        chosen.environment = .studio
        let back = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(chosen))
        #expect(back.environment == .studio, "a drawn room chosen now is kept")
    }

    /// The key light's settings are kept between launches, start on (with Strength 1 and Softness at half) in settings kept by an
    /// older version, and are not part of a quality preset.
    @Test func theKeyLightSettingsAreKept() throws {
        var s = RenderSettings.fresh
        s.apply(RenderSettings.Quality.rayTraced)
        #expect(s.keyLight && s.keyLightStrength == 1 && s.keyLightSoftness == 0.5 && s.tracesKeyLight)
        s.keyLight = false
        s.keyLightStrength = 1.6
        s.keyLightSoftness = 0.2
        #expect(s.matchingQuality == .rayTraced, "changing the key light does not leave the quality preset")
        let back = try JSONDecoder().decode(RenderSettings.self, from: JSONEncoder().encode(s))
        #expect(!back.keyLight && back.keyLightStrength == 1.6 && back.keyLightSoftness == 0.2)
        let old = try JSONDecoder().decode(RenderSettings.self, from: Data(#"{"floor":"sand","rayTraced":true}"#.utf8))
        #expect(old.keyLight && old.keyLightStrength == 1 && old.keyLightSoftness == 0.5)
        var studio = RenderSettings.fresh
        studio.apply(RenderSettings.Quality.studio)
        #expect(!studio.tracesKeyLight, "only the traced picture has it")
    }

    /// Only for timing (RENDER_TIMING=1): GPU time per frame of the Studio quality in the drawn and a photographed studio, and
    /// how long the renderer took to bake the photographed one.
    @Test func timeTheDrawnAndPhotographedStudios() async throws {
        guard ProcessInfo.processInfo.environment["RENDER_TIMING"] != nil else { return }
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "30 mm")))]
        let model = DocumentModel(document: d)
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        for room in [RenderSettings.Environment.studio, .softboxStudio] {
            var s = RenderSettings.fresh
            s.environment = room
            let (_, renderer, view) = try await RenderViewTests().render(model, name: "timing-\(room.rawValue)", settings: s,
                                                                       orthographic: false, materials: [4])
            var times: [Double] = []
            for _ in 0..<15 {
                view.draw(view.bounds)
                try await Task.sleep(for: .milliseconds(60))
                times.append(renderer.lastGPUSeconds * 1000)
            }
            let bake = renderer.environmentLight.map { String(format: ", baked in %.1f ms (%.1f ms GPU)", $0.seconds * 1000, $0.gpuSeconds * 1000) } ?? ""
            print("HDRI-TIMING \(room.rawValue): median \(String(format: "%.2f", times.sorted()[times.count / 2])) ms per frame (800x560 view)\(bake)")
        }
    }

    // MARK: the picture

    @Test func anHDRIChangesWhatAMetalBodyReflectsAndTurnsWithTheRoom() async throws {
        var d = CADDocument()
        d.features = [
            Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "30 mm"))),
            Feature(id: "c", name: "Cylinder1", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "90 mm", height: "30", diameter: "20"))),
        ]
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        let views = RenderViewTests()
        var settings = RenderSettings.fresh
        settings.noise = 0
        settings.vignette = 0
        settings.bloom = 0
        let silver = SIMD4<Float>(0.9, 0.9, 0.92, 1)
        // Points on the box's top and on its two sides that face the camera.
        let spots: [SIMD3<Float>] = [SIMD3(20, 20, 30), SIMD3(40, 10, 30), SIMD3(30, 0, 15), SIMD3(15, 0, 22), SIMD3(60, 20, 15), SIMD3(60, 30, 8)]
        func shot(_ environment: RenderSettings.Environment, turned: Double = 0) async throws -> [SIMD3<Float>] {
            var s = settings
            s.environment = environment
            s.environmentRotation = turned
            let (picture, renderer, view) = try await views.render(model, name: "hdri-metal-\(environment.rawValue)-\(Int(turned))", settings: s,
                                                                   orthographic: false, materials: [1, 1], colors: [silver, silver])
            return spots.map { p in
                let q = renderer.camera.project(p, viewSize: view.bounds.size)!
                let scale = CGFloat(picture.width) / view.bounds.width
                return picture.color(Int(q.x * scale), Int(q.y * scale))
            }
        }
        func difference(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float { zip(a, b).map { simd_distance($0, $1) }.reduce(0, +) / Float(a.count) }
        let drawn = try await shot(.studio)
        let photographed = try await shot(.softboxStudio)
        let turned = try await shot(.softboxStudio, turned: 180)
        #expect(difference(drawn, photographed) > 0.06, "the metal reflects the photographed studio, not the drawn one: \(drawn) vs \(photographed)")
        #expect(difference(photographed, turned) > 0.04, "turning the room turns what the metal reflects: \(photographed) vs \(turned)")
    }
}

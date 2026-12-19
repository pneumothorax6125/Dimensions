// The Ray Traced denoiser: an early, grainy picture is cleaned up to near the finished one, and a finished picture is left alone.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import Metal
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) struct TraceDenoiserTests {
    static let size = 96

    /// A grey plastic sphere on a floor under a softbox, seen from in front and above: soft shadow, a silhouette against the
    /// backdrop, a contact edge with the floor. Returns the raw light per pixel and the denoised light.
    static func render(samples: Int, seed: UInt32) throws -> (raw: [SIMD4<Float>], denoised: [SIMD4<Float>]) {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let tracer = try #require(PathTracer(device: device), "this Mac traces rays")
        let mesh = PathTracerTests.sphere(radius: 10)
        let vertices = try #require(mesh.vertices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
        let indices = try #require(mesh.indices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
        let look = PathTracer.Look(kind: .plastic, color: SIMD3(repeating: 0.6), roughness: 0.5)
        tracer.setScene([PathTracer.Piece(vertices: vertices, indices: indices, start: 0, count: mesh.indices.count, look: look)])
        tracer.setEnvironment(id: "white", width: 16, height: 8, pixels: [Float](repeating: 0.6, count: 16 * 8 * 3), upperOnly: true)
        let camera = PathTracerTests.camera(eye: SIMD3(0, -100, 45), target: SIMD3(0, 0, -4), up: SIMD3(0, 0, 1), half: 18)
        var frame = PathTracer.Frame(camera: camera, width: size, height: size,
                                     floor: PathTracer.Floor(color: SIMD3(repeating: 0.5), height: -10))
        frame.keyLight = .softbox(toward: SIMD3(-1, -1, 2), from: .zero, distance: 80, half: 12, irradiance: SIMD3(repeating: 2))
        frame.seed = seed
        var done = 0
        while done < samples {
            let n = min(16, samples - done)
            tracer.trace(frame, samples: n, fresh: done == 0)
            done += n
        }
        let raw = tracer.radiance(), denoised = tracer.denoisedRadiance()
        try #require(raw.count == size * size && denoised.count == size * size)
        return (raw, denoised)
    }

    /// The root mean square difference from `reference` over the pixels that show the scene (not the backdrop), each channel held to
    /// at most 4 so a firefly or two does not decide it.
    static func error(_ picture: [SIMD4<Float>], _ reference: [SIMD4<Float>]) -> Float {
        var sum: Float = 0, count: Float = 0
        for (p, r) in zip(picture, reference) where r.w < 0.5 {
            let d = simd_min(SIMD3(p.x, p.y, p.z), SIMD3(repeating: 4)) - simd_min(SIMD3(r.x, r.y, r.z), SIMD3(repeating: 4))
            sum += simd_dot(d, d) / 3
            count += 1
        }
        return (sum / max(count, 1)).squareRoot()
    }

    @Test func anEarlyPictureIsMuchCloserToTheFinishedOneDenoised() throws {
        let reference = try Self.render(samples: 1024, seed: 1).raw
        let early = try Self.render(samples: 8, seed: 2)
        let raw = Self.error(early.raw, reference), denoised = Self.error(early.denoised, reference)
        #expect(denoised < raw * 0.5, "8 samples: \(raw) raw, \(denoised) denoised")
    }

    /// Writes the 8-sample picture raw and denoised, and the finished one, as PNGs to look at, with the numbers. Only with
    /// DENOISE_PROBE_DIR set.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DENOISE_PROBE_DIR"] != nil)) func probe() throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DENOISE_PROBE_DIR"]!)
        let reference = try Self.render(samples: 1024, seed: 1).raw
        for samples in [1, 4, 8, 32] {
            let early = try Self.render(samples: samples, seed: 2)
            print("DENOISE \(samples) spp: raw \(Self.error(early.raw, reference)), denoised \(Self.error(early.denoised, reference))")
            try Self.png(early.raw, dir.appendingPathComponent("raw-\(samples).png"))
            try Self.png(early.denoised, dir.appendingPathComponent("denoised-\(samples).png"))
        }
        try Self.png(reference, dir.appendingPathComponent("reference.png"))
    }

    static func png(_ light: [SIMD4<Float>], _ url: URL) throws {
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for (i, c) in light.enumerated() {
            for k in 0..<3 {
                let v = c.w < 0.999 ? c[k] / (1 - c.w) : 0
                let shown = (1 - c.w) * pow(min(max(v, 0), 1), 1 / 2.2) + c.w * 0.9
                bytes[i * 4 + k] = UInt8(min(max(shown * 255, 0), 255))
            }
        }
        let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
        let image = try #require(CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let rep = NSBitmapImageRep(cgImage: image)
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    @Test func aFinishedPictureIsLeftAsItIs() throws {
        let finished = try Self.render(samples: 512, seed: 3)
        var diff: Float = 0, total: Float = 0
        for (d, r) in zip(finished.denoised, finished.raw) where r.w < 0.5 {
            diff += abs(d.x - r.x) + abs(d.y - r.y) + abs(d.z - r.z)
            total += r.x + r.y + r.z
        }
        #expect(diff / total < 0.02, "512 samples: the denoiser changed \(diff / total * 100) % of the light")
    }

    /// The filter costs as much as a few samples: it runs every frame while the picture is very grainy, then less and less often.
    @Test func theFilterRunsLessOftenAsThePictureCleansUp() {
        #expect(PathTracer.refilters(samples: 1, filteredAt: 0))
        #expect(PathTracer.refilters(samples: 9, filteredAt: 8))
        #expect(!PathTracer.refilters(samples: 100, filteredAt: 90))
        #expect(PathTracer.refilters(samples: 125, filteredAt: 100))
        #expect(PathTracer.refilters(samples: 1, filteredAt: 400), "a new picture is filtered at once")
    }

    @Test func theBackdropStaysBackdrop() throws {
        let early = try Self.render(samples: 8, seed: 4)
        // The top row looks past the floor's far edge into the backdrop.
        for x in 0..<Self.size {
            #expect(abs(early.denoised[x].w - early.raw[x].w) < 0.05)
        }
    }
}

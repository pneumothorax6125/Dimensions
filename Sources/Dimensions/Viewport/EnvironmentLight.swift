// The Render view's image-based light: the Poly Haven HDRIs that ship with the app, and the GPU work that turns one into what
// the shaders read (a cube blurred per roughness, nine SH coefficients of diffuse light, a key light and a BRDF table).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Metal
import simd

/// One of the bundled HDRIs: Poly Haven, CC0 (see Resources/HDRI/CREDITS.md). `file` is the name of the .hdr without its extension.
struct HDRIAsset: Sendable, Equatable {
    let file: String
    let author: String
}

/// Finds and reads the bundled HDRIs. A decoded picture is kept, as every Render view (each window, each export) asks for the
/// same few and decoding one takes tens of milliseconds.
enum HDRILibrary {
    /// SwiftPM's resource bundle of the app target: next to the program in a development build and the tests, in Contents/Resources
    /// of the app (bundle-app.sh copies it there).
    static let bundleName = "Dimensions_Dimensions.bundle"

    static func url(of file: String) -> URL? { resource(file, "hdr", in: "HDRI") }

    /// A file that ships with the app, in one of the folders of Resources.
    static func resource(_ file: String, _ kind: String, in folder: String) -> URL? {
        var places: [URL] = []
        if let resources = Bundle.main.resourceURL { places.append(resources.appendingPathComponent(bundleName)) }
        places.append(Bundle.main.bundleURL.appendingPathComponent(bundleName))
        // The tests run in a bundle of their own, next to which SwiftPM puts the resource bundle.
        let code = Bundle(for: EnvironmentBaker.self).bundleURL
        places.append(code.deletingLastPathComponent().appendingPathComponent(bundleName))
        for place in places {
            guard let bundle = Bundle(url: place),
                  let url = bundle.url(forResource: file, withExtension: kind, subdirectory: folder) else { continue }
            return url
        }
        return nil
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var images: [String: HDRImage] = [:]
    }
    private static let cache = Cache()

    static func image(_ file: String) -> HDRImage? {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if let image = cache.images[file] { return image }
        guard let url = url(of: file), let data = try? Data(contentsOf: url), let image = try? RadianceHDR.decode(data) else { return nil }
        cache.images[file] = image
        return image
    }
}

/// An HDRI baked for the shaders. Directions are in the HDRI's own frame (Z up; the Render view turns it about Z, see
/// `RenderSettings.environmentRotation`). Light is in the picture's own units: `normalisation` scales it to the Render view's.
final class EnvironmentLight {
    let file: String
    /// The picture as a cube, rgba16Float, mip level i blurred for roughness i / (levels - 1) (GGX, the split-sum's first half).
    let cube: MTLTexture
    /// The diffuse light of the upper half without the key, as irradiance / π in nine SH coefficients (bands 0 to 2), so that for
    /// a lambertian surface the light it reflects is its colour times `ambient(n)`. The lower half is left out: the Render view
    /// puts its own floor there (see `diffuse`).
    let sh: [SIMD3<Float>]
    /// The brightest part of the picture, pulled out of `sh` so it can cast the shadows: where it is, and its light as irradiance
    /// / π on a face turned straight at it. Zero when nothing stands out (an overcast sky).
    let keyDirection: SIMD3<Float>
    let keyLight: SIMD3<Float>
    /// What the light is multiplied by so that a face turned up gets as much as under the drawn Studio room.
    let normalisation: Float
    /// How long the bake took on the GPU, and all of it (upload, GPU, read back), in seconds.
    let gpuSeconds: Double
    let seconds: Double

    init(file: String, cube: MTLTexture, sh: [SIMD3<Float>], keyDirection: SIMD3<Float>, keyLight: SIMD3<Float>,
         normalisation: Float, gpuSeconds: Double, seconds: Double) {
        self.file = file; self.cube = cube; self.sh = sh; self.keyDirection = keyDirection; self.keyLight = keyLight
        self.normalisation = normalisation; self.gpuSeconds = gpuSeconds; self.seconds = seconds
    }

    /// The SH basis at a unit direction (the order the kernel and the shader use).
    static func basis(_ d: SIMD3<Float>) -> [Float] {
        [0.282095, 0.488603 * d.y, 0.488603 * d.z, 0.488603 * d.x, 1.092548 * d.x * d.y, 1.092548 * d.y * d.z,
         0.315392 * (3 * d.z * d.z - 1), 1.092548 * d.x * d.z, 0.546274 * (d.x * d.x - d.y * d.y)]
    }

    /// The light without the key that a face turned toward `n` gets from the upper half (irradiance / π).
    func ambient(_ n: SIMD3<Float>) -> SIMD3<Float> {
        let b = Self.basis(n)
        var e = SIMD3<Float>.zero
        for i in 0..<9 { e += sh[i] * b[i] }
        return simd_max(e, .zero)
    }

    /// All the diffuse light a face turned toward `n` gets, as the shader adds it up: the upper half, the key (unshadowed), and
    /// a floor throwing up the given light from the lower half (the shader passes the floor's light in the bodies' shadow).
    func diffuse(_ n: SIMD3<Float>, floor: SIMD3<Float>) -> SIMD3<Float> {
        ambient(n) + keyLight * max(simd_dot(n, keyDirection), 0) + floor * (0.5 - 0.5 * n.z)
    }

    /// The direction in the picture of a point of it (u right, v down, both 0 to 1): the middle of the picture looks along +X,
    /// the top is +Z, and the picture is seen from inside, so +Y lies to the left of the middle.
    static func direction(u: Float, v: Float) -> SIMD3<Float> {
        let phi = (0.5 - u) * 2 * .pi, theta = v * .pi
        return SIMD3(sin(theta) * cos(phi), sin(theta) * sin(phi), cos(theta))
    }

    /// How far to turn the picture about Z, in degrees, so that its key stands at `azimuth` degrees (from X toward Y).
    func turn(puttingKeyAt azimuth: Double) -> Double {
        azimuth - Double(atan2(keyDirection.y, keyDirection.x)) * 180 / .pi
    }

    /// The key's direction in the world with the picture turned by `degrees` about Z. Kept between 15° and 75° above the floor:
    /// a key at the horizon casts shadows longer than the floor, one straight overhead none to see.
    func keyDirection(turned degrees: Double) -> SIMD3<Float> {
        let a = Float(degrees * .pi / 180)
        var d = SIMD3(cos(a) * keyDirection.x - sin(a) * keyDirection.y, sin(a) * keyDirection.x + cos(a) * keyDirection.y, keyDirection.z)
        let low = sin(Float(15) * .pi / 180), high = sin(Float(75) * .pi / 180)
        let across = SIMD2(d.x, d.y)
        let flat = simd_length(across) > 1e-4 ? simd_normalize(across) : SIMD2<Float>(0, -1)
        let z = min(max(d.z, low), high)
        d = SIMD3(flat * (1 - z * z).squareRoot(), z)
        return d
    }
}

/// Bakes HDRIs on the GPU (see the kernels below) and makes the BRDF table the shaders share.
final class EnvironmentBaker {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let toHalf: MTLComputePipelineState
    private let projectRows: MTLComputePipelineState
    private let sumRows: MTLComputePipelineState
    private let prefilter: MTLComputePipelineState
    private let brdf: MTLComputePipelineState
    private let probe: MTLComputePipelineState
    /// The cube's side at mip 0, and its levels: 256, 128, ... 8, for roughness 0, 0.2, ... 1.
    static let cubeSize = 256
    static let levels = 6
    /// GGX samples per texel of the blurred levels.
    static let samples = 256
    /// How much light a face turned up gets at an intensity of 1 (irradiance / π, luminance): about what the drawn Studio room gives.
    static let upLight: Float = 1.2

    /// The split-sum's second half: for (n·v, roughness), the scale and bias on F0 of the GGX reflection, red and green.
    private(set) lazy var brdfTable: MTLTexture? = makeBRDFTable()

    init?(device: MTLDevice) {
        self.device = device
        guard let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.source, options: nil) else { return nil }
        func kernel(_ name: String) -> MTLComputePipelineState? {
            library.makeFunction(name: name).flatMap { try? device.makeComputePipelineState(function: $0) }
        }
        guard let toHalf = kernel("envToHalf"), let projectRows = kernel("envProjectRows"), let sumRows = kernel("envSumRows"),
              let prefilter = kernel("envPrefilter"), let brdf = kernel("envBRDF"), let probe = kernel("envProbe") else { return nil }
        self.queue = queue
        self.toHalf = toHalf; self.projectRows = projectRows; self.sumRows = sumRows
        self.prefilter = prefilter; self.brdf = brdf; self.probe = probe
    }

    private func threads(_ pipeline: MTLComputePipelineState, _ w: Int, _ h: Int = 1, _ d: Int = 1,
                         _ enc: MTLComputeCommandEncoder) {
        let tw = pipeline.threadExecutionWidth
        let th = h > 1 ? max(pipeline.maxTotalThreadsPerThreadgroup / tw, 1) : 1
        enc.setComputePipelineState(pipeline)
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: d), threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1))
    }

    /// Where the brightest part of the picture is, worked out on a 64 × 32 grid of averages: the brightest cell of the upper half,
    /// once blurred so a lone hot pixel does not win. It counts as a key only if it stands well out from the average.
    struct KeyGuess { var direction: SIMD3<Float>; var threshold: Float; var found: Bool }

    static func guessKey(_ image: HDRImage) -> KeyGuess {
        let cw = 64, ch = 32
        var cells = [Float](repeating: 0, count: cw * ch)
        let sx = max(image.width / cw, 1), sy = max(image.height / ch, 1)
        for cy in 0..<ch {
            for cx in 0..<cw {
                var sum: Float = 0
                for y in (cy * sy)..<min((cy + 1) * sy, image.height) {
                    var i = (y * image.width + cx * sx) * 3
                    for _ in 0..<sx {
                        sum += 0.2126 * image.pixels[i] + 0.7152 * image.pixels[i + 1] + 0.0722 * image.pixels[i + 2]
                        i += 3
                    }
                }
                cells[cy * cw + cx] = sum / Float(sx * sy)
            }
        }
        var mean: Float = 0, weights: Float = 0
        var best: Float = -1, bestCell = (0, 0)
        for cy in 0..<(ch / 2) {
            let theta = (Float(cy) + 0.5) / Float(ch) * .pi
            for cx in 0..<cw {
                var blurred: Float = 0
                for dy in -1...1 {
                    for dx in -1...1 {
                        blurred += cells[min(max(cy + dy, 0), ch - 1) * cw + (cx + dx + cw) % cw]
                    }
                }
                mean += cells[cy * cw + cx] * sin(theta)
                weights += sin(theta)
                // Not right at the horizon: a key there would cast shadows longer than the floor.
                if cos(theta) > 0.05, blurred > best { best = blurred; bestCell = (cx, cy) }
            }
        }
        mean /= max(weights, 1e-6)
        let peak = best / 9
        let direction = EnvironmentLight.direction(u: (Float(bestCell.0) + 0.5) / Float(cw), v: (Float(bestCell.1) + 0.5) / Float(ch))
        let found = peak > 3 * mean && peak > 0
        return KeyGuess(direction: direction, threshold: max(2 * mean, 0.1 * peak), found: found)
    }

    /// Bakes a picture: upload, convert to half floats with a mip chain, project the upper half onto SH (pulling the key out),
    /// and blur the cube level by level. Waits for the GPU: it is done once when the environment changes.
    func bake(_ image: HDRImage, file: String, extractKey: Bool = true) -> EnvironmentLight? {
        let start = CFAbsoluteTimeGetCurrent()
        let w = image.width, h = image.height
        let guess = Self.guessKey(image)
        let useKey = extractKey && guess.found
        // A cosine above 1 matches nothing: no key is pulled out.
        var params = BakeParams(keyDir: SIMD4(guess.direction, useKey ? cos(Float(30) * .pi / 180) : 2),
                                key: SIMD4(guess.threshold, 0, Float(Self.samples), 0))
        let sourceDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: true)
        sourceDescriptor.usage = [.shaderRead, .shaderWrite]
        sourceDescriptor.storageMode = .private
        let cubeDescriptor = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: .rgba16Float, size: Self.cubeSize, mipmapped: true)
        cubeDescriptor.mipmapLevelCount = Self.levels
        cubeDescriptor.usage = [.shaderRead, .shaderWrite, .pixelFormatView]
        cubeDescriptor.storageMode = .private
        let rowFloats = 11
        guard let pixels = image.pixels.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let source = device.makeTexture(descriptor: sourceDescriptor),
              let cube = device.makeTexture(descriptor: cubeDescriptor),
              let rows = device.makeBuffer(length: h * rowFloats * 16, options: .storageModePrivate),
              let total = device.makeBuffer(length: rowFloats * 16, options: .storageModeShared),
              let cmd = queue.makeCommandBuffer() else { return nil }
        params.key.w = Float(source.mipmapLevelCount)

        guard let first = cmd.makeComputeCommandEncoder() else { return nil }
        first.setBuffer(pixels, offset: 0, index: 0)
        first.setTexture(source, index: 0)
        threads(toHalf, w, h, 1, first)
        first.setBytes(&params, length: MemoryLayout<BakeParams>.stride, index: 1)
        first.setBuffer(rows, offset: 0, index: 2)
        var width = UInt32(w), height = UInt32(h)
        first.setBytes(&width, length: 4, index: 3)
        first.setBytes(&height, length: 4, index: 4)
        threads(projectRows, h, 1, 1, first)
        first.setBuffer(total, offset: 0, index: 5)
        threads(sumRows, rowFloats, 1, 1, first)
        first.endEncoding()
        guard let blit = cmd.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: source)
        blit.endEncoding()
        guard let blur = cmd.makeComputeCommandEncoder() else { return nil }
        blur.setTexture(source, index: 0)
        for level in 0..<Self.levels {
            guard let view = cube.makeTextureView(pixelFormat: .rgba16Float, textureType: .type2DArray,
                                                  levels: level..<(level + 1), slices: 0..<6) else { return nil }
            params.key.y = Float(level) / Float(Self.levels - 1)
            blur.setBytes(&params, length: MemoryLayout<BakeParams>.stride, index: 1)
            blur.setTexture(view, index: 1)
            threads(prefilter, view.width, view.height, 6, blur)
        }
        blur.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { return nil }

        let sums = total.contents().bindMemory(to: SIMD4<Float>.self, capacity: rowFloats)
        // Radiance to irradiance / π: band 0 as it is, band 1 times 2/3, band 2 times 1/4 (the clamped cosine's SH, over π).
        let band: [Float] = [1, 2.0 / 3, 2.0 / 3, 2.0 / 3, 0.25, 0.25, 0.25, 0.25, 0.25]
        let sh = (0..<9).map { SIMD3(sums[$0].x, sums[$0].y, sums[$0].z) * band[$0] }
        let keySum = sums[9], keyAim = sums[10]
        let keyLight = SIMD3(keySum.x, keySum.y, keySum.z) / .pi
        let aim = SIMD3(keyAim.x, keyAim.y, keyAim.z)
        let keyDirection = simd_length(aim) > 1e-8 ? simd_normalize(aim) : guess.direction
        let light = EnvironmentLight(file: file, cube: cube, sh: sh, keyDirection: keyDirection, keyLight: keyLight,
                                     normalisation: 1, gpuSeconds: cmd.gpuEndTime - cmd.gpuStartTime,
                                     seconds: CFAbsoluteTimeGetCurrent() - start)
        let up = light.ambient(SIMD3(0, 0, 1)) + keyLight * max(keyDirection.z, 0)
        let luminance = simd_dot(up, SIMD3(0.2126, 0.7152, 0.0722))
        return EnvironmentLight(file: file, cube: cube, sh: sh, keyDirection: keyDirection, keyLight: keyLight,
                                normalisation: luminance > 1e-6 ? Self.upLight / luminance : 1,
                                gpuSeconds: light.gpuSeconds, seconds: CFAbsoluteTimeGetCurrent() - start)
    }

    private func makeBRDFTable() -> MTLTexture? {
        let size = 128
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: size, height: size, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let table = device.makeTexture(descriptor: d), let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return nil }
        enc.setTexture(table, index: 0)
        threads(brdf, size, size, 1, enc)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        return table
    }

    /// The cube looked up in some directions at a mip level (for the tests: what the shaders would read).
    func sample(_ light: EnvironmentLight, directions: [SIMD3<Float>], level: Float) -> [SIMD3<Float>] {
        let input = directions.map { SIMD4($0, level) }
        guard !input.isEmpty,
              let dirs = device.makeBuffer(bytes: input, length: input.count * 16, options: .storageModeShared),
              let out = device.makeBuffer(length: input.count * 16, options: .storageModeShared),
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { return [] }
        enc.setTexture(light.cube, index: 0)
        enc.setBuffer(dirs, offset: 0, index: 0)
        enc.setBuffer(out, offset: 0, index: 1)
        threads(probe, input.count, 1, 1, enc)
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        let p = out.contents().bindMemory(to: SIMD4<Float>.self, capacity: input.count)
        return (0..<input.count).map { SIMD3(p[$0].x, p[$0].y, p[$0].z) }
    }

    /// The kernels' parameters (see BakeParams in the source).
    struct BakeParams {
        var keyDir: SIMD4<Float>
        var key: SIMD4<Float>
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    constant float PI = 3.14159265358979;

    struct BakeParams {
        float4 keyDir;  // xyz = where the key is, w = the cosine of its cone (above 1: no key)
        float4 key;     // x = the luminance a pixel needs to count as key, y = this level's roughness, z = samples, w = the source's mips
    };

    // The picture's directions (see EnvironmentLight.direction): u right, v down; the middle looks along +X, the top is +Z.
    static float3 equirectDirection(float2 uv) {
        float phi = (0.5 - uv.x) * 2.0 * PI, theta = uv.y * PI;
        return float3(sin(theta) * cos(phi), sin(theta) * sin(phi), cos(theta));
    }
    static float2 equirectUV(float3 d) {
        return float2(0.5 - atan2(d.y, d.x) / (2.0 * PI), acos(clamp(d.z, -1.0, 1.0)) / PI);
    }

    // The direction through a texel of a cube face (uv -1 to 1, v down), as Metal's cube lookups pick faces and texels.
    static float3 cubeDirection(uint face, float2 uv) {
        switch (face) {
            case 0: return normalize(float3(1.0, -uv.y, -uv.x));
            case 1: return normalize(float3(-1.0, -uv.y, uv.x));
            case 2: return normalize(float3(uv.x, 1.0, uv.y));
            case 3: return normalize(float3(uv.x, -1.0, -uv.y));
            case 4: return normalize(float3(uv.x, -uv.y, 1.0));
            default: return normalize(float3(-uv.x, -uv.y, -1.0));
        }
    }

    kernel void envToHalf(device const float* rgb [[buffer(0)]], texture2d<float, access::write> dst [[texture(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
        uint w = dst.get_width();
        if (gid.x >= w || gid.y >= dst.get_height()) return;
        uint i = (gid.y * w + gid.x) * 3;
        // Half floats stop at 65504; the sun in a sky can go past that.
        dst.write(float4(min(float3(rgb[i], rgb[i + 1], rgb[i + 2]), float3(60000.0)), 1.0), gid);
    }

    // One row of the picture onto the SH basis, upper half only (the Render view has its own floor below), each pixel weighted by
    // the solid angle it covers. Pixels of the key (bright, and within its cone) go into its own sums instead: its light (9) and
    // its direction weighted by luminance (10).
    kernel void envProjectRows(device const float* rgb [[buffer(0)]], constant BakeParams& p [[buffer(1)]],
                               device float4* rows [[buffer(2)]], constant uint& w [[buffer(3)]], constant uint& h [[buffer(4)]],
                               uint y [[thread_position_in_grid]]) {
        if (y >= h) return;
        float3 acc[9];
        for (int i = 0; i < 9; i++) acc[i] = float3(0.0);
        float3 key = float3(0.0);
        float4 aim = float4(0.0);
        float v = (float(y) + 0.5) / float(h);
        if (v < 0.5) {
            float dOmega = (2.0 * PI / float(w)) * (PI / float(h)) * sin(v * PI);
            for (uint x = 0; x < w; x++) {
                float3 d = equirectDirection(float2((float(x) + 0.5) / float(w), v));
                uint i = (y * w + x) * 3;
                float3 c = float3(rgb[i], rgb[i + 1], rgb[i + 2]);
                float lum = dot(c, float3(0.2126, 0.7152, 0.0722));
                if (dot(d, p.keyDir.xyz) > p.keyDir.w && lum > p.key.x) {
                    key += c * dOmega;
                    aim += float4(d * lum * dOmega, lum * dOmega);
                    continue;
                }
                float b[9] = {0.282095, 0.488603 * d.y, 0.488603 * d.z, 0.488603 * d.x, 1.092548 * d.x * d.y, 1.092548 * d.y * d.z,
                              0.315392 * (3.0 * d.z * d.z - 1.0), 1.092548 * d.x * d.z, 0.546274 * (d.x * d.x - d.y * d.y)};
                for (int k = 0; k < 9; k++) acc[k] += c * (b[k] * dOmega);
            }
        }
        for (int i = 0; i < 9; i++) rows[y * 11 + i] = float4(acc[i], 0.0);
        rows[y * 11 + 9] = float4(key, 0.0);
        rows[y * 11 + 10] = aim;
    }

    kernel void envSumRows(device const float4* rows [[buffer(2)]], constant uint& h [[buffer(4)]], device float4* total [[buffer(5)]],
                           uint i [[thread_position_in_grid]]) {
        if (i >= 11) return;
        float4 s = float4(0.0);
        for (uint y = 0; y < h; y++) s += rows[y * 11 + i];
        total[i] = s;
    }

    static float radicalInverse(uint b) {
        b = (b << 16u) | (b >> 16u);
        b = ((b & 0x55555555u) << 1u) | ((b & 0xAAAAAAAAu) >> 1u);
        b = ((b & 0x33333333u) << 2u) | ((b & 0xCCCCCCCCu) >> 2u);
        b = ((b & 0x0F0F0F0Fu) << 4u) | ((b & 0xF0F0F0F0u) >> 4u);
        b = ((b & 0x00FF00FFu) << 8u) | ((b & 0xFF00FF00u) >> 8u);
        return float(b) * 2.3283064365386963e-10;
    }

    // A GGX half vector round n for the point xi of the unit square (alpha = roughness squared).
    static float3 importanceGGX(float2 xi, float3 n, float a) {
        float phi = 2.0 * PI * xi.x;
        float cosT = sqrt((1.0 - xi.y) / (1.0 + (a * a - 1.0) * xi.y));
        float sinT = sqrt(max(1.0 - cosT * cosT, 0.0));
        float3 up = abs(n.z) < 0.999 ? float3(0.0, 0.0, 1.0) : float3(1.0, 0.0, 0.0);
        float3 t = normalize(cross(up, n));
        float3 b = cross(n, t);
        return normalize(t * (sinT * cos(phi)) + b * (sinT * sin(phi)) + n * cosT);
    }

    // One level of the cube: the picture seen through a GGX lobe of this level's roughness, with the view along the normal (the
    // split-sum's assumption). Each sample reads a mip of the picture as wide as the part of the lobe it stands for, so a few
    // hundred samples are smooth (Karis 2013). Level 0 is the picture itself.
    kernel void envPrefilter(texture2d<float> src [[texture(0)]], texture2d_array<float, access::write> dst [[texture(1)]],
                             constant BakeParams& p [[buffer(1)]], uint3 gid [[thread_position_in_grid]]) {
        uint size = dst.get_width();
        if (gid.x >= size || gid.y >= size || gid.z >= 6) return;
        constexpr sampler s(filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge);
        float2 uv = (float2(gid.xy) + 0.5) / float(size) * 2.0 - 1.0;
        float3 n = cubeDirection(gid.z, uv);
        float rough = p.key.y;
        float3 color;
        if (rough < 1e-3) {
            color = src.sample(s, equirectUV(n), level(0.0)).rgb;
        } else {
            float a = rough * rough;
            uint count = uint(p.key.z);
            float texel = 4.0 * PI / (float(src.get_width()) * float(src.get_height()));
            float3 sum = float3(0.0);
            float weight = 0.0;
            for (uint i = 0; i < count; i++) {
                float3 hv = importanceGGX(float2(float(i) / float(count), radicalInverse(i)), n, a);
                float3 l = normalize(2.0 * dot(n, hv) * hv - n);
                float nl = dot(n, l);
                if (nl <= 0.0) continue;
                float nh = max(dot(n, hv), 0.0);
                float dd = nh * nh * (a * a - 1.0) + 1.0;
                float pdf = (a * a / (PI * dd * dd)) * 0.25;
                float lod = clamp(0.5 * log2(1.0 / (float(count) * pdf + 1e-6) / texel) + 1.0, 0.0, p.key.w - 1.0);
                sum += src.sample(s, equirectUV(l), level(lod)).rgb * nl;
                weight += nl;
            }
            color = sum / max(weight, 1e-4);
        }
        dst.write(float4(color, 1.0), gid.xy, gid.z);
    }

    // The split-sum's BRDF table (Karis 2013): x = n·v, y = roughness; red and green are the scale and bias on F0.
    kernel void envBRDF(texture2d<float, access::write> table [[texture(0)]], uint2 gid [[thread_position_in_grid]]) {
        uint size = table.get_width();
        if (gid.x >= size || gid.y >= size) return;
        float nv = (float(gid.x) + 0.5) / float(size), rough = (float(gid.y) + 0.5) / float(size);
        float3 v = float3(sqrt(1.0 - nv * nv), 0.0, nv), n = float3(0.0, 0.0, 1.0);
        float a = rough * rough, k = a * 0.5;
        float A = 0.0, B = 0.0;
        const uint count = 512;
        for (uint i = 0; i < count; i++) {
            float3 hv = importanceGGX(float2(float(i) / float(count), radicalInverse(i)), n, a);
            float3 l = normalize(2.0 * dot(v, hv) * hv - v);
            float nl = saturate(l.z), nh = saturate(hv.z), vh = saturate(dot(v, hv));
            if (nl <= 0.0) continue;
            float g = (nv / (nv * (1.0 - k) + k)) * (nl / (nl * (1.0 - k) + k));
            float gv = g * vh / max(nh * nv, 1e-5);
            float fc = pow(1.0 - vh, 5.0);
            A += (1.0 - fc) * gv;
            B += fc * gv;
        }
        table.write(float4(A / float(count), B / float(count), 0.0, 1.0), gid);
    }

    kernel void envProbe(texturecube<float> cube [[texture(0)]], device const float4* dirs [[buffer(0)]],
                         device float4* out [[buffer(1)]], uint i [[thread_position_in_grid]]) {
        constexpr sampler s(filter::linear, mip_filter::linear);
        out[i] = cube.sample(s, dirs[i].xyz, level(dirs[i].w));
    }
    """
}

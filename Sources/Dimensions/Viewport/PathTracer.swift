// The Ray Traced quality's path tracer: the bodies (or their printed beads) in Metal acceleration structures, lit by the room's
// HDRI with importance sampling, over a real floor, accumulated sample by sample.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Metal
import os
import simd

/// Path traces the Render view. The scene is a list of pieces (runs of triangles with a look each), the light is an
/// equirectangular picture of the room, and the floor is an endless plane. Samples add up in a float buffer that `resolve` turns
/// into the picture, through the same tone curve as the raster picture, so the two match.
final class PathTracer {
    /// What a piece of a body is made of, as the tracer shades it.
    struct Look: Equatable {
        /// translucent: a printed translucent filament's beads, which scatter the light they let through (a milky solid, not clear
        /// glass: followed through hundreds of bead walls as glass, a path never gets out).
        enum Kind: UInt32 { case plastic = 0, metal = 1, glass = 2, wood = 3, lambert = 5, translucent = 6 }
        var kind: Kind
        /// Linear colour: the plastic's or wood's albedo, the metal's reflectance. Glass: its tint as shown (see `absorption`).
        var color: SIMD3<Float>
        /// Perceptual roughness, 0 polished to 1 matte (GGX alpha is its square).
        var roughness: Float
        /// 1 is solid; below that some light goes straight through (the Appearance panel's Opacity).
        var opacity: Float = 1
        /// The drawn print look's layer lines and top lines tilt the normal (for a printed body without beads).
        var printed = false
        /// Glass: how far (mm) light travels inside it to take on its tint once.
        var absorption: Float = 100
    }

    /// A run of triangles: FaceVertex vertices (28 bytes each) and UInt32 indices from `start` (in indices), `count` of them.
    struct Piece {
        var vertices: MTLBuffer
        var indices: MTLBuffer
        var start: Int
        var count: Int
        var look: Look
    }

    /// Where the rays start: through each pixel (in clip space, via the inverse of the view and projection), and for depth of field
    /// from a thin lens of `lensRadius` mm focused `focusDistance` mm ahead.
    struct Camera {
        var invViewProj: simd_float4x4
        var eye: SIMD3<Float>
        var forward: SIMD3<Float>
        var right: SIMD3<Float>
        var up: SIMD3<Float>
        var orthographic: Bool
        var focusDistance: Float = 0
        var lensRadius: Float = 0
    }

    /// The Render view's floor: an endless plane at `height`, a diffuse colour under a thin glossy coat. Seen straight from the
    /// camera it fades into the backdrop between `fadeStart` and `fadeEnd` mm from `center`, as the raster floor does.
    struct Floor {
        var color: SIMD3<Float>
        var height: Float
        var coat: Float = 0.04
        var roughness: Float = 0.3
        var center = SIMD2<Float>(0, 0)
        var fadeStart: Float = .infinity
        var fadeEnd: Float = .infinity
    }

    /// A rectangle of even light, as a softbox is: its middle, half of each side as a vector, and the light it gives off (radiance).
    /// It shines only from the side `halfU × halfV` points to. The tracer picks points on it for shadow rays and also counts it where
    /// a surface's own reflection happens to meet it, the two weighed against each other, so its shadows are real soft shadows.
    struct AreaLight {
        var center: SIMD3<Float>
        var halfU: SIMD3<Float>
        var halfV: SIMD3<Float>
        var radiance: SIMD3<Float>

        /// A square softbox `distance` mm from `target` toward `direction`, `half` mm from its middle to each side, facing `target`,
        /// as bright as gives `irradiance` on a face at `target` turned straight at it (unshadowed).
        static func softbox(toward direction: SIMD3<Float>, from target: SIMD3<Float>, distance: Float, half: Float,
                            irradiance: SIMD3<Float>) -> AreaLight {
            let d = simd_normalize(direction)
            let side = abs(d.z) < 0.999 ? simd_normalize(simd_cross(SIMD3(0, 0, 1), d)) : SIMD3<Float>(1, 0, 0)
            // halfU × halfV must point back at the target, the way the light shines: side × (-d × side) = -d.
            let other = simd_cross(-d, side)
            let light = AreaLight(center: target + d * distance, halfU: side * half, halfV: other * half, radiance: .zero)
            let p = light.projectedSolidAngle(distance: distance)
            return AreaLight(center: light.center, halfU: light.halfU, halfV: light.halfV, radiance: p > 0 ? irradiance / p : .zero)
        }

        /// The cosine-weighted solid angle the rectangle covers seen from a point on its axis `distance` away, turned at it: its light
        /// times this is the irradiance there. The form factor of a parallel rectangle, a quarter at a time (Howell's catalogue, B-2).
        func projectedSolidAngle(distance: Float) -> Float {
            guard distance > 0 else { return 0 }
            let x = simd_length(halfU) / distance, y = simd_length(halfV) / distance
            let ax = (1 + x * x).squareRoot(), ay = (1 + y * y).squareRoot()
            return 2 * (x / ax * atan(y / ax) + y / ay * atan(x / ay))
        }
    }

    /// One picture's settings.
    struct Frame {
        var camera: Camera
        var width: Int
        var height: Int
        var floor: Floor?
        /// The room's light is the picture times `roomGain`, its key (the pixels `setEnvironment` marked) times `keyGain`; the room
        /// is turned by `turn` degrees about Z (as the raster `toEnvironment`).
        var roomGain: Float = 1
        var keyGain: Float = 1
        var turn: Float = 0
        /// The key light, a softbox (nil: none). Its light is its own: the room's key is left to `keyGain`, which the caller sets to
        /// 0 when the softbox stands in for it, so it is not counted twice.
        var keyLight: AreaLight?
        /// Exposure as a multiplier, and the backdrop as shown (sRGB) where the camera sees past the floor.
        var exposure: Float = 1
        var backdrop = SIMD3<Float>(0, 0, 0)
        /// The backdrop stands for the floor too (transparent export): the floor still lights and shadows, but is not seen.
        var matte = false
        var printLayer: Float = 0.2
        var printLine: Float = 0.4
        /// Bounces off opaque surfaces (glass has a budget of its own), and the brightest an indirect sample may be (fireflies).
        var maxBounces = 8
        var clamp: Float = 12
        /// Turns every sample pattern: two exports with different seeds are independent estimates.
        var seed: UInt32 = 0
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let tracePipeline: MTLComputePipelineState
    /// The same kernel, recording the denoiser's guides as well: for the first `guidedSamples` samples of a picture.
    private let guidedPipeline: MTLComputePipelineState
    static let guidedSamples = 32
    private let resolvePipeline: MTLComputePipelineState
    private let denoisePrepare: MTLComputePipelineState
    private let denoiseStep: MTLComputePipelineState
    private let denoiseLinear: MTLComputePipelineState
    private let denoiseResolve: MTLComputePipelineState
    /// Passes of the denoiser's filter, each twice as wide as the one before (1, 2, 4, 8, 16 pixels apart).
    static let denoisePasses = 5
    /// Samples per pixel in the accumulation now.
    private(set) var sampleCount = 0
    /// GPU time of the last pass of samples, its samples per pixel, and of the last build of the acceleration structures (s).
    nonisolated(unsafe) private(set) var lastPassSeconds: Double = 0
    nonisolated(unsafe) private(set) var lastPassSamples = 0
    nonisolated(unsafe) private(set) var lastBuildSeconds: Double = 0
    /// What the acceleration structures take, in bytes, and how many triangles they hold.
    private(set) var accelerationBytes = 0
    private(set) var triangleCount = 0
    /// How many passes of samples have been sent to the GPU (to see that it rests once a picture is finished).
    private(set) var passCount = 0
    /// The most passes that ever waited on the GPU at once. A queue takes 64: sending more makes the sender wait, and the app with it.
    var mostPassesWaiting: Int { waiting.withLock { $0.most } }
    private let waiting = OSAllocatedUnfairLock(initialState: (now: 0, most: 0))

    /// The kernels, compiled once per process: every Render view (each window, each test) shares them.
    private static let libraries = LibraryCache()
    private final class LibraryCache: @unchecked Sendable {
        let lock = NSLock()
        var byDevice: [UInt64: MTLLibrary] = [:]
        func library(for device: MTLDevice) -> MTLLibrary? {
            lock.lock()
            defer { lock.unlock() }
            if let library = byDevice[device.registryID] { return library }
            guard let library = try? device.makeLibrary(source: PathTracerShaders.source, options: nil) else { return nil }
            byDevice[device.registryID] = library
            return library
        }
    }

    init?(device: MTLDevice, queue: MTLCommandQueue? = nil) {
        guard device.supportsRaytracing, let queue = queue ?? device.makeCommandQueue(),
              let library = Self.libraries.library(for: device),
              let resolve = library.makeFunction(name: "traceResolve"),
              let resolvePipeline = try? device.makeComputePipelineState(function: resolve) else { return nil }
        func tracing(guides: Bool) -> MTLComputePipelineState? {
            let constants = MTLFunctionConstantValues()
            var on = guides
            constants.setConstantValue(&on, type: .bool, index: 0)
            return (try? library.makeFunction(name: "traceSamples", constantValues: constants))
                .flatMap { try? device.makeComputePipelineState(function: $0) }
        }
        guard let tracePipeline = tracing(guides: false), let guidedPipeline = tracing(guides: true) else { return nil }
        func pipeline(_ name: String) -> MTLComputePipelineState? {
            library.makeFunction(name: name).flatMap { try? device.makeComputePipelineState(function: $0) }
        }
        guard let prepare = pipeline("denoisePrepare"), let step = pipeline("denoiseStep"), let linear = pipeline("denoiseLinear"),
              let denoised = pipeline("denoiseResolve") else { return nil }
        self.device = device
        self.queue = queue
        self.tracePipeline = tracePipeline
        self.guidedPipeline = guidedPipeline
        self.resolvePipeline = resolvePipeline
        denoisePrepare = prepare
        denoiseStep = step
        denoiseLinear = linear
        denoiseResolve = denoised
    }

    // MARK: scene

    /// The kernel's TraceMaterial: the look, and the GPU addresses of the piece's vertices and first index.
    private struct Material {
        var color: SIMD4<Float>
        var kind: UInt32
        var roughness: Float
        var flags: UInt32
        var absorption: Float
        var vertices: UInt64
        var indices: UInt64
    }

    /// What a piece's acceleration structure was built from.
    private struct GeometryID: Equatable {
        var vertices: ObjectIdentifier
        var indices: ObjectIdentifier
        var start: Int
        var count: Int
    }
    private var geometry: [GeometryID] = []
    private var structure: MTLAccelerationStructure?
    /// The buffers the kernel reaches through the material table's addresses, which the encoder must be told it uses.
    private var used: [MTLBuffer] = []
    private var materials: MTLBuffer?
    private var looks: [Look] = []
    /// Built, waiting to be encoded before the next pass.
    private var pendingBuild: [(descriptor: MTLAccelerationStructureDescriptor, target: MTLAccelerationStructure)] = []
    private var scratch: MTLBuffer?

    /// The pieces to trace. The acceleration structures are built again only when the geometry changed (other buffers, or other
    /// runs of them); a change of look alone only rewrites the material table. The build is encoded before the next pass, on the
    /// same queue, so nothing waits for it here.
    func setScene(_ pieces: [Piece]) {
        let pieces = pieces.filter { $0.count >= 3 }
        let ids = pieces.map { GeometryID(vertices: ObjectIdentifier($0.vertices), indices: ObjectIdentifier($0.indices), start: $0.start, count: $0.count) }
        if ids != geometry || structure == nil && !pieces.isEmpty {
            geometry = ids
            buildStructures(pieces)
            sampleCount = 0
            looks = []
        }
        let newLooks = pieces.map(\.look)
        if newLooks != looks || materials == nil {
            looks = newLooks
            let table = pieces.map { p -> Material in
                Material(color: SIMD4(p.look.color, p.look.opacity), kind: p.look.kind.rawValue, roughness: p.look.roughness,
                         flags: p.look.printed ? 1 : 0, absorption: p.look.absorption, vertices: p.vertices.gpuAddress,
                         indices: p.indices.gpuAddress + UInt64(p.start * 4))
            }
            materials = table.isEmpty ? nil : table.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }
            sampleCount = 0
        }
    }

    /// The box around every piece's vertices, a little wide (see `meetsScene` in the kernel).
    private var bounds = (min: SIMD3<Float>(repeating: 0), max: SIMD3<Float>(repeating: 0))

    private static func box(_ pieces: [Piece]) -> (min: SIMD3<Float>, max: SIMD3<Float>) {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        var seen = Set<ObjectIdentifier>()
        let stride = MemoryLayout<FaceVertex>.stride
        for piece in pieces where seen.insert(ObjectIdentifier(piece.vertices)).inserted {
            let base = piece.vertices.contents()
            for i in 0..<(piece.vertices.length / stride) {
                let v = base.loadUnaligned(fromByteOffset: i * stride, as: SIMD3<Float>.self)
                lo = simd_min(lo, v)
                hi = simd_max(hi, v)
            }
        }
        guard lo.x <= hi.x else { return (.zero, .zero) }
        let pad = SIMD3<Float>(repeating: 1e-3 * max(simd_length(hi - lo), 1))
        return (lo - pad, hi + pad)
    }

    private func buildStructures(_ pieces: [Piece]) {
        bounds = Self.box(pieces)
        structure = nil
        pendingBuild = []
        used = []
        accelerationBytes = 0
        triangleCount = 0
        guard !pieces.isEmpty else { return }
        // One structure holds every piece, each as a geometry of its own (the kernel reads which from the hit): a ray then
        // searches one tree, where a structure per piece under a structure of instances made it search two levels.
        let descriptor = MTLPrimitiveAccelerationStructureDescriptor()
        descriptor.geometryDescriptors = pieces.map { piece in
            let triangles = MTLAccelerationStructureTriangleGeometryDescriptor()
            triangles.vertexBuffer = piece.vertices
            triangles.vertexBufferOffset = 0
            triangles.vertexStride = MemoryLayout<FaceVertex>.stride
            triangles.vertexFormat = .float3
            triangles.indexBuffer = piece.indices
            triangles.indexBufferOffset = piece.start * 4
            triangles.indexType = .uint32
            triangles.triangleCount = piece.count / 3
            triangles.opaque = true
            triangleCount += piece.count / 3
            used.append(piece.vertices)
            if piece.indices !== piece.vertices { used.append(piece.indices) }
            return triangles
        }
        // Built once and traced millions of times: a slower build for quicker rays is the right trade.
        if #available(macOS 26.0, *) { descriptor.usage = .preferFastIntersection }
        let sizes = device.accelerationStructureSizes(descriptor: descriptor)
        guard let made = device.makeAccelerationStructure(size: sizes.accelerationStructureSize) else { return }
        structure = made
        pendingBuild = [(descriptor, made)]
        accelerationBytes = sizes.accelerationStructureSize
        if (scratch?.length ?? 0) < sizes.buildScratchBufferSize {
            scratch = device.makeBuffer(length: sizes.buildScratchBufferSize, options: .storageModePrivate)
        }
    }

    /// Encodes a waiting build into its own command buffer, so its GPU time can be read apart from the passes'.
    private func encodePendingBuild() {
        guard !pendingBuild.isEmpty, let scratch, let cmd = queue.makeCommandBuffer() else { return }
        for (descriptor, target) in pendingBuild {
            guard let enc = cmd.makeAccelerationStructureCommandEncoder() else { return }
            enc.build(accelerationStructure: target, descriptor: descriptor, scratchBuffer: scratch, scratchBufferOffset: 0)
            enc.endEncoding()
        }
        pendingBuild = []
        nonisolated(unsafe) let me = self
        cmd.addCompletedHandler { c in me.lastBuildSeconds = c.gpuEndTime - c.gpuStartTime }
        cmd.commit()
    }

    // MARK: the room

    private(set) var environmentID: String?
    private var environment: (texture: MTLTexture, density: MTLBuffer, marginal: MTLBuffer, conditional: MTLBuffer, width: Int, height: Int)?
    /// How many rooms this tracer worked out itself, half a million pixels each, on the thread that asked.
    private(set) var roomsMade = 0

    /// Takes the room `id` over from a tracer that has it: it is only ever read once made, so both can use it. False if it hasn't.
    func takeRoom(_ id: String, from other: PathTracer?) -> Bool {
        guard let other, other !== self, other.environmentID == id, let room = other.environment else { return false }
        environmentID = id
        environment = room
        sampleCount = 0
        return true
    }

    /// The room's picture (rgb floats, rows from the top, equirectangular as EnvironmentLight.direction has it), kept under `id`
    /// and made into a texture and an importance-sampling table only when the id changes. `key` marks the key's pixels (they take
    /// `Frame.keyGain`); `upperOnly` leaves the lower half out of the sampling, where the floor hides it.
    func setEnvironment(id: String, width: Int, height: Int, pixels: [Float], key: [Bool]? = nil, upperOnly: Bool) {
        guard id != environmentID, width > 0, height > 0, pixels.count >= width * height * 3 else { return }
        environmentID = id
        sampleCount = 0
        roomsMade += 1
        var rgba = [Float](repeating: 0, count: width * height * 4)
        // How likely each pixel is to be picked: its brightness times the solid angle it covers (sin theta), with a little of the
        // average added so that no part of the room the surfaces can see is never picked.
        var weight = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let theta = (Float(y) + 0.5) / Float(height) * .pi
            let shown = !upperOnly || theta < .pi / 2
            for x in 0..<width {
                let i = y * width + x
                let c = SIMD3(pixels[i * 3], pixels[i * 3 + 1], pixels[i * 3 + 2])
                rgba[i * 4] = c.x
                rgba[i * 4 + 1] = c.y
                rgba[i * 4 + 2] = c.z
                rgba[i * 4 + 3] = key?[i] == true ? 1 : 0
                weight[i] = shown ? max(simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)), 0) * sin(theta) : 0
            }
        }
        let mean = weight.reduce(0, +) / Float(weight.count)
        for y in 0..<height {
            let theta = (Float(y) + 0.5) / Float(height) * .pi
            guard !upperOnly || theta < .pi / 2 else { continue }
            for x in 0..<width { weight[y * width + x] += max(mean, 1e-6) * 0.02 * sin(theta) }
        }
        var conditional = [Float](repeating: 0, count: height * (width + 1))
        var rows = [Float](repeating: 0, count: height)
        for y in 0..<height {
            var sum: Float = 0
            for x in 0..<width {
                conditional[y * (width + 1) + x] = sum
                sum += weight[y * width + x]
            }
            rows[y] = sum
            for x in 0...width { conditional[y * (width + 1) + x] = sum > 0 ? (x == width ? 1 : conditional[y * (width + 1) + x] / sum) : Float(x) / Float(width) }
        }
        var marginal = [Float](repeating: 0, count: height + 1)
        let total = rows.reduce(0, +)
        var running: Float = 0
        for y in 0..<height {
            marginal[y] = total > 0 ? running / total : Float(y) / Float(height)
            running += rows[y]
        }
        marginal[height] = 1
        // The density over the picture's unit square: a pixel's weight over the mean weight.
        let meanWeight = max(total / Float(width * height), 1e-12)
        let density = weight.map { $0 / meanWeight }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d),
              let densityBuffer = density.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }),
              let marginalBuffer = marginal.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }),
              let conditionalBuffer = conditional.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }) else {
            environment = nil
            return
        }
        rgba.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 16)
        }
        environment = (texture, densityBuffer, marginalBuffer, conditionalBuffer, width, height)
    }

    // MARK: tracing

    /// The kernel's TraceParams (see PathTracerShaders).
    private struct Params {
        var invViewProj: simd_float4x4
        var eye: SIMD4<Float>
        var forward: SIMD4<Float>
        var right: SIMD4<Float>
        var up: SIMD4<Float>
        var floorColor: SIMD4<Float>
        var floorCoat: SIMD4<Float>
        var fade: SIMD4<Float>
        var env: SIMD4<Float>
        var print: SIMD4<Float>
        var keyCenter: SIMD4<Float>
        var keyU: SIMD4<Float>
        var keyV: SIMD4<Float>
        var keyRadiance: SIMD4<Float>
        var boundsMin: SIMD4<Float>
        var boundsMax: SIMD4<Float>
        var size: SIMD2<UInt32>
        var sampleStart: UInt32
        var samples: UInt32
        var seed: UInt32
        var maxBounces: UInt32
        var envWidth: UInt32
        var envHeight: UInt32
        var clampLimit: Float
        var matte: UInt32
        var hasScene: UInt32
        var seeThrough: UInt32
    }

    private struct ResolveParams {
        var backdrop: SIMD4<Float>
        var width: UInt32
        var height: UInt32
        var count: UInt32
        var pad: UInt32 = 0
    }

    private var accumulation: MTLBuffer?
    private var accumulationSize = (width: 0, height: 0)
    /// For the denoiser, kept with the accumulation: what the camera's rays met first (normal and distance; colour, as half4s),
    /// the sum of each sample's luminance squared (the noise), and the filter's own two pairs of buffers to go back and forth.
    private var guideNormals: MTLBuffer?
    private var guideAlbedos: MTLBuffer?
    private var moments: MTLBuffer?
    private var filterColor: [MTLBuffer] = []
    private var filterVariance: [MTLBuffer] = []
    /// The samples per pixel the denoised picture was filtered at, and which of `filterColor` holds it (0 samples: none).
    private var filteredAt = 0
    private var filteredIndex = 0

    /// Whether the picture is to be filtered again at `samples`: every frame while it is very grainy, then each time it has a
    /// quarter more samples (the filter costs as much as a few samples, and a picture that is nearly clean changes little).
    static func refilters(samples: Int, filteredAt: Int) -> Bool {
        filteredAt == 0 || samples < filteredAt || samples < 16 || samples >= filteredAt + max(4, filteredAt / 4)
    }

    private struct DenoiseParams {
        var width: UInt32
        var height: UInt32
        var count: UInt32
        var step: UInt32
    }

    private func params(_ frame: Frame, start: Int, samples: Int) -> Params {
        let c = frame.camera
        let turn = frame.turn * .pi / 180
        let floor = frame.floor
        let key = frame.keyLight.flatMap { k in simd_reduce_max(k.radiance) > 0 && simd_length(simd_cross(k.halfU, k.halfV)) > 0 ? k : nil }
        return Params(invViewProj: c.invViewProj, eye: SIMD4(c.eye, c.orthographic ? 1 : 0), forward: SIMD4(c.forward, c.focusDistance),
                      right: SIMD4(c.right, c.lensRadius), up: SIMD4(c.up, 0),
                      floorColor: SIMD4(floor?.color ?? .zero, floor?.height ?? 0),
                      floorCoat: SIMD4(floor?.coat ?? 0, floor?.roughness ?? 1, floor == nil ? 0 : 1, 0),
                      fade: SIMD4(floor?.center.x ?? 0, floor?.center.y ?? 0, floor?.fadeStart ?? .infinity, floor?.fadeEnd ?? .infinity),
                      env: SIMD4(frame.roomGain, frame.keyGain, cos(turn), sin(turn)),
                      print: SIMD4(frame.printLayer, frame.printLine, 0, 0),
                      keyCenter: SIMD4(key?.center ?? .zero, key == nil ? 0 : 1), keyU: SIMD4(key?.halfU ?? .zero, 0),
                      keyV: SIMD4(key?.halfV ?? .zero, 0), keyRadiance: SIMD4(key?.radiance ?? .zero, 0),
                      boundsMin: SIMD4(bounds.min, 0), boundsMax: SIMD4(bounds.max, 0),
                      size: SIMD2(UInt32(frame.width), UInt32(frame.height)), sampleStart: UInt32(start), samples: UInt32(samples),
                      seed: frame.seed, maxBounces: UInt32(frame.maxBounces), envWidth: UInt32(environment?.width ?? 1),
                      envHeight: UInt32(environment?.height ?? 1), clampLimit: frame.clamp, matte: frame.matte ? 1 : 0,
                      hasScene: structure != nil ? 1 : 0,
                      seeThrough: looks.contains { $0.kind == .glass || $0.opacity < 0.999 } ? 1 : 0)
    }

    /// Traces `samples` more samples per pixel (starting over when `fresh`) in a command buffer of its own, which it commits and
    /// returns (nil if nothing could be traced: no room, or no GPU memory). `onDone` runs once the GPU has finished it: it is
    /// passed here because a committed command buffer takes no more completion handlers.
    @discardableResult
    func trace(_ frame: Frame, samples: Int, fresh: Bool, onDone: (@Sendable () -> Void)? = nil) -> MTLCommandBuffer? {
        guard let environment, frame.width > 0, frame.height > 0, samples > 0 else { return nil }
        if accumulationSize != (frame.width, frame.height) || accumulation == nil {
            let pixels = frame.width * frame.height
            accumulation = device.makeBuffer(length: pixels * 16, options: .storageModeShared)
            guideNormals = device.makeBuffer(length: pixels * 8, options: .storageModePrivate)
            guideAlbedos = device.makeBuffer(length: pixels * 8, options: .storageModePrivate)
            moments = device.makeBuffer(length: pixels * 4, options: .storageModePrivate)
            filterColor = []
            filterVariance = []
            accumulationSize = (frame.width, frame.height)
            sampleCount = 0
        }
        if fresh { sampleCount = 0 }
        if sampleCount == 0 { filteredAt = 0 }
        encodePendingBuild()
        guard let accumulation, let guideNormals, let guideAlbedos, let moments,
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { return nil }
        var p = params(frame, start: sampleCount, samples: samples)
        let pipeline = sampleCount < Self.guidedSamples ? guidedPipeline : tracePipeline
        enc.setComputePipelineState(pipeline)
        enc.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0)
        if let structure {
            enc.setAccelerationStructure(structure, bufferIndex: 1)
            enc.useResources(used, usage: .read)
        }
        if let materials { enc.setBuffer(materials, offset: 0, index: 2) } else {
            var none = [Float](repeating: 0, count: 12)
            enc.setBytes(&none, length: 48, index: 2)
        }
        enc.setBuffer(environment.density, offset: 0, index: 3)
        enc.setBuffer(environment.marginal, offset: 0, index: 4)
        enc.setBuffer(environment.conditional, offset: 0, index: 5)
        enc.setBuffer(accumulation, offset: 0, index: 6)
        enc.setBuffer(guideNormals, offset: 0, index: 7)
        enc.setBuffer(guideAlbedos, offset: 0, index: 8)
        enc.setBuffer(moments, offset: 0, index: 9)
        enc.setTexture(environment.texture, index: 0)
        let w = pipeline.threadExecutionWidth, h = max(pipeline.maxTotalThreadsPerThreadgroup / w / 4, 1)
        enc.dispatchThreads(MTLSize(width: frame.width, height: frame.height, depth: 1), threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        enc.endEncoding()
        sampleCount += samples
        passCount += 1
        waiting.withLock { $0.now += 1; $0.most = max($0.most, $0.now) }
        nonisolated(unsafe) let me = self
        cmd.addCompletedHandler { c in
            me.waiting.withLock { $0.now -= 1 }
            me.lastPassSeconds = c.gpuEndTime - c.gpuStartTime
            me.lastPassSamples = samples
            onDone?()
        }
        cmd.commit()
        return cmd
    }

    /// The denoiser's passes over the accumulation, encoded on `cmd`: returns the buffer that holds the filtered light (half4,
    /// divided by the surface's colour, see `denoiseLinear` in the kernels), or nil when there is nothing to filter.
    private func encodeDenoise(on cmd: MTLCommandBuffer) -> MTLBuffer? {
        guard let accumulation, let guideNormals, let guideAlbedos, let moments, sampleCount > 0 else { return nil }
        let (width, height) = accumulationSize
        if filterColor.count != 2 {
            filterColor = (0..<2).compactMap { _ in device.makeBuffer(length: width * height * 8, options: .storageModePrivate) }
            filterVariance = (0..<2).compactMap { _ in device.makeBuffer(length: width * height * 4, options: .storageModePrivate) }
        }
        guard filterColor.count == 2, filterVariance.count == 2, let enc = cmd.makeComputeCommandEncoder() else { return nil }
        let grid = MTLSize(width: width, height: height, depth: 1)
        func group(_ p: MTLComputePipelineState) -> MTLSize {
            MTLSize(width: p.threadExecutionWidth, height: max(p.maxTotalThreadsPerThreadgroup / p.threadExecutionWidth / 4, 1), depth: 1)
        }
        var d = DenoiseParams(width: UInt32(width), height: UInt32(height), count: UInt32(sampleCount), step: 1)
        enc.setComputePipelineState(denoisePrepare)
        enc.setBytes(&d, length: MemoryLayout<DenoiseParams>.stride, index: 0)
        enc.setBuffer(accumulation, offset: 0, index: 1)
        enc.setBuffer(guideAlbedos, offset: 0, index: 2)
        enc.setBuffer(moments, offset: 0, index: 3)
        enc.setBuffer(filterColor[0], offset: 0, index: 4)
        enc.setBuffer(filterVariance[0], offset: 0, index: 5)
        enc.dispatchThreads(grid, threadsPerThreadgroup: group(denoisePrepare))
        enc.setComputePipelineState(denoiseStep)
        var from = 0
        for pass in 0..<Self.denoisePasses {
            d.step = UInt32(1 << pass)
            enc.setBytes(&d, length: MemoryLayout<DenoiseParams>.stride, index: 0)
            enc.setBuffer(filterColor[from], offset: 0, index: 1)
            enc.setBuffer(filterVariance[from], offset: 0, index: 2)
            enc.setBuffer(guideNormals, offset: 0, index: 3)
            enc.setBuffer(guideAlbedos, offset: 0, index: 4)
            enc.setBuffer(filterColor[1 - from], offset: 0, index: 5)
            enc.setBuffer(filterVariance[1 - from], offset: 0, index: 6)
            enc.dispatchThreads(grid, threadsPerThreadgroup: group(denoiseStep))
            from = 1 - from
        }
        enc.endEncoding()
        return filterColor[from]
    }

    /// Writes the picture (sRGB, the tone curve applied, the backdrop where the camera sees past the floor) into `target`, which
    /// must be as large as the frame and allow shader writes. `denoise`: through the denoiser, which cleans the grain out of an
    /// early picture and lets a finished one be.
    func resolve(_ frame: Frame, into target: MTLTexture, on cmd: MTLCommandBuffer, denoise: Bool = false) {
        guard let accumulation, accumulationSize == (frame.width, frame.height), sampleCount > 0 else { return }
        var filtered: MTLBuffer?
        if denoise {
            if Self.refilters(samples: sampleCount, filteredAt: filteredAt) {
                filtered = encodeDenoise(on: cmd)
                filteredAt = filtered == nil ? 0 : sampleCount
                filteredIndex = filtered.flatMap { f in filterColor.firstIndex { $0 === f } } ?? 0
            } else if filterColor.indices.contains(filteredIndex) {
                filtered = filterColor[filteredIndex]
            }
        }
        guard let enc = cmd.makeComputeCommandEncoder() else { return }
        var r = ResolveParams(backdrop: SIMD4(frame.backdrop, frame.exposure), width: UInt32(frame.width), height: UInt32(frame.height),
                              count: UInt32(sampleCount))
        if let filtered, let guideAlbedos {
            enc.setComputePipelineState(denoiseResolve)
            enc.setBytes(&r, length: MemoryLayout<ResolveParams>.stride, index: 0)
            enc.setBuffer(filtered, offset: 0, index: 1)
            enc.setBuffer(guideAlbedos, offset: 0, index: 2)
        } else {
            enc.setComputePipelineState(resolvePipeline)
            enc.setBytes(&r, length: MemoryLayout<ResolveParams>.stride, index: 0)
            enc.setBuffer(accumulation, offset: 0, index: 1)
        }
        enc.setTexture(target, index: 0)
        let w = resolvePipeline.threadExecutionWidth, h = max(resolvePipeline.maxTotalThreadsPerThreadgroup / w, 1)
        enc.dispatchThreads(MTLSize(width: min(frame.width, target.width), height: min(frame.height, target.height), depth: 1),
                            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        enc.endEncoding()
    }

    /// The accumulation as linear light per pixel (rgb) and how much of the pixel is backdrop (a), averaged: for the tests.
    /// Waits for the GPU.
    func radiance() -> [SIMD4<Float>] {
        guard let accumulation, sampleCount > 0, let cmd = queue.makeCommandBuffer() else { return [] }
        cmd.commit()
        cmd.waitUntilCompleted()
        let count = accumulationSize.width * accumulationSize.height
        let p = accumulation.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
        return (0..<count).map { p[$0] / Float(sampleCount) }
    }

    /// The accumulation through the denoiser, as `radiance` gives it: for the tests. Waits for the GPU.
    func denoisedRadiance() -> [SIMD4<Float>] {
        let count = accumulationSize.width * accumulationSize.height
        guard let cmd = queue.makeCommandBuffer(), let filtered = encodeDenoise(on: cmd), let guideAlbedos,
              let out = device.makeBuffer(length: count * 16, options: .storageModeShared),
              let enc = cmd.makeComputeCommandEncoder() else { return [] }
        var d = DenoiseParams(width: UInt32(accumulationSize.width), height: UInt32(accumulationSize.height), count: UInt32(sampleCount), step: 1)
        enc.setComputePipelineState(denoiseLinear)
        enc.setBytes(&d, length: MemoryLayout<DenoiseParams>.stride, index: 0)
        enc.setBuffer(filtered, offset: 0, index: 1)
        enc.setBuffer(guideAlbedos, offset: 0, index: 2)
        enc.setBuffer(out, offset: 0, index: 3)
        enc.dispatchThreads(MTLSize(width: accumulationSize.width, height: accumulationSize.height, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: denoiseLinear.threadExecutionWidth, height: 1, depth: 1))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        let p = out.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
        return (0..<count).map { p[$0] }
    }

    /// Waits for everything sent so far (the tests' and exports' timing).
    func waitUntilDone() {
        guard let cmd = queue.makeCommandBuffer() else { return }
        cmd.commit()
        cmd.waitUntilCompleted()
    }
}

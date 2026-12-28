// The Render view's printed look from a real slice: the shown bodies sliced by Bambu Studio, their beads built for drawing.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Observation
import simd

/// One body's sliced beads, placed on the model and built for drawing. Immutable, so the renderer can tell by identity
/// whether it already has them uploaded.
final class PrintedBeads: Sendable {
    /// The outside beads, and the inside ones after them when they were asked for (see `PrintedModel.request`).
    let mesh: BeadMesh
    /// Every bead of the part, on the model: the inside ones are built from these when a translucent filament needs them.
    let toolpaths: GCodeToolpaths
    /// How long Bambu Studio took, and how long the beads took to build afterwards (seconds).
    let sliceSeconds: Double
    let buildSeconds: Double
    /// The face of the body each band of the outside beads belongs to (see `BeadMesh.faces`): worked out only for a body with faces of
    /// their own colour, nil otherwise.
    let faces: [UInt32]?
    var hasInside: Bool { mesh.innerSegments > 0 }

    init(mesh: BeadMesh, toolpaths: GCodeToolpaths, sliceSeconds: Double, buildSeconds: Double, faces: [UInt32]? = nil) {
        self.mesh = mesh; self.toolpaths = toolpaths; self.sliceSeconds = sliceSeconds; self.buildSeconds = buildSeconds; self.faces = faces
    }

    /// The beads always drawn: what shows on the outside of the print, and the inner walls, which show between the outer wall's
    /// beads where a slope steps in by less than a line each layer.
    static let outsideFeatures = GCodeToolpaths.visibleFeatures.union([.innerWall])
    /// The beads that fill the part, shown through a translucent filament: the infill.
    static let insideFeatures: Set<GCodeToolpaths.Feature> = [.sparseInfill, .internalSolidInfill]
}

// Bambu Studio is run as a program of its own, which only the Mac can do.
#if os(macOS)
/// Slices the bodies the Render view shows with the user's Bambu Studio and its picked presets, so the printed look can draw
/// the beads the printer will really lay. A slice takes most of a second, so it waits until edits settle, drops a slice that
/// a newer edit has made stale, and keeps what it made by the mesh and the presets: going back to the Render view, or undoing
/// an edit, shows the beads again without slicing. Until a body's beads are ready (or when Bambu Studio is missing or fails),
/// the drawn print look stands in.
@MainActor @Observable final class PrintedModel {
    enum Status: Equatable {
        case idle
        case slicing
        case ready
        case failed(String)

        /// What the Render options say about it, or nil for nothing.
        var message: String? {
            switch self {
            case .idle, .ready: nil
            case .slicing: "Slicing with Bambu Studio…"
            case .failed(let why): "Showing the drawn print look: \(why)"
            }
        }
    }

    private(set) var status = Status.idle
    /// Goes up whenever the beads to draw (or the status) change: the viewport's cue to look again.
    private(set) var revision = 0

    /// Slices an STL with the given presets and returns its beads in the slicer's bed coordinates. Tests put a fake one here.
    typealias Slicer = @Sendable (_ stl: URL, _ presets: BambuStudioSlicer.Presets?) async throws -> GCodeToolpaths

    /// The user's Bambu Studio: its G-code is read and its folder deleted.
    nonisolated static let bambuStudio: Slicer = { stl, presets in
        let out = try await BambuStudioSlicer.slice(stl: stl, presets: presets)
        defer { try? FileManager.default.removeItem(at: out.folder) }
        return try GCodeToolpaths(contentsOf: out.gcode)
    }

    @ObservationIgnored private let slicer: Slicer
    @ObservationIgnored private let presets: @Sendable () -> BambuStudioSlicer.Presets?
    @ObservationIgnored private let debounce: Duration

    init(slicer: @escaping Slicer = PrintedModel.bambuStudio,
         presets: @escaping @Sendable () -> BambuStudioSlicer.Presets? = { BambuStudioSlicer.selectedPresets() },
         debounce: Duration = .milliseconds(500)) {
        self.slicer = slicer
        self.presets = presets
        self.debounce = debounce
    }

    /// Asks for the beads of these bodies (`active`: the Render view with its printed look is showing them). Cheap to call on
    /// every update of the view: nothing happens unless the scene's revision, `active` or `insideShown` changed. `insideShown`
    /// are the bodies of a translucent filament, whose inside beads are built too.
    /// `painted` are the bodies with faces of a look of their own, whose beads are matched to those faces.
    /// `choices` are the print settings kept with the part.
    func request(_ meshes: [BodyMesh], revision sceneRevision: Int, active: Bool, insideShown: Set<FeatureID> = [], painted: Set<FeatureID> = [],
                 choices: PrintChoices = PrintChoices()) {
        let asked = Asked(revision: sceneRevision, active: active, inside: insideShown, painted: painted, choices: choices)
        guard asked != lastAsked else { return }
        lastAsked = asked
        job?.cancel()
        job = nil
        shown = []
        guard active else {
            // Changed later, not while the view that called this is being updated.
            Task { @MainActor [weak self] in
                guard let self, self.lastAsked?.active == false, self.status == .slicing else { return }
                self.status = .idle
                self.revision += 1
            }
            return
        }
        // Hashing a mesh takes well under a millisecond, so the bodies' keys are known at once: beads made before for the same
        // mesh show straight away, and beads of a mesh that has since changed are never drawn on the new one.
        var bodies: [Wanted] = []
        for m in meshes {
            let mesh = Self.hash(m.mesh)
            wanted[m.id] = mesh
            bodies.append(Wanted(id: m.id, mesh: mesh, body: m.mesh, inside: insideShown.contains(m.id), painted: painted.contains(m.id)))
        }
        shown = bodies
        job = Task { [weak self] in await self?.run(bodies) }
    }

    /// The user is back, perhaps from picking other presets in Bambu Studio: what is shown is sliced again when they differ from the
    /// ones it was sliced with.
    func recheckPresets() {
        guard !shown.isEmpty, let presetKey, presetKey != Self.key(pickedPresets()) else { return }
        job?.cancel()
        job = Task { [weak self, shown] in await self?.run(shown) }
    }

    /// The presets picked in Bambu Studio, with the part's own settings over them.
    private func pickedPresets() -> BambuStudioSlicer.Presets? {
        var p = presets()
        p?.choices = lastAsked?.choices ?? PrintChoices()
        return p
    }

    private static func key(_ presets: BambuStudioSlicer.Presets?) -> String {
        guard let p = presets else { return "-" }
        return ([p.machine, p.process, p.filaments.joined(separator: ";")] + p.choices.slicerSettings.map { "\($0.key)=\($0.value)" })
            .joined(separator: "|")
    }

    /// The beads ready for each of these bodies (nil: none yet, the drawn look stands in), in the same order. A body is taken
    /// as it was in the last `request`, so the meshes are not hashed again on every update of the view.
    func beads(for meshes: [BodyMesh]) -> [PrintedBeads?] {
        meshes.map { m in
            guard let mesh = wanted[m.id], let presets = presetKey else { return nil }
            return cache[Key(mesh: mesh, presets: presets)]
        }
    }

    // MARK: the work

    /// What `request` was last asked, to do nothing when it is asked the same again.
    private struct Asked: Equatable { var revision: Int; var active: Bool; var inside: Set<FeatureID>; var painted: Set<FeatureID>; var choices: PrintChoices }
    private struct Wanted: Sendable { var id: FeatureID; var mesh: Int; var body: Mesh; var inside: Bool; var painted: Bool }
    /// Beads are kept by the mesh they were sliced from and the presets they were sliced with.
    private struct Key: Hashable { var mesh: Int; var presets: String }

    @ObservationIgnored private var lastAsked: Asked?
    @ObservationIgnored private var job: Task<Void, Never>?
    /// The bodies asked for while the printed look is showing (none when it isn't).
    @ObservationIgnored private var shown: [Wanted] = []
    /// The mesh (its hash) of each body last asked for.
    @ObservationIgnored private var wanted: [FeatureID: Int] = [:]
    /// The presets of the last slice, as a key; nil until one was read.
    @ObservationIgnored private var presetKey: String?
    @ObservationIgnored private var cache: [Key: PrintedBeads] = [:]
    /// The keys of `cache`, least recently made first.
    @ObservationIgnored private var cacheOrder: [Key] = []
    /// How many bodies' beads are kept: a few edits to undo, and the bodies of a part.
    static let cacheSize = 12

    private func store(_ beads: PrintedBeads, _ key: Key) {
        cache[key] = beads
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > Self.cacheSize { cache[cacheOrder.removeFirst()] = nil }
        revision += 1
    }

    private func run(_ bodies: [Wanted]) async {
        // Edits come in bursts (a drag, typing a value): slice only once they stop.
        do { try await Task.sleep(for: debounce) } catch { return }
        // A run dropped after its pause ran out, but before it had the main actor back, wakes as if nothing happened.
        if Task.isCancelled { return }
        let presets = pickedPresets()
        let presetKey = Self.key(presets)
        if self.presetKey != presetKey {
            self.presetKey = presetKey
            revision += 1  // the beads shown follow the presets
        }
        var failure: String?
        for body in bodies {
            let key = Key(mesh: body.mesh, presets: presetKey)
            if let kept = cache[key], kept.hasInside || !body.inside, kept.faces != nil || !body.painted { continue }
            if status != .slicing { status = .slicing; revision += 1 }
            do {
                let beads: PrintedBeads
                if let kept = cache[key] {
                    // Only the inside, or which face each bead lies on, is missing: made from the slice there is.
                    beads = await Self.complete(kept, body.body, inside: body.inside, painted: body.painted)
                } else {
                    beads = try await Self.make(body.body, inside: body.inside, painted: body.painted, presets: presets, slicer: slicer)
                }
                try Task.checkCancellation()
                store(beads, key)
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                failure = failure ?? (error as? LocalizedError)?.errorDescription ?? "\(error)"
                // One body that won't slice doesn't keep the others from it; with no Bambu Studio, or no presets, none will.
                if Self.stopsEveryBody(error) { break }
            }
        }
        let end = failure.map(Status.failed) ?? .ready
        if status != end { status = end; revision += 1 }
    }

    private static func stopsEveryBody(_ error: any Error) -> Bool {
        switch error as? BambuStudioSlicerError {
        case .notInstalled, .noPickedPresets, .profileNotFound: true
        case .failed, .timedOut, nil: false
        }
    }

    /// Why a body could not be given beads, past what Bambu Studio itself says.
    enum Failure: Error, LocalizedError {
        case nothingSliced
        var errorDescription: String? { "Bambu Studio made no print path for this part." }
    }

    /// Slices one body and builds its beads, away from the main thread: the mesh is written as an STL into a folder of its
    /// own, sliced, and its beads moved from the bed onto the model.
    @concurrent private static func make(_ mesh: Mesh, inside: Bool, painted: Bool, presets: BambuStudioSlicer.Presets?, slicer: Slicer)
        async throws -> PrintedBeads {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dimensions-print-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        /// One mesh sliced, its beads moved from the bed onto where the mesh is.
        func placed(_ mesh: Mesh, _ name: String) async throws -> GCodeToolpaths {
            let stl = folder.appendingPathComponent("\(name).stl")
            try binarySTL(mesh).write(to: stl)
            let sliced = try await slicer(stl, presets)
            try Task.checkCancellation()
            let (lo, hi) = bounds(mesh)
            guard let offset = sliced.offset(toModelMin: lo, max: hi) else { throw Failure.nothingSliced }
            return sliced.translated(by: offset).filtered(PrintedBeads.outsideFeatures.union(PrintedBeads.insideFeatures))
        }
        let start = Date()
        var placed_: GCodeToolpaths
        do {
            placed_ = try await placed(mesh, "body")
        } catch BambuStudioSlicerError.failed(let status, let message) {
            // A body of separate pieces with one hanging over a gap (tiles standing in a grid) has empty layers, which Bambu
            // Studio will not slice; each piece is printed on its own anyway, so each is sliced on its own.
            let pieces = Self.pieces(of: mesh)
            guard pieces.count > 1 else { throw BambuStudioSlicerError.failed(status: status, message: message) }
            placed_ = GCodeToolpaths()
            for (i, piece) in pieces.enumerated() { placed_.append(try await placed(piece, "piece-\(i)")) }
        }
        let sliceSeconds = Date().timeIntervalSince(start)
        let built = Date()
        let placed = placed_
        let beads = BeadMesh.make(placed.filtered(PrintedBeads.outsideFeatures),
                                  inner: inside ? placed.filtered(PrintedBeads.insideFeatures) : nil, painted: painted ? mesh : nil)
        let faces = painted ? beads.faces(of: mesh) : nil
        return PrintedBeads(mesh: beads, toolpaths: placed, sliceSeconds: sliceSeconds, buildSeconds: Date().timeIntervalSince(built), faces: faces)
    }

    /// Adds what beads made before lack: those inside the part, and the face of `mesh` each outside one lies on.
    @concurrent private static func complete(_ kept: PrintedBeads, _ mesh: Mesh, inside: Bool, painted: Bool) async -> PrintedBeads {
        let built = Date()
        // Built again from the slice, with what they had: beads matched to faces are cut where the faces meet.
        let inside = inside || kept.hasInside, painted = painted || kept.faces != nil
        let beads = BeadMesh.make(kept.toolpaths.filtered(PrintedBeads.outsideFeatures),
                                  inner: inside ? kept.toolpaths.filtered(PrintedBeads.insideFeatures) : nil, painted: painted ? mesh : nil)
        let faces = painted ? beads.faces(of: mesh) : nil
        return PrintedBeads(mesh: beads, toolpaths: kept.toolpaths, sliceSeconds: kept.sliceSeconds,
                            buildSeconds: Date().timeIntervalSince(built), faces: faces)
    }

    /// A mesh's separate pieces: triangles that share a corner (by position, as each face has corners of its own) are one
    /// piece. Only the triangles are kept, which is what slicing needs.
    nonisolated static func pieces(of mesh: Mesh) -> [Mesh] {
        let vertexCount = mesh.positions.count / 3
        var parent = Array(0..<vertexCount)
        func root(_ v: Int) -> Int {
            var v = v
            while parent[v] != v { parent[v] = parent[parent[v]]; v = parent[v] }
            return v
        }
        func join(_ a: Int, _ b: Int) { let ra = root(a), rb = root(b); if ra != rb { parent[ra] = rb } }
        // Corners at one place (to a thousandth of a millimetre) are one corner.
        var at: [SIMD3<Int32>: Int] = [:]
        for v in 0..<vertexCount {
            let key = SIMD3(Int32((mesh.positions[3 * v] * 1000).rounded()), Int32((mesh.positions[3 * v + 1] * 1000).rounded()),
                            Int32((mesh.positions[3 * v + 2] * 1000).rounded()))
            if let first = at[key] { join(v, first) } else { at[key] = v }
        }
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            join(Int(mesh.indices[t]), Int(mesh.indices[t + 1]))
            join(Int(mesh.indices[t]), Int(mesh.indices[t + 2]))
        }
        var pieceOf: [Int: Int] = [:]
        var out: [Mesh] = []
        var remap: [[Int: UInt32]] = []
        for t in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
            let r = root(Int(mesh.indices[t]))
            let p = pieceOf[r] ?? {
                pieceOf[r] = out.count
                out.append(.empty)
                remap.append([:])
                return out.count - 1
            }()
            for k in 0..<3 {
                let v = Int(mesh.indices[t + k])
                let index = remap[p][v] ?? {
                    let n = UInt32(out[p].positions.count / 3)
                    out[p].positions += mesh.positions[3 * v ..< 3 * v + 3]
                    remap[p][v] = n
                    return n
                }()
                out[p].indices.append(index)
            }
        }
        return out
    }

    nonisolated static func bounds(_ mesh: Mesh) -> (SIMD3<Float>, SIMD3<Float>) {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for i in stride(from: 0, to: mesh.positions.count - 2, by: 3) {
            let p = SIMD3(mesh.positions[i], mesh.positions[i + 1], mesh.positions[i + 2])
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        return (lo, hi)
    }

    /// A mesh's triangles as a binary STL (the normals left at zero: slicers work them out from the corners' order).
    nonisolated static func binarySTL(_ mesh: Mesh) -> Data {
        let triangles = mesh.indices.count / 3
        var data = Data(count: 84 + 50 * triangles)
        data.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: UInt32(triangles).littleEndian, toByteOffset: 80, as: UInt32.self)
            var at = 84 + 12
            for t in 0..<triangles {
                for k in 0..<3 {
                    let v = Int(mesh.indices[3 * t + k]) * 3
                    for c in 0..<3 {
                        raw.storeBytes(of: mesh.positions[v + c].bitPattern.littleEndian, toByteOffset: at, as: UInt32.self)
                        at += 4
                    }
                }
                at += 2 + 12  // the attribute bytes, then the next triangle's normal
            }
        }
        return data
    }

    /// The mesh's identity for the cache: its corners and triangles.
    nonisolated static func hash(_ mesh: Mesh) -> Int {
        var h = Hasher()
        mesh.positions.withUnsafeBytes { h.combine(bytes: $0) }
        mesh.indices.withUnsafeBytes { h.combine(bytes: $0) }
        return h.finalize()
    }
}
#endif

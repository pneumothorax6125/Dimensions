// The printed look's slicing pipeline with a fake slicer: it waits for edits to settle, keeps what it sliced, and drops a stale slice.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct PrintedModelTests {
    /// What the fake slicer was asked to do.
    actor Calls {
        var started = 0, finished = 0, cancelled = 0
        var presets: [String] = []
        func start(_ p: BambuStudioSlicer.Presets?) { started += 1; presets.append(p?.process ?? "none") }
        func finish() { finished += 1 }
        func cancel() { cancelled += 1 }
    }

    /// A fake slicer: after `delay`, a 20 × 10 mm wall loop centred on a 256 mm bed, as Bambu Studio would place a part, and
    /// one line of infill inside it.
    static func fakeSlicer(_ calls: Calls, delay: Duration = .milliseconds(10)) -> PrintedModel.Slicer {
        { _, presets in
            await calls.start(presets)
            do { try await Task.sleep(for: delay) } catch { await calls.cancel(); throw error }
            await calls.finish()
            return GCodeToolpaths.parse("""
                M83
                ; CHANGE_LAYER
                ; Z_HEIGHT: 0.2
                ; LAYER_HEIGHT: 0.2
                ; FEATURE: Outer wall
                ; LINE_WIDTH: 0.42
                G1 X118.21 Y123.21 Z.2
                G1 X137.79 Y123.21 E.5
                G1 X137.79 Y132.79 E.5
                G1 X118.21 Y132.79 E.5
                G1 X118.21 Y123.21 E.5
                ; FEATURE: Sparse infill
                G1 X120 Y125
                G1 X136 Y131 E.5
                """)
        }
    }

    /// A box body from `lo` to `hi` (corners only; the fake slicer does not read it).
    static func body(_ id: FeatureID, _ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> BodyMesh {
        var positions: [Float] = []
        for i in 0..<8 {
            positions += [i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z]
        }
        let indices: [UInt32] = [0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6, 0, 1, 4, 1, 5, 4, 2, 6, 3, 3, 6, 7, 0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5]
        let mesh = Mesh(positions: positions, normals: Array(repeating: 0, count: 24), indices: indices,
                        triangleFace: Array(repeating: 0, count: 12), segments: [], segmentEdge: [], faceNames: [], edgeNames: [])
        return BodyMesh(index: 0, id: id, name: id, mesh: mesh)
    }

    /// Long, as the render tests that run alongside keep the main actor busy for seconds at a time.
    private func waitUntil(_ condition: () -> Bool, seconds: Double = 60) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
    }

    nonisolated private static let presets = BambuStudioSlicer.Presets(machine: "M", process: "P", filaments: ["F"])

    @Test func editsInQuickSuccessionAreSlicedOnceWhenTheySettle() async throws {
        let calls = Calls()
        // A pause much longer than the gaps between the edits, which stretch when other tests keep the main actor busy.
        let model = PrintedModel(slicer: Self.fakeSlicer(calls), presets: { Self.presets }, debounce: .seconds(2))
        // Three edits 50 ms apart (the body growing to the fake slice's 20 × 10 mm): only the last is sliced, after the pause.
        // A gap the main actor stretched past the pause rightly lets an earlier edit be sliced: then the run says nothing.
        var longestGap = Duration.zero
        var previous = ContinuousClock.now
        for (i, width) in [Float(18), 19, 20].enumerated() {
            let now = ContinuousClock.now
            if i > 0 { longestGap = max(longestGap, now - previous) }
            previous = now
            model.request([Self.body("a", SIMD3(-10 - width, 5, 3), SIMD3(-10, 15, 3.4))], revision: i, active: true)
            try await Task.sleep(for: .milliseconds(50))
        }
        let inTime = longestGap < .milliseconds(1500) && ContinuousClock.now - previous < .milliseconds(1500)
        let startedWhileEditing = await calls.started
        if inTime { #expect(startedWhileEditing == 0, "nothing is sliced while the edits come") }
        let last = Self.body("a", SIMD3(-30, 5, 3), SIMD3(-10, 15, 3.4))
        try await waitUntil { model.status == .ready }
        let started = await calls.started
        if inTime { #expect(started == 1, "only the last edit is sliced") }
        let beads = try #require(model.beads(for: [last])[0])
        // The beads are where the model is, not where the slicer put them on its bed.
        let xs = beads.mesh.vertices.map(\.px), ys = beads.mesh.vertices.map(\.py), zs = beads.mesh.vertices.map(\.pz)
        #expect(abs(xs.min()! + 30) < 0.02 && abs(xs.max()! + 10) < 0.02 && abs(ys.min()! - 5) < 0.02 && abs(ys.max()! - 15) < 0.02,
                "on the model: x \(xs.min()!)…\(xs.max()!), y \(ys.min()!)…\(ys.max()!)")
        #expect(abs(zs.min()! - 3) < 0.02, "standing on the model's bottom: \(zs.min()!)")
        // Back to an earlier shape of the body, which was never sliced: no beads, not the beads of the other shape.
        let earlier = Self.body("a", SIMD3(-28, 5, 3), SIMD3(-10, 15, 3.4))
        model.request([earlier], revision: 9, active: true)
        #expect(model.beads(for: [earlier])[0] == nil)
    }

    /// A request dropped (the Render view left) after its pause ran out but before the run got the main actor back to go on:
    /// the pause then ends as if nothing happened, and the dropped run sliced anyway. With the tests alongside holding the
    /// main actor that is what sliced the new presets twice in `goingBackToTheRenderViewDoesNotSliceAgain`.
    @Test func aRequestDroppedAsItsPauseEndsIsNotSliced() async throws {
        let calls = Calls()
        let model = PrintedModel(slicer: Self.fakeSlicer(calls), presets: { Self.presets }, debounce: .milliseconds(10))
        let body = Self.body("a", SIMD3(-20, 5, 3), SIMD3(-10, 15, 3.4))
        model.request([body], revision: 1, active: true)
        await Task.yield()  // the run starts its pause
        usleep(100_000)     // and the main actor is held while the pause runs out
        model.request([body], revision: 1, active: false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(await calls.started == 0, "the dropped request was sliced")
        #expect(model.status == .idle)
    }

    @Test func goingBackToTheRenderViewDoesNotSliceAgain() async throws {
        let calls = Calls()
        let presetsBox = PresetsBox(Self.presets)
        let model = PrintedModel(slicer: Self.fakeSlicer(calls), presets: { presetsBox.value }, debounce: .milliseconds(50))
        let body = Self.body("a", SIMD3(-20, 5, 3), SIMD3(-10, 15, 3.4))
        model.request([body], revision: 1, active: true)
        try await waitUntil { model.status == .ready }
        let first = try #require(model.beads(for: [body])[0])
        // Leaving the Render view and coming back, after edits elsewhere: the same mesh shows the same beads, at once.
        model.request([body], revision: 1, active: false)
        #expect(model.status == .ready || model.status == .idle)
        model.request([body], revision: 7, active: true)
        #expect(model.beads(for: [body])[0] === first, "shown at once, before any pause")
        try await Task.sleep(for: .milliseconds(200))
        #expect(await calls.started == 1, "not sliced again")
        // Other presets picked in Bambu Studio: sliced again with them.
        presetsBox.value = BambuStudioSlicer.Presets(machine: "M", process: "Q", filaments: ["F"])
        model.request([body], revision: 8, active: false)
        model.request([body], revision: 8, active: true)
        // The new beads themselves: none at all (nil) is also "not the first", and that holds from the moment the new presets
        // are read, before their slice has even begun.
        let began = Date()
        try await waitUntil { model.status == .ready && model.beads(for: [body])[0].map { $0 !== first } == true }
        let waited = Date().timeIntervalSince(began), started = await calls.started, presets = await calls.presets
        #expect(started == 2, "started \(started) slices (\(presets)), status \(model.status), after \(waited) s")
        #expect(presets == ["P", "Q"])
    }

    @Test func aNewEditCancelsTheSliceUnderWay() async throws {
        let calls = Calls()
        let model = PrintedModel(slicer: Self.fakeSlicer(calls, delay: .seconds(5)), presets: { Self.presets }, debounce: .milliseconds(20))
        let old = Self.body("a", SIMD3(-20, 5, 3), SIMD3(-10, 15, 3.4))
        model.request([old], revision: 1, active: true)
        try await waitUntil { model.status == .slicing }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await calls.started == 1)
        let new = Self.body("a", SIMD3(-21, 5, 3), SIMD3(-11, 15, 3.4))
        model.request([new], revision: 2, active: true)
        try await waitUntil { model.status == .ready }
        #expect(await calls.cancelled == 1, "the stale slice was stopped")
        #expect(await calls.started == 2)
        #expect(await calls.finished == 1)
        #expect(model.beads(for: [new])[0] != nil)
        // The stopped slice left nothing behind: going back to the old shape has no beads until it is sliced again.
        model.request([old], revision: 3, active: true)
        #expect(model.beads(for: [old])[0] == nil)
    }

    @Test func aFailedSliceSaysWhyAndLeavesTheDrawnLook() async throws {
        let model = PrintedModel(slicer: { _, _ in throw BambuStudioSlicerError.notInstalled("/Applications/BambuStudio.app") },
                                 presets: { Self.presets }, debounce: .milliseconds(10))
        let body = Self.body("a", SIMD3(-20, 5, 3), SIMD3(-10, 15, 3.4))
        model.request([body], revision: 1, active: true)
        try await waitUntil { if case .failed = model.status { true } else { false } }
        #expect(model.status.message?.contains("Bambu Studio was not found") == true, "\(String(describing: model.status.message))")
        #expect(model.beads(for: [body])[0] == nil)
    }

    /// A body of separate pieces, one hanging over a gap (the NumPy cube's side tiles stand in a 2 × 2 grid): Bambu Studio will
    /// not slice it as one, so each piece is sliced on its own and its beads put back where that piece is.
    @Test func aBodyOfSeparatePiecesIsSlicedPieceByPiece() async throws {
        let calls = Calls()
        let fake = Self.fakeSlicer(calls)
        let slicer: PrintedModel.Slicer = { stl, presets in
            let data = try Data(contentsOf: stl)
            let triangles = data[80..<84].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            if triangles > 12 {  // more than one box: as Bambu Studio says of empty layers
                await calls.start(presets)
                throw BambuStudioSlicerError.failed(status: 156, message: "Failed slicing the model.")
            }
            return try await fake(stl, presets)
        }
        let model = PrintedModel(slicer: slicer, presets: { Self.presets }, debounce: .milliseconds(10))
        let low = Self.body("a", SIMD3(0, 0, 0), SIMD3(20, 10, 0.4)), high = Self.body("a", SIMD3(0, 0, 30), SIMD3(20, 10, 30.4))
        var both = low.mesh
        both.positions += high.mesh.positions
        both.normals += high.mesh.normals
        both.indices += high.mesh.indices.map { $0 + 8 }
        both.triangleFace += high.mesh.triangleFace
        let body = BodyMesh(index: 0, id: "a", name: "a", mesh: both)
        model.request([body], revision: 1, active: true)
        try await waitUntil { model.status != .slicing && model.status != .idle }
        #expect(model.status == .ready, "\(String(describing: model.status.message))")
        let beads = try #require(model.beads(for: [body])[0])
        let z = (0..<beads.toolpaths.count).map { beads.toolpaths[$0].start.z }
        #expect(z.contains { $0 < 1 } && z.contains { $0 > 30 }, "beads on both pieces, each where it is: \(Set(z))")
        #expect(await calls.started == 3, "once whole, then once for each piece")
    }

    @Test func aTranslucentBodyGetsItsInsideBeadsWithoutSlicingAgain() async throws {
        let calls = Calls()
        let model = PrintedModel(slicer: Self.fakeSlicer(calls), presets: { Self.presets }, debounce: .milliseconds(20))
        let body = Self.body("a", SIMD3(-20, 5, 3), SIMD3(-10, 15, 3.4))
        model.request([body], revision: 1, active: true)
        try await waitUntil { model.status == .ready }
        #expect(model.beads(for: [body])[0]?.hasInside == false, "opaque: the inside is not built")
        model.request([body], revision: 1, active: true, insideShown: ["a"])
        try await waitUntil { model.beads(for: [body])[0]?.hasInside == true }
        #expect(model.beads(for: [body])[0]?.mesh.innerSegments == 1)
        #expect(await calls.started == 1, "built from the slice already made")
    }

    final class PresetsBox: @unchecked Sendable {
        var value: BambuStudioSlicer.Presets
        init(_ v: BambuStudioSlicer.Presets) { value = v }
    }
}

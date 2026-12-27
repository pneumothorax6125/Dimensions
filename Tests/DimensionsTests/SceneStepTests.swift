// What one step of the Exploded View or of Motion costs the main thread, and what it leaves alone.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Metal
import MetalKit
import SwiftUI
import Testing
@testable import Dimensions

@MainActor @Suite struct SceneStepTests {
    /// `count` rods side by side, threaded or plain; Lift raises the first `moving` of them, and with `growing` makes a block taller.
    private func rods(_ count: Int, threaded: Bool, moving: Int, growing: Bool = false) async throws -> DocumentModel {
        var d = CADDocument()
        d.parameters = [Parameter("Lift", "0 mm")]
        for i in 0..<count {
            let id = "rod\(i)"
            d.features.append(Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "\(i * 20) mm", height: "60 mm",
                                                                                    diameter: "12 mm", operation: .newBody))))
            if threaded {
                d.features.append(Feature(id: "th\(i)", name: "Thread\(i)", .thread(ThreadFeature(face: FaceRef(body: id, face: "\(id).side"), size: "M12x1.75"))))
            }
        }
        if growing {
            d.features.append(Feature(id: "block", name: "Block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "-20 mm", width: "10 mm", length: "10 mm",
                                                                                              height: "20 mm + Lift", operation: .newBody))))
        }
        d.features.append(Feature(id: "lift", name: "Move1", .move(MoveFeature(bodies: (0..<moving).map { "rod\($0)" }, dz: "Lift"))))
        d.motion.parameter = "Lift"
        d.motion.to = "8"
        d.motion.steps = 2
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<24000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(model.visibleMeshes.count == count + (growing ? 1 : 0))
        return model
    }

    private func viewport(_ model: DocumentModel) throws -> (Renderer, ViewportMTKView, NSWindow) {
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        view.framebufferOnly = false
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        return (renderer, view, window)
    }

    // MARK: what a step leaves alone

    /// Every step of the Exploded View moves the bodies there are; none is built again.
    @Test func anExplodeStepBuildsNoBodyAgain() async throws {
        let model = try await rods(3, threaded: false, moving: 1)
        let renderer = try #require(Renderer())
        renderer.setScene(model.visibleMeshes)
        #expect(renderer.sceneWork == (0, 0, 3), "new bodies are built")
        renderer.setScene(model.visibleMeshes)
        #expect(renderer.sceneWork == (3, 0, 0), "nothing changed")
        model.explodeOn = true
        model.explodeDirection = .x
        for amount in [0.2, 0.4, 0.6] {
            model.explodeAmount = amount
            #expect(model.explodeOffsets[0] != .zero)
            renderer.setScene(model.visibleMeshes, offsets: model.explodeOffsets)
            #expect(renderer.sceneWork.built == 0)
        }
    }

    /// A step of Motion only touches what moves or changes its shape: what stands still is not even copied.
    @Test func aMotionStepLeavesAloneWhatStandsStill() async throws {
        let model = try await rods(3, threaded: false, moving: 1, growing: true)
        model.openTest(.motion)
        model.motion.outcome = try MotionCheck.run(model.document, parameter: "Lift", from: "0", to: "8", steps: 2, pairs: [])
        let renderer = try #require(Renderer())
        model.showMotionFrame(0.1)
        renderer.setScene(model.visibleMeshes)
        for x in [0.2, 0.3, 0.45] {
            model.showMotionFrame(x)
            renderer.setScene(model.visibleMeshes)
            #expect(renderer.sceneWork == (2, 2, 0), "the rod that is lifted and the block that grows move; two rods stand still")
        }
    }

    /// Hidden, shown, reordered or changed bodies are never taken for one another.
    @Test func anotherBodyIsNotTakenForTheOneBefore() async throws {
        let model = try await rods(3, threaded: false, moving: 1)
        let all = model.visibleMeshes, renderer = try #require(Renderer())
        renderer.setScene(all)
        renderer.setScene([all[0], all[2]])
        #expect(renderer.sceneWork == (2, 0, 0))
        renderer.setScene(all)
        #expect(renderer.sceneWork == (2, 0, 1))
        var other = all
        other[0].index = 1; other[1].index = 0  // clicks tell the bodies apart by this number
        renderer.setScene(other)
        #expect(renderer.sceneWork == (1, 0, 2))
    }

    /// One picture of what the renderer has now, small.
    private func picture(_ renderer: Renderer, _ view: ViewportMTKView) async throws -> [UInt8] {
        var last: [UInt8] = []
        for _ in 0..<40 {
            var drawn = false
            renderer.onFrame = { _ in drawn = true }
            view.draw(view.bounds)
            renderer.waitForGPU()
            renderer.onFrame = nil
            try await Task.sleep(for: .milliseconds(30))
            guard drawn, let t = view.fullSizeTexture else { continue }
            var bytes = [UInt8](repeating: 0, count: t.width * t.height * 4)
            t.getBytes(&bytes, bytesPerRow: t.width * 4, from: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0)
            if bytes == last, !ViewportSnapshot.isBlank(bytes) { return bytes }
            last = bytes
        }
        Issue.record("no settled picture")
        return last
    }

    /// After many steps the picture is, pixel for pixel, that of a renderer given the last scene alone: faces, edges, a face with a
    /// colour of its own, shadows, the section cut, the print preview, real beads and the ray tracer.
    @Test func afterStepsThePictureIsThatOfAFreshScene() async throws {
        let model = try await rods(3, threaded: false, moving: 1, growing: true)
        model.openTest(.motion)
        model.motion.outcome = try MotionCheck.run(model.document, parameter: "Lift", from: "0", to: "8", steps: 2, pairs: [])
        let (stepped, view, window) = try viewport(model), (fresh, freshView, freshWindow) = try viewport(model)
        // A few "beads" of its own on the first rod: a triangle beside it.
        let corner = { (x: Float, z: Float) in FaceVertex(px: x, py: -12, pz: z, nx: 0, ny: -1, nz: 0, id: 0) }
        let beads = PrintedBeads(mesh: BeadMesh(vertices: [corner(-8, 0), corner(8, 0), corner(0, 40)], beside: Array(repeating: SIMD4(0, 0, 127, 1), count: 3),
                                                indices: [0, 1, 2], outerIndexCount: 3), toolpaths: GCodeToolpaths(), sliceSeconds: 0, buildSeconds: 0)
        var room = RenderSettings()
        room.reflectionBlur = 0
        var traced = room
        traced.rayTraced = true
        for (look, set) in [
            ("plain", { r in r.visualStyle = .shadedWithVisibleEdges }),
            ("section", { r in r.sectionPlane = SIMD4(0, 1, 0, 0) }),
            ("print preview", { r in r.printPreview = true }),
            ("render", { r in r.renderSettings = room }),
            ("beads", { r in r.renderSettings = room; r.renderSettings?.printedLook = true; r.printedBeads = [beads, nil, nil, nil] }),
            ("ray traced", { r in r.renderSettings = traced; r.traceExport = Renderer.TraceExport(samples: 4, seed: 0) }),
        ] as [(String, (Renderer) -> Void)] {
            for r in [stepped, fresh] {
                r.visualStyle = .shadedWithVisibleEdges; r.sectionPlane = nil; r.printPreview = false; r.renderSettings = nil; r.printedBeads = []
                r.traceExport = nil
                r.faceLooks = [[0: Renderer.FaceLook(color: SIMD4(0.9, 0.2, 0.1, 1), material: 0, roughness: -1)], [:], [:], [:]]
                r.camera.target = SIMD3(25, 0, 30); r.camera.distance = 260; r.camera.yaw = -1.2; r.camera.pitch = 0.5
                set(r)
            }
            var first: [UInt8] = []
            for (x, apart) in [(0.1, 0), (0.3, 4), (0.45, 9), (0.7, 15)] as [(Double, Float)] {
                model.showMotionFrame(x)
                let offsets = (0..<4).map { SIMD3<Float>(Float($0) * apart, 0, 0) }
                stepped.setScene(model.visibleMeshes, offsets: offsets)
                let b = try #require(model.sceneBounds)
                stepped.sceneBounds = (b.min, b.max + offsets[3])
                let shown = try await picture(stepped, view)  // each step is drawn, so what is made when drawing goes stale if it can
                if first.isEmpty { first = shown }
                guard x == 0.7 else { continue }
                fresh.setScene([]); fresh.setScene(model.visibleMeshes, offsets: offsets)
                fresh.sceneBounds = stepped.sceneBounds
                #expect(fresh.sceneWork.built == 4)
                #expect(shown != first, "\(look): the steps show")
                #expect(try await picture(fresh, freshView) == shown, "\(look)")
            }
        }
        withExtendedLifetime((window, freshWindow)) {}
    }

    // MARK: timing

    /// The app's own view of the part, told of changes the way ContentView tells it.
    private struct Shown: View {
        let model: DocumentModel
        var body: some View {
            ViewportView(model: model, sceneRevision: model.sceneRevision, overlayRevision: model.overlayRevision, highlighted: model.highlighted,
                         picked: model.selection,
                         fitRevision: model.fitRevision, cameraRevision: 0, orthographic: false, explodeOffsets: model.explodeOffsets,
                         showGrid: true, showConstraints: true)
        }
    }

    /// Only for timing (STEP_TIMING=1, in an optimised build): the main thread's own time for everything a step sets off in the real
    /// view, SwiftUI, updateNSView and the drawing.
    @Test func timeTheWholeView() async throws {
        guard ProcessInfo.processInfo.environment["STEP_TIMING"] != nil else { return }
        func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6 }
        for (label, count, threaded, moving) in [("light", 2, false, 1), ("8 threaded", 8, true, 8), ("40 threaded", 40, true, 1), ("40 threaded, all move", 40, true, 40), ("manifold", 0, false, 0)] {
            let model: DocumentModel
            if count > 0 { model = try await rods(count, threaded: threaded, moving: moving) } else {
                model = DocumentModel(document: .manifoldDemo())
                try await Task.sleep(for: .milliseconds(5))
                for _ in 0..<24000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
            }
            let host = NSHostingView(rootView: Shown(model: model))
            host.frame = NSRect(x: 0, y: 0, width: 800, height: 560)
            let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let view = try #require(model.viewportView), renderer = try #require(view.renderer)
            var frames = 0
            renderer.onFrame = { _ in frames += 1 }
            print("TIMING \(label): \(model.visibleMeshes.count) bodies, \(model.visibleMeshes.reduce(0) { $0 + $1.mesh.indices.count / 3 }) triangles")
            func measure(_ name: String, _ step: (Int) -> Void) async throws {
                var times: [Double] = [], updates = 0
                frames = 0
                for i in 0..<40 {
                    let before = renderer.sceneBounds, t = cpu()
                    step(i)
                    await Task.yield()
                    host.layoutSubtreeIfNeeded()
                    if frames <= i { view.draw(view.bounds) }  // unless the window drew it already
                    let spent = cpu() - t
                    if let a = before, let b = renderer.sceneBounds, a.min != b.min || a.max != b.max { updates += 1 }
                    times.append(spent)
                    try await Task.sleep(for: .milliseconds(30))  // at a pace: a busy loop finds everything warm and reads far too low
                }
                times.sort()
                print("TIMING   \(name): median \(String(format: "%.2f", times[20])) ms, worst \(String(format: "%.2f", times.last!)) ms, steps seen \(updates) of 40")
            }
            model.explodeProgress = 1
            model.explodeOn = true
            try await measure("explode") { model.explodeAmount = 0.2 + Double($0) * 0.01 }
            model.explodeOn = false
            if count > 0 {
                model.openTest(.motion)
                model.prepareMotion()
                for _ in 0..<24000 where model.motionPositions == nil { try await Task.sleep(for: .milliseconds(5)) }
                try await measure("motion") { model.showMotionFrame(0.05 + Double($0) * 0.02) }
            }
            withExtendedLifetime(window) {}
        }
    }
}

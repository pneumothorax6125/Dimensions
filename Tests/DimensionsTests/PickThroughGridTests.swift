// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

/// Lines drawn only to be seen (the grid, axes, previews) must not hide what's picked beneath them:
/// hovering a sketch plane across a grid line used to flicker between the plane and nothing.
@Suite @MainActor struct PickThroughGridTests {
    @Test func aGridLineOverAPlaneStillPicksThePlane() async throws {
        let model = DocumentModel(document: CADDocument())
        for _ in 0..<400 where model.result == nil || model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        model.startSketch()  // shows the origin planes
        #expect(model.showsOriginPlanes)

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.showGrid = true
        renderer.setOverlay(model.sketchOverlay())
        renderer.camera.setStandard(.top)
        renderer.camera.target = SIMD3(12, 12, 0)
        renderer.camera.distance = 80

        var picked: UInt32?
        renderer.onPick = { id, _ in picked = id }
        func pick(_ world: SIMD3<Float>) async throws -> UInt32? {
            picked = nil
            let scale = window.backingScaleFactor
            let p = try #require(renderer.camera.project(world, viewSize: view.bounds.size))
            renderer.pickRequest = SIMD2(Int(p.x * scale), Int(p.y * scale))
            view.draw(view.bounds)
            for _ in 0..<200 where picked == nil { try await Task.sleep(for: .milliseconds(5)) }
            return picked
        }

        let onGridLine = try await pick(SIMD3(10, 5, 0))   // the grid has a line every 10 mm
        let betweenLines = try await pick(SIMD3(15, 5, 0))
        #expect(betweenLines == OriginPlane.xy.pickID.raw)
        #expect(onGridLine == OriginPlane.xy.pickID.raw, "the grid line must not hide the plane from picking")
        model.cancelSketchPlanePick()
    }

    /// A finished sketch line could only be picked on the 1.6 points it is drawn wide: Rib, Pipe and a sweep's path took several tries.
    @Test func aSketchLineIsPickedAFewPointsOffIt() async throws {
        var sketch = Sketch()
        let a = sketch.addPoint(-20, 0), b = sketch.addPoint(20, 0)
        _ = sketch.addLine(a, b)
        var document = CADDocument()
        document.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: sketch)))]
        let model = DocumentModel(document: document)
        for _ in 0..<400 where model.result == nil || model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.setOverlay(model.sketchOverlay())
        renderer.camera.setStandard(.top)
        renderer.camera.target = .zero
        renderer.camera.distance = 80

        var picked: UInt32?
        renderer.onPick = { id, _ in picked = id }
        func pick(off points: CGFloat) async throws -> PickID.Kind? {
            picked = nil
            let p = try #require(renderer.camera.project(SIMD3(5, 0, 0), viewSize: view.bounds.size))
            view.requestPick(at: NSPoint(x: p.x, y: p.y + points))
            view.draw(view.bounds)
            for _ in 0..<200 where picked == nil { try await Task.sleep(for: .milliseconds(5)) }
            return picked.flatMap { $0 == 0 ? nil : PickID(raw: $0).kind }
        }

        #expect(try await pick(off: 2) == .sketchCurve, "with no tool")
        #expect(try await pick(off: 9) == nil)
        model.pendingTool = .rib
        #expect(try await pick(off: 5) == .sketchCurve, "Rib takes nothing else")
        #expect(try await pick(off: 9) == nil)
        model.pendingTool = .extrude
        #expect(try await pick(off: 2) == nil, "Extrude can't use a line: no band to miss a profile by")
        model.pendingTool = nil
    }

    /// A shape drawn on a standing plane goes below the floor, so the floor's lines pass in front of it. A click that
    /// landed on one of those lines picked nothing, and Extrude looked as if it had not noticed the click.
    @Test func aGridLineInFrontOfAShapeBelowTheFloorStillPicksTheShape() async throws {
        var sketch = Sketch()
        _ = sketch.addRectangle(-20, -40, 20, 40)
        var document = CADDocument()
        document.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xz, sketch: sketch)))]
        let model = DocumentModel(document: document)
        for _ in 0..<400 where model.result == nil || model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        view.colorPixelFormat = Renderer.colorFormat
        view.depthStencilPixelFormat = Renderer.depthFormat
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        renderer.showGrid = true
        renderer.setOverlay(model.sketchOverlay())
        renderer.camera.setStandard(.home)
        renderer.camera.target = SIMD3(0, 0, 0)
        renderer.camera.distance = 200

        var picked: UInt32?
        renderer.onPick = { id, _ in picked = id }
        // Points of the floor's own lines, in front of the plate: from here each one covers a spot of the shape below the floor.
        for world in [SIMD3<Float>(0, -10, 0), SIMD3(10, -10, 0), SIMD3(10, -20, 0), SIMD3(20, -20, 0)] {
            picked = nil
            let scale = window.backingScaleFactor
            let p = try #require(renderer.camera.project(world, viewSize: view.bounds.size))
            renderer.pickRequest = SIMD2(Int(p.x * scale), Int(p.y * scale))
            view.draw(view.bounds)
            for _ in 0..<200 where picked == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(PickID(raw: picked ?? 0).kind == .region, "the grid line at \(world) must not hide the shape from picking")
        }
    }
}

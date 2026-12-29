// How far off a body's edge the pointer may be and still pick it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import simd
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct EdgePickTests {
    /// A view of a part, with a pointer to put anywhere in it.
    @MainActor final class Pointer {
        let model: DocumentModel, view: ViewportMTKView, renderer: Renderer, window: NSWindow
        private var picked: UInt32?
        /// Where `reach` last looked, and what ended the reach on each side.
        private(set) var lastMiddle = SIMD2<Double>.zero, stoppedAt = [PickID(raw: 0), PickID(raw: 0)]

        init(_ document: CADDocument, distance: Float = 1) async throws {
            model = DocumentModel(document: document)
            for _ in 0..<2000 where model.result == nil || model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
            view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), device: nil)
            renderer = try #require(Renderer())
            view.device = renderer.device
            view.renderer = renderer
            view.model = model
            view.colorPixelFormat = Renderer.colorFormat
            view.depthStencilPixelFormat = Renderer.depthFormat
            window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = view
            renderer.setScene(model.meshes)
            renderer.camera.setStandard(.home)
            let bounds = try #require(model.sceneBounds)
            renderer.camera.fit(min: bounds.min, max: bounds.max, aspect: 1.5)
            renderer.camera.distance *= distance
            renderer.onPick = { [weak self] id, _ in self?.picked = id }
        }

        func pick(_ p: SIMD2<Double>) async throws -> PickID {
            picked = nil
            view.requestPick(at: NSPoint(x: p.x, y: p.y))
            if renderer.pickRequest != nil { view.draw(view.bounds) }
            for _ in 0..<400 where picked == nil { try await Task.sleep(for: .milliseconds(1)) }
            return PickID(raw: try #require(picked))
        }

        func screen(_ p: SIMD3<Float>) throws -> SIMD2<Double> {
            let at = try #require(renderer.camera.project(p, viewSize: view.bounds.size))
            return SIMD2(Double(at.x), Double(at.y))
        }

        /// How many points to each side of an edge's middle still pick it; nil when the edge is out of sight there.
        func reach(body: Int, edge: Int) async throws -> (Double, Double)? {
            let mesh = model.meshes[body].mesh
            let pieces = mesh.segmentEdge.indices.filter { mesh.segmentEdge[$0] == UInt32(edge) }
            guard !pieces.isEmpty else { return nil }
            let s = 6 * pieces[pieces.count / 2], g = mesh.segments
            let a = SIMD3(g[s], g[s + 1], g[s + 2]), b = SIMD3(g[s + 3], g[s + 4], g[s + 5])
            let sa = try screen(a), sb = try screen(b)
            guard simd_distance(sa, sb) > 0.05 else { return nil }
            let along = simd_normalize(sb - sa), across = SIMD2(-along.y, along.x), middle = (sa + sb) / 2
            let want = PickID(body: body, edge: edge)
            lastMiddle = middle
            guard try await pick(middle) == want else { return nil }
            var sides = [0.0, 0.0]
            for (i, side) in [-1.0, 1.0].enumerated() {
                for step in 1...30 {
                    stoppedAt[i] = try await pick(middle + across * side * Double(step) * 0.5)
                    guard stoppedAt[i] == want else { break }
                    sides[i] = Double(step) * 0.5
                }
            }
            return (sides[0], sides[1])
        }
    }

    /// An L: a foot and a wall, so one of its edges is an inside corner.
    private func bracket() -> CADDocument {
        var s = Sketch()
        let p = [(0.0, 0.0), (60, 0), (60, 10), (10, 10), (10, 50), (0, 50)].enumerated().map { s.addPoint($1.0, $1.1, id: "p\($0)") }
        let lines = p.indices.map { s.addLine(p[$0], p[($0 + 1) % p.count], id: "L\($0)") }
        var d = CADDocument()
        d.features = [
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xz, sketch: s))),
            Feature(id: "ex", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk", profiles: [ProfileRef(curves: lines, hintU: 5, hintV: 5)],
                                                                        extent: .distance("40 mm")))),
        ]
        return d
    }

    /// The room was 6 points on the side of an edge that looks away and next to none on the side that comes toward the eye;
    /// an inside corner, between two such sides, had one point in all.
    @Test func anEdgeIsPickedFromBothSides() async throws {
        let pointer = try await Pointer(bracket())
        var seen: [String] = []
        for (e, name) in pointer.model.meshes[0].mesh.edgeNames.enumerated() {
            guard let r = try await pointer.reach(body: 0, edge: e) else { continue }
            seen.append(name)
            #expect(min(r.0, r.1) >= 5 && max(r.0, r.1) <= 7.5, "\(name): \(r)")
        }
        #expect(seen.count >= 14)
        #expect(seen.contains("ex.side.L2|ex.side.L3"), "the inside corner")
    }

    /// With Fillet or Chamfer running an edge is what is wanted: it is found from farther off.
    @Test func aToolThatWantsEdgesReachesFarther() async throws {
        let pointer = try await Pointer(bracket())
        let corner = try #require(pointer.model.meshes[0].mesh.edgeNames.firstIndex(of: "ex.side.L2|ex.side.L3"))
        for tool in [DesignTool.fillet, .chamfer] {
            pointer.model.pendingTool = tool
            let r = try #require(try await pointer.reach(body: 0, edge: corner))
            #expect(min(r.0, r.1) >= 9 && max(r.0, r.1) <= 11.5, "\(r)")
        }
    }

    /// A narrow face keeps its middle, however small it is on screen: the room round its edges must not cover it.
    @Test func aNarrowFaceCanStillBePicked() async throws {
        for tool in [nil, DesignTool.fillet] {
            for distance: Float in [1, 3, 6] {
                let pointer = try await Pointer(bracket(), distance: distance)
                pointer.model.pendingTool = tool
                let bounds = try #require(pointer.model.sceneBounds)
                // The top of the wall, 10 mm wide.
                let pick = try await pointer.pick(try pointer.screen(SIMD3(5, (bounds.min.y + bounds.max.y) / 2, 50)))
                #expect(pick.kind == .face, "\(distance) times as far off, \(String(describing: tool)): \(pick.kind)")
            }
        }
    }

    /// How much room the edges of a real part have, all together: half of its sides had under 2 points.
    @Test func theStandsEdgesHaveRoom() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/examples/headphone-stand.dimensions")
        let pointer = try await Pointer(try CADDocument.decode(Data(contentsOf: file)))
        pointer.model.pendingTool = .fillet
        let seams = Set(pointer.model.smoothEdgePicks())
        var sides = 0, tight = 0
        for (b, body) in pointer.model.meshes.enumerated() {
            for e in body.mesh.edgeNames.indices where !seams.contains(PickID(body: b, edge: e).raw) {
                guard let r = try await pointer.reach(body: b, edge: e) else { continue }
                sides += 2
                // Where another edge is next to it, that one is picked; it is falling through to the side that is the miss.
                tight += [r.0, r.1].enumerated().filter { $1 < 2 && pointer.stoppedAt[$0].kind != .edge }.count
            }
        }
        print("STAND", sides, "sides, tight:", tight)
        #expect(sides >= 40)
        #expect(tight * 10 < sides, "\(tight) of \(sides) sides have under 2 points")
    }

    /// The line where a round runs into a flat side has no corner to round. With Fillet running the pointer passes over it, to the
    /// side under it or to a corner near by; without a tool it is picked as before.
    @Test func filletPassesOverSmoothSeams() async throws {
        var document = bracket()
        document.features.append(Feature(id: "f", name: "Fillet1", .fillet(EdgeFeature(edges: [EdgeRef(body: "ex", edge: "ex.side.L3|ex.side.L4")], size: "5 mm"))))
        let pointer = try await Pointer(document)
        let names = pointer.model.meshes[0].mesh.edgeNames
        let seams = pointer.model.smoothEdgePicks()
        #expect(seams.count == 2, "\(seams.map { names[PickID(raw: $0).element] })")
        #expect(seams.allSatisfy { names[PickID(raw: $0).element].contains("f.fillet") })
        var tried = 0
        for seam in seams {
            pointer.model.pendingTool = nil
            guard let r = try await pointer.reach(body: 0, edge: PickID(raw: seam).element) else { continue }
            #expect(max(r.0, r.1) >= 5)
            tried += 1
            pointer.model.pendingTool = .fillet
            #expect(try await pointer.pick(pointer.lastMiddle).kind == .face)
        }
        #expect(tried > 0)
    }
}

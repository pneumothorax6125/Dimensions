// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

/// The Combine tool, and moving a whole sketch.
@Suite @MainActor struct CombineToolTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func combineJoinsTheSecondBodyToTheFirst() async throws {
        var d = CADDocument()
        d.features = [
            Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20", length: "20", height: "10"))),
            Feature(id: "b", name: "Box2", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10", length: "10", height: "20"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        #expect(model.result?.bodies.count == 2)
        model.run(.combine)
        #expect(model.pendingTool == .combine && model.toolPrompt == "Click the body to cut from, join to or intersect with")
        model.toolClick(.combine, PickID(body: 0, face: 0))
        model.toolClick(.combine, PickID(body: 1, face: 0))
        #expect(model.pendingTool == .combine, "waits for more tools until Return")
        model.confirmTool()
        guard case .combine(let c)? = model.document.features.last?.kind else { Issue.record("expected a combine"); return }
        #expect(c.target == "a" && c.tools == ["b"] && c.operation == .join, "Combine joins unless told otherwise")
        try await settle(model)
        let r = try #require(model.result)
        #expect(r.errors.isEmpty, "\(r.errors)")
        let volume = try #require(r.body("a")).volume
        #expect(r.bodies.map(\.id) == ["a"] && abs(volume - 5000) < 1e-6, "\(volume)")
    }

    @Test func aSketchMovesWithAHandle() async throws {
        var s = Sketch()
        s.addRectangle(0, 0, 10, 5)
        var d = CADDocument()
        d.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.move(sketches: ["sk"])
        guard case .move(let m)? = model.document.features.last?.kind else { Issue.record("expected a move"); return }
        #expect(m.sketches == ["sk"] && m.bodies.isEmpty)
        try await settle(model)
        #expect(model.dragHandle?.label == "Move X")
        #expect(model.commitHandle("15"))
        try await settle(model)
        let frame = try #require(model.result?.sketches["sk"]?.frame)
        #expect(abs(frame.origin.x - 15) < 1e-9)
    }
}

/// Fillet and Chamfer take a face, for every edge around it.
@Suite @MainActor struct FaceFilletToolTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func aSelectedFaceIsFilletedAllRound() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20", length: "20", height: "10")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        let m = try #require(model.meshes.first)
        let top = try #require(m.mesh.faceNames.firstIndex(of: "b.top"))
        model.click(PickID(body: 0, face: top), additive: false)
        model.run(.fillet)
        guard case .fillet(let f)? = model.document.features.last?.kind else { Issue.record("expected a fillet"); return }
        #expect(f.faces == [FaceRef(body: "b", face: "b.top")] && f.edges.isEmpty)
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        #expect(model.dragHandle?.label == "Radius", "the handle sits on one of the face's edges")
    }
}

/// Double-click selects connected geometry: an edge loop on a body, a chain of curves in a sketch.
@Suite @MainActor struct DoubleClickSelectTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func anEdgeLoopAroundTheFaceYouSee() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20", length: "20", height: "10")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        let m = try #require(model.meshes.first)
        let body = try #require(model.result?.body("b"))
        let topEdges = try body.faceEdges("b.top")
        let edge = try #require(m.mesh.edgeNames.firstIndex(of: topEdges[0]))
        model.doubleClick(PickID(body: 0, edge: edge), viewDirection: SIMD3(0.3, 0.2, -1))  // looking down on it
        #expect(Set(model.selection.compactMap { model.name(of: $0) }) == Set(topEdges))
        model.doubleClick(PickID(body: 0, edge: edge), viewDirection: simd_normalize(SIMD3(0.1, 1, -0.05)), additive: true)
        #expect(model.selection.count > 4, "shift adds the side face's loop too")
    }

    @Test func aChainOfCurvesInASketch() throws {
        var s = Sketch()
        let rect = s.addRectangle(0, 0, 40, 20)
        s.addLine(s.addPoint(0, 50), s.addPoint(10, 50))
        let session = SketchSession(featureID: IDs.make(), frame: .xy, sketch: s, parameters: ParameterEvaluator.evaluate([]))
        session.setTool(.select)
        _ = session.handle(SketchMouse(phase: .moved, uv: SIMD2(20, 0.01), pick: nil, tolerance: 0.5))
        session.selectConnected(additive: false)
        #expect(Set(session.selection) == Set(rect.lines))
    }
}

/// A failed extrude (its profile is gone) gets its profiles picked again from the timeline.
@Suite @MainActor struct ReselectProfilesTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func doubleClickAFailedExtrudeToPickAgain() async throws {
        var s = Sketch()
        s.addRectangle(0, 0, 40, 20)
        var d = CADDocument()
        d.features = [
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s))),
            Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk", profiles: [ProfileRef(curves: ["gone"])], extent: .distance("5 mm")))),
        ]
        d.hidden = ["sk"]
        let model = DocumentModel(document: d)
        try await settle(model)
        #expect(model.result?.errors["e"]?.contains("double-click it in the timeline") == true)

        model.editFeature("e")  // what a double-click in the timeline does
        #expect(model.reselecting == "e" && model.pendingTool == .extrude && model.selection.isEmpty)
        #expect(model.isSketchShown("sk"), "its sketch shows while picking, though it's hidden")
        #expect(model.toolPrompt?.hasPrefix("Click the profiles for Extrude1") == true)

        model.toolClick(.extrude, PickID(region: 0, slot: 1))
        #expect(model.pendingTool == .extrude, "waits for Return, so more profiles can be picked")
        model.confirmTool()
        #expect(model.reselecting == nil && model.pendingTool == nil)
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        #expect(abs((model.result?.body("e")?.volume ?? 0) - 4000) < 1e-6)
        #expect(!model.isSketchShown("sk") || model.selectedFeature == "sk")

        // A working one can be re-picked too; its profile starts selected, and Esc changes nothing.
        let before = model.document
        model.reselectProfiles("e")
        #expect(model.selection.count == 1)
        model.cancelTool()
        #expect(model.reselecting == nil && model.document == before)
    }
}

/// The Plane, Mirror, Pattern and Shell tools, driven the way the viewport does.
@Suite @MainActor struct ConstructToolTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func boxModel() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "20 mm", v: "0 mm",
                                                                                width: "10", length: "10", height: "10")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func face(_ model: DocumentModel, _ name: String) throws -> PickID {
        let m = try #require(model.meshes.first)
        return PickID(body: 0, face: try #require(m.mesh.faceNames.firstIndex(of: name)))
    }

    @Test func aPlaneOffsetFromXYToSketchOn() async throws {
        let model = try await boxModel()
        model.run(.plane)
        #expect(model.pendingTool == .plane && model.showsOriginPlanes)
        model.toolClick(.plane, OriginPlane.xy.pickID)
        guard case .plane(let p)? = model.document.features.last?.kind, let id = model.document.features.last?.id else {
            Issue.record("expected a plane"); return
        }
        #expect(p.base == .xy)
        try await settle(model)
        #expect(model.dragHandle?.label == "Offset")
        #expect(model.commitHandle("25"))
        try await settle(model)
        #expect(abs((model.result?.planes[id]?.origin.z ?? 0) - 25) < 1e-9)

        // It shows and picks as plane 3 (after XY, XZ, YZ): a click selects it, and it takes sketches.
        model.finishFeatureEdit()
        let pick = PickID(plane: 3)
        #expect(model.constructionPlane(of: pick) == id && model.name(of: pick) == "Plane1")
        model.click(pick, additive: false)
        #expect(model.selectedFeature == id)
        model.startSketch()  // with the plane selected, the Sketch button sketches on it
        guard case .sketch(let sf)? = model.document.features.last?.kind else { Issue.record("expected a sketch"); return }
        #expect(sf.plane == .plane(id) && abs((model.sketchSession?.frame.origin.z ?? 0) - 25) < 1e-9)
    }

    /// The edge of body 0 that runs along `axis` (0, 1 or 2) at the lowest position in the other two.
    private func straightEdge(_ model: DocumentModel, along axis: Int) throws -> PickID {
        let body = try #require(model.result?.body("b"))
        let names = try #require(model.meshes.first).mesh.edgeNames
        let i = try #require(names.firstIndex { n in
            guard let d = try? body.edgeLine(n).direction else { return false }
            return abs(d[axis]) > 0.99
        })
        return PickID(body: 0, edge: i)
    }

    @Test func aBodyMirrorsAlongAStraightEdgeAfterItsFaceIsPicked() async throws {
        let model = try await boxModel()
        let one = try #require(model.result?.body("b")).volume
        model.run(.mirror)
        #expect(model.toolPrompt?.contains("straight edge") == false, "asks for the bodies first")
        model.toolClick(.mirror, try face(model, "b.top"))
        #expect(model.pendingTool == .mirror && model.toolPrompt?.contains("straight edge") == true)
        model.toolClick(.mirror, try straightEdge(model, along: 1))
        guard case .mirror(let m)? = model.document.features.last?.kind, case .edge(let ref)? = m.line else {
            Issue.record("expected a mirror along an edge"); return
        }
        #expect(m.bodies == ["b"] && ref.body == "b" && model.pendingTool == nil)
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        #expect(abs((model.result?.body("b")?.volume ?? 0) - 2 * one) < 1e-6, "the copy lies against the box")
        guard case .mirror(let shown)? = model.document.features.last?.kind else { return }
        let describer = FeatureDescriber(values: model.parameterValues)
        #expect(describer.fields(of: Feature(id: "m", name: "Mirror1", .mirror(shown)))["line"] != nil)
    }

    @Test func aFirstEdgeStillPicksItsBodyAndACurvedEdgeIsNotALine() async throws {
        let model = try await boxModel()
        model.run(.mirror)
        model.toolClick(.mirror, try straightEdge(model, along: 0))
        #expect(model.pendingTool == .mirror, "an edge as the first pick is a body, as before")
        #expect(model.pickedBodies == ["b"])
        model.toolClick(.mirror, OriginPlane.yz.pickID)
        guard case .mirror(let m)? = model.document.features.last?.kind else { Issue.record("expected a mirror"); return }
        #expect(m.line == nil && m.plane == .yz)
        try await settle(model)
    }

    /// A 40 mm cylinder with a 4 mm notch cut in its rim.
    private func notchedCylinder() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [
            Feature(id: "c", name: "Cylinder1", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "0 mm", v: "0 mm",
                                                                          width: "10", length: "10", height: "20", diameter: "40"))),
            Feature(id: "notch", name: "Notch", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "18 mm", v: "0 mm",
                                                                          width: "4", length: "4", height: "20",
                                                                          operation: .cut, target: "c"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    @Test func thePatternToolFollowsAClickedSketchCurve() async throws {
        var cube = Sketch()
        cube.addRectangle(-1, -1, 1, 1)
        var path = Sketch()
        let a = path.addPoint(0, 0), b = path.addPoint(20, 0)
        _ = path.addLine(a, b)
        var d = CADDocument()
        d.features = [
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: cube))),
            Feature(id: "c", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk",
                profiles: [ProfileRef(curves: [], hintU: 0, hintV: 0)], extent: .distance("2 mm")))),
            Feature(id: "path", name: "Path", .sketch(SketchFeature(plane: .xy, sketch: path))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.run(.pattern)
        model.toolClick(.pattern, PickID(body: 0, face: 0))
        _ = model.sketchOverlay()  // gives the path sketch its pick slot
        let slot = try #require(model.sketchSlots.firstIndex(of: "path")) + 1
        let curve = PickID(sketchCurve: 0, slot: slot)
        #expect(model.curve(of: curve)?.sketch == "path")
        model.toolClick(.pattern, curve)
        #expect(!model.toolMissed && model.pendingTool == nil, "the path was the last thing missing")
        guard case .pattern(let p)? = model.document.features.last?.kind else { Issue.record("expected a pattern"); return }
        #expect(p.kind == .linear && p.count == "3" && p.along?.spread == true)
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        // Cubes at 0, 10 and 20.
        #expect(abs((model.result?.body("c")?.volume ?? 0) - 24) < 1e-6)
    }

    @Test func thePatternToolFollowsAClickedProfilesOutline() async throws {
        var cube = Sketch()
        cube.addRectangle(-1, -1, 1, 1)
        var outline = Sketch()
        outline.addRectangle(0, 0, 20, 10)
        var d = CADDocument()
        d.features = [
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: cube))),
            Feature(id: "c", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk",
                profiles: [ProfileRef(curves: [], hintU: 0, hintV: 0)], extent: .distance("2 mm")))),
            Feature(id: "outline", name: "Outline", .sketch(SketchFeature(plane: .xy, sketch: outline))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.run(.pattern)
        model.toolClick(.pattern, PickID(body: 0, face: 0))
        _ = model.sketchOverlay()  // gives the outline its pick slot
        let slot = try #require(model.sketchSlots.firstIndex(of: "outline")) + 1
        model.toolClick(.pattern, PickID(region: 0, slot: slot))
        #expect(model.pendingTool == nil)
        guard case .pattern(let p)? = model.document.features.last?.kind else { Issue.record("expected a pattern"); return }
        #expect(p.count == "4" && p.along != nil, "a closed path takes four")
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
    }

    @Test func thePatternToolRepeatsAFeatureAroundAPickedRoundFace() async throws {
        let model = try await notchedCylinder()
        let body = try #require(model.result?.body("c"))
        let one = body.volume
        let names = try #require(model.meshes.first).mesh.faceNames
        func pick(_ name: String) throws -> PickID { PickID(body: 0, face: try #require(names.firstIndex(of: name))) }
        let notchFace = try #require(names.first { $0.hasPrefix("notch.") })
        let sideFace = try #require(names.first { n in (try? body.measure(.face(n)))?.geometry == .cylinder && !n.hasPrefix("notch.") })

        model.run(.pattern)
        model.setPatternSource(.features)
        #expect(model.toolPrompt?.contains("projection, cut or hole") == true)
        model.toolClick(.pattern, try pick(sideFace))  // the cylinder's own wall was not made by a cut or join
        #expect(model.toolMissed && model.patternFeatures.isEmpty)
        model.toolClick(.pattern, try pick(notchFace))
        #expect(model.patternFeatures == ["notch"] && model.timelineMarks.contains("notch"))
        model.setPatternChoosingAxis(true)
        model.toolClick(.pattern, try pick(sideFace))
        #expect(model.pendingTool == nil, "the axis was the last thing missing, so no Return is needed")
        guard case .pattern(let p)? = model.document.features.last?.kind else { Issue.record("expected a pattern"); return }
        #expect(p.kind == .circular && p.features == ["notch"] && p.bodies.isEmpty)
        guard case .cylinder(let ref) = p.axis else { Issue.record("expected the round face as the axis"); return }
        #expect(ref.body == "c")
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        // The notch is a 4 mm square cut at the rim: the pattern makes four of them, a quarter turn apart.
        let whole = Double.pi * 20 * 20 * 20
        let expected = whole - 4 * (whole - one)
        let got = model.result?.body("c")?.volume ?? 0
        #expect(abs(got - expected) < 0.01 * (whole - one), "\(got) vs \(expected)")
        #expect(model.pendingTool == nil)
    }

    @Test func thePatternToolRepeatsAFeatureAroundAPickedFlatFace() async throws {
        var d = CADDocument()
        d.features = [
            Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "0 mm", v: "0 mm",
                                                                       width: "20", length: "20", height: "20"))),
            Feature(id: "notch", name: "Notch", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "8 mm", v: "1 mm",
                                                                            width: "4", length: "4", height: "20",
                                                                            operation: .cut, target: "b"))),
        ]
        let model = DocumentModel(document: d)
        try await settle(model)
        let body = try #require(model.result?.body("b"))
        let one = body.volume
        let names = try #require(model.meshes.first).mesh.faceNames
        let notchFace = try #require(names.first { $0.hasPrefix("notch.") })
        let top = try #require(names.first { n in (try? body.faceFrame(n))?.normal.z ?? 0 > 0.99 })

        model.run(.pattern)
        model.setPatternSource(.features)
        model.toolClick(.pattern, PickID(body: 0, face: try #require(names.firstIndex(of: notchFace))))
        model.setPatternChoosingAxis(true)
        model.toolClick(.pattern, PickID(body: 0, face: try #require(names.firstIndex(of: top))))
        #expect(!model.toolMissed, "a flat face is an axis")
        #expect(model.pendingTool == nil)
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        let got = model.result?.body("b")?.volume ?? 0
        #expect(abs(got - (8000 - 4 * (8000 - one))) < 1e-3, "\(got) vs \(8000 - 4 * (8000 - one))")
    }

    @Test func mirrorPatternAndShell() async throws {
        let model = try await boxModel()
        let one = try #require(model.result?.body("b")).volume

        model.run(.mirror)
        model.toolClick(.mirror, try face(model, "b.top"))
        #expect(model.pendingTool == .mirror, "waits for the plane")
        model.toolClick(.mirror, OriginPlane.yz.pickID)
        guard case .mirror(let m)? = model.document.features.last?.kind else { Issue.record("expected a mirror"); return }
        #expect(m.bodies == ["b"] && m.plane == .yz)
        try await settle(model)
        #expect(abs((model.result?.body("b")?.volume ?? 0) - 2 * one) < 1e-6)
        model.deleteFeature(try #require(model.document.features.last?.id))
        try await settle(model)

        model.run(.pattern)
        model.toolClick(.pattern, try face(model, "b.top"))
        model.confirmTool()
        guard case .pattern(let p)? = model.document.features.last?.kind else { Issue.record("expected a pattern"); return }
        #expect(p.kind == .linear && p.bodies == ["b"] && p.axis == .x)
        try await settle(model)
        #expect(model.dragHandle?.label == "Spacing" && abs((model.result?.body("b")?.volume ?? 0) - 3 * one) < 1e-6)
        model.deleteFeature(try #require(model.document.features.last?.id))
        try await settle(model)

        model.run(.shell)
        model.toolClick(.shell, try face(model, "b.top"))
        model.confirmTool()
        guard case .shell(let s)? = model.document.features.last?.kind else { Issue.record("expected a shell"); return }
        #expect(s.body == "b" && s.faces == [FaceRef(body: "b", face: "b.top")])
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        #expect(abs((model.result?.body("b")?.volume ?? 0) - (1000 - 6 * 6 * 8)) < 1e-3)
    }
}

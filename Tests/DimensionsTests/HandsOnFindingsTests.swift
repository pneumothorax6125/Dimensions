// Faults found by trying every button of the app by hand.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import CADKernel
import Testing
import simd
@testable import Dimensions

@Suite @MainActor struct HandsOnFindingsTests {
    /// The Inspector said a coil 20 mm across, of 4 mm wire, was 36 x 40 mm: it showed the quick box, which is loose round curved faces.
    @Test func theInspectorShowsTheRealSizeOfRoundShapes() async throws {
        let coil = try KBody.primitive(.coil(diameter: 20, section: 4, pitch: 6, turns: 4), on: .xy, featureID: "c")
        let c = try #require(await BodySizeRows.box(of: coil)), size = c.max - c.min
        #expect(abs(size.x - 24) < 0.1 && abs(size.y - 24) < 0.1, "got \(size)")
        let torus = try KBody.primitive(.torus(diameter: 10, tube: 2.5), on: .xy, featureID: "t")
        let t = try #require(await BodySizeRows.box(of: torus))
        #expect(simd_length(t.max - t.min - SIMD3(12.5, 12.5, 2.5)) < 0.01, "got \(t.max - t.min)")
    }

    /// After a rebuild the 3D view forgot what was lit but the rest of the app did not, so the status line went on naming a face the
    /// pointer had long left.
    @Test func movingOffAFaceAfterARebuildForgetsIt() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "20 mm")))]
        let model = DocumentModel(document: d)
        for _ in 0..<400 where model.result == nil || model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        let face = PickID(body: 0, face: 0)
        view.pickResult(face.raw, at: SIMD2(10, 10))
        #expect(model.hovered == face)
        renderer.hovered = 0  // what a rebuild does
        view.pickResult(0, at: SIMD2(500, 300))  // the pointer is over nothing now
        #expect(model.hovered == nil)
    }

    /// Project refused an edge that was clicked right after the pointer got to it: the click didn't wait to hear what is there.
    @Test func projectWaitsToHearWhatIsUnderAQuickClick() async throws {
        var d = CADDocument()
        d.features = [
            Feature(id: "box", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "20 mm"))),
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .face(FaceRef(body: "box", face: "box.right")), sketch: Sketch()))),
        ]
        let model = DocumentModel(document: d)
        func settle() async throws {
            try await Task.sleep(for: .milliseconds(5))
            for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await settle()
        model.editSketch("sk")
        try await settle()
        model.setSketchTool(.projectEdge)
        let body = try #require(model.meshes.firstIndex { $0.id == "box" })
        let edge = try #require(model.meshes[body].mesh.edgeNames.firstIndex(of: "box.left|box.top"))

        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let scale = window.backingScaleFactor
        view.pickResult(0, at: SIMD2(10, 10))  // where the pointer was before: nothing there
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            view.perform(type == .leftMouseDown ? #selector(NSView.mouseDown(with:)) : #selector(NSView.mouseUp(with:)),
                         with: NSEvent.mouseEvent(with: type, location: NSPoint(x: 400, y: 300), modifierFlags: [], timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        #expect(model.sketchSession?.message == nil, "it doesn't refuse before it knows")
        view.pickResult(PickID(body: body, edge: edge).raw, at: SIMD2(Int(400 * scale), Int(300 * scale)))
        #expect(model.sketchSession?.sketch.projections.map(\.edge) == [EdgeRef(body: "box", edge: "box.left|box.top")])
    }

    /// The middle of a line opened its size instead of picking the line for a tangent circle, a trim, an extension or a projection.
    @Test func aToolThatPicksCurvesGetsTheLineUnderItsSize() {
        for tool in [SketchTool.circle2Tangent, .circle3Tangent, .trim, .extend, .projectEdge, .intersect, .projectAgain, .line] {
            #expect(!tool.clicksOpenSizes, "\(tool.rawValue)")
        }
        for tool in [SketchTool.select, .dimension, .distance, .fillet, .chamfer] { #expect(tool.clicksOpenSizes, "\(tool.rawValue)") }
    }

    /// The Inspector listed a sketch's sizes as "Length fb473ea1": the line's inner code, which means nothing to anyone.
    @Test func aSizeIsNamedWithoutInnerCodes() {
        for kind in [SketchDimension.Kind.length("fb473ea1"), .radius("fb473ea1"), .diameter("fb473ea1"), .arcAngle("fb473ea1")] {
            #expect(!SketchDimension(kind, "5 mm").title.contains("fb473ea1"))
        }
    }

    private func sketching(_ sketch: Sketch = Sketch()) -> SketchSession {
        SketchSession(featureID: IDs.make(), frame: .xy, sketch: sketch, parameters: ParameterEvaluator.evaluate([]))
    }

    /// The Constrain button did nothing: what it had to remember to open its list was kept in a view the window never shows.
    @Test func theConstrainButtonOpensItsList() throws {
        let toolbar = SketchToolbar(model: DocumentModel(document: CADDocument()), session: sketching())
        let constrain = try #require(toolbar.groups.flatMap(\.tools).first { $0.id == "Constrain" })
        #expect(constrain.popover?.isPresented.wrappedValue == false)
        constrain.action()
        #expect(constrain.popover?.isPresented.wrappedValue == true)
        constrain.popover?.isPresented.wrappedValue = false
        #expect(constrain.popover?.isPresented.wrappedValue == false)
    }

    /// For the same reason a drawing button forgot the way of drawing used last.
    @Test func aDrawingButtonDrawsTheWayUsedLast() throws {
        let toolbar = SketchToolbar(model: DocumentModel(document: CADDocument()), session: sketching())
        func rectangles() throws -> GroupTool { try #require(toolbar.groups.flatMap(\.tools).first { $0.id == "Rectangles" }) }
        #expect(try rectangles().icon == SketchTool.rectangle.symbol)
        try #require(try rectangles().modes.first { $0.id == SketchTool.centerRectangle.rawValue }).action()
        #expect(try rectangles().icon == SketchTool.centerRectangle.symbol)
    }

    /// A refused move left its red message in the status line, in the Scale box opened next, and even after that scale had worked.
    @Test func anOldComplaintGoesWhenSomethingElseStarts() {
        var sketch = Sketch()
        _ = sketch.addRectangle(10, 10, 30, 20)
        let s = sketching(sketch)
        s.selectEverything()
        #expect(s.scaleSelection(factor: "1", about: .selection) == nil)
        #expect(s.message != nil)
        s.beginTransform(.scale)
        #expect(s.message == nil, "opening Scale")
        _ = s.scaleSelection(factor: "1", about: .selection)
        #expect(s.scaleSelection(factor: "2", about: .selection) != nil)
        #expect(s.message == nil, "a scale that worked")
        _ = s.scaleSelection(factor: "1", about: .selection)
        s.escape()
        #expect(s.message == nil, "Esc")
    }

    /// "Parallel would over-constrain the sketch" stayed in red after the next constraint had gone in.
    @Test func aCommandStartsWithoutTheLastOnesComplaint() async throws {
        var d = CADDocument()
        var sketch = Sketch()
        _ = sketch.addRectangle(10, 10, 30, 20)
        d.features = [Feature(id: "s", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: sketch)))]
        let model = DocumentModel(document: d)
        for _ in 0..<400 where model.result == nil || model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        model.editSketch("s")
        let s = try #require(model.sketchSession)
        model.sketchCommand { $0.scaleSelection(factor: "1", about: .origin) }
        #expect(s.message != nil)
        let line = try #require(s.sketch.curves.first?.id)
        model.sketchCommand { $0.select(line, additive: false); return $0.toggleConstruction() }
        #expect(s.message == nil)
    }

    /// Select All and then Delete took everything but the gears.
    @Test(arguments: [true, false]) func deletingEverythingTakesTheGearsToo(onTheOrigin: Bool) throws {
        var sketch = Sketch()
        _ = sketch.addRectangle(100, 100, 130, 120)
        let centre = onTheOrigin ? "origin" : sketch.addPoint(40, 40)
        try sketch.addGear(SketchGearDef(center: centre, ownsCenter: !onTheOrigin))
        let s = sketching(sketch)
        s.selectEverything()
        #expect(s.deleteSelection() != nil)
        #expect(s.sketch.gears.isEmpty && s.sketch.curves.isEmpty)
    }

    /// Clicking a gear and pressing Delete was refused, with words about a pattern's copies.
    @Test func aGearClickedOnItsOutlineCanBeDeleted() throws {
        var sketch = Sketch()
        try sketch.addGear(SketchGearDef())
        let s = sketching(sketch)
        s.select(try #require(s.sketch.curves.first?.id), additive: false)
        #expect(s.deleteSelection() != nil)
        #expect(s.sketch.gears.isEmpty && s.message == nil)
    }

    private func settled(_ features: [Feature]) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = features
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box(_ id: FeatureID, at u: String = "0 mm") -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, operation: .newBody)))
    }

    /// After Y (or Rotate) was chosen beside a Move, a typed number went nowhere: the field had lost the keyboard.
    @Test func choosingAnAxisLeavesTheFieldReadyToTypeIn() async throws {
        let model = try await settled([box("b")])
        model.click(PickID(body: 0, face: 0), additive: false)
        model.run(.move)
        try await settle(model)
        let id = try #require(model.selectedFeature)
        var asked = model.handleFocusRequest
        model.setTransformAxis(.y, of: id)
        #expect(model.handleFocusRequest == asked + 1)
        asked = model.handleFocusRequest
        model.setRotating(true, of: id)
        #expect(model.handleFocusRequest == asked + 1)
    }

    /// 30 typed beside the arrow, then a choice in the Inspector: the part went back to its old size while the field still said 30.
    @Test func aTypedSizeStaysWhenTheInspectorChangesSomethingElse() async throws {
        let model = try await settled([box("b")])
        model.click(PickID(body: 0, face: 0), additive: false)
        model.run(.move)
        try await settle(model)
        let id = try #require(model.selectedFeature)
        model.handleDraft = "30"
        #expect(model.previewHandle("30"))
        let reset = model.handleFieldReset
        model.updateFeature(id, "Rename") { $0.name = "Shift" }  // as every control of the Inspector does
        guard case .move(let m) = model.document.features.last?.kind else { Issue.record("no move"); return }
        #expect([m.dx, m.dy, m.dz].contains("30 mm"), "\(m)")
        #expect(model.document.features.last?.name == "Shift")
        #expect(model.handleDraft == nil && model.handleFieldReset == reset + 1)
    }

    /// Fit All measured bodies only: with sketches alone it did nothing, and a sketch beside the part stayed out of view.
    @Test func fitAllTakesInTheSketchesThatShow() async throws {
        var sketch = Sketch()
        _ = sketch.addRectangle(200, 0, 230, 40)
        let far = Feature(id: "s", name: "Sketch1", .sketch(SketchFeature(plane: .xz, sketch: sketch)))
        let alone = try await settled([far])
        #expect(alone.fitBounds?.min.x == 200 && alone.fitBounds?.max.x == 230 && alone.fitBounds?.max.z == 40, "\(String(describing: alone.fitBounds))")

        let model = try await settled([box("b"), far])
        #expect(try #require(model.fitBounds).max.x == 230)
        #expect(try #require(model.sceneBounds).max.x < 100, "what the light and the floor go by stays the part's")
        model.mutate("Hide") { $0.hidden.insert("s") }
        #expect(try #require(model.fitBounds).max.x < 100, "a hidden sketch is left out")
        model.mutate("Show") { $0.hidden.remove("s") }
        model.workspace = .print
        #expect(model.fitBounds?.max == model.explodedSceneBounds?.max, "no sketches show in Print")
    }

    /// "Removed 2 unused projections" and "Click a projected curve…" came in red, like a refusal.
    @Test func onlyARefusalIsRed() throws {
        let session = SketchSession(featureID: "s", frame: .xy, sketch: Sketch(), parameters: ParameterEvaluator.evaluate([]))
        session.message = "The sketch can't take that"
        #expect(session.messageIsRefusal)
        _ = session.cleanUpProjections()
        #expect(session.message == "No projected edges in this sketch" && !session.messageIsRefusal)
        session.message = "The sketch can't take that"
        #expect(session.messageIsRefusal, "and the next refusal is red again")
    }

    /// Compare Size fitted the view before the object was built, so it showed everything but the object just added.
    @Test func theViewFitsOnceTheComparedObjectIsThere() async throws {
        let model = try await settled([box("b")])
        let fits = model.fitRevision
        model.setSizeObject(.can, true)
        #expect(model.fitRevision == fits, "nothing new to show yet")
        try await settle(model)
        #expect(model.fitRevision == fits + 1 && model.bodies.count == 2)
    }

    /// Two bodies joined into "Body2" and then a new one: that was called "Body2" too.
    @Test func noTwoBodiesGetTheSameName() async throws {
        let model = try await settled([box("a"), box("b", at: "10 mm"),
                                       Feature(id: "j", name: "Combine1", .combine(CombineFeature(target: "b", tools: ["a"]))),
                                       box("c", at: "100 mm")])
        let names = try #require(model.result?.bodies.map(\.name))
        #expect(names.count == 2 && Set(names).count == 2, "got \(names)")
    }

    /// Draft gave up when 5° could not be built, saying that −5° would work, with nowhere left to type it.
    @Test func aDraftThatOnlyWorksTheOtherWayStartsThatWay() async throws {
        let model = try await settled([box("b")])
        let body = try #require(model.result?.body("b"))
        let edge = try #require(body.edgeNames.first { $0.contains("b.front") && $0.contains("b.bottom") })
        model.mutate("Chamfer") { $0.addFeature(Feature(id: "c", name: "Chamfer1", .chamfer(EdgeFeature(edges: [EdgeRef(body: "b", edge: edge)], size: "1 mm")))) }
        try await settle(model)
        let names = try #require(model.meshes.first?.mesh.faceNames)
        model.run(.draft)
        for face in ["b.top", "b.front"] { model.toolClick(.draft, PickID(body: 0, face: try #require(names.firstIndex(of: face)))) }
        model.confirmTool()
        for _ in 0..<3 { try await settle(model) }
        guard case .draft(let d)? = model.document.features.last?.kind else { Issue.record("no draft: \(model.alert?.message ?? "")"); return }
        #expect(d.angle == "-5 deg" && model.result?.errors.isEmpty == true && model.alert == nil)
        #expect(model.handleNote?.text.contains("other way") == true)
    }

    /// "Esc to cancel" did nothing while a size field had the keyboard, or in a new part, where nothing had it yet: the view hears Esc.
    @Test func aToolThatWaitsForAPickTakesTheKeyboard() throws {
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), device: nil)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        let content = try #require(window.contentView)
        content.addSubview(view)
        content.addSubview(field)
        window.makeFirstResponder(field)
        #expect(field.currentEditor() != nil)
        view.waiting(for: nil)
        #expect(field.currentEditor() != nil, "nothing waits: typing goes on")
        view.waiting(for: "Section Analysis")
        #expect(window.firstResponder === view)
        window.makeFirstResponder(field)
        view.waiting(for: "Section Analysis")
        #expect(field.currentEditor() != nil, "a field clicked while the tool waits keeps the keyboard")
    }

    /// K, for the Gear tool, went into the Parameters search box when a sketch was opened while the box had the keyboard.
    @Test func anOpenedSketchTakesTheKeyboard() throws {
        let model = DocumentModel()
        #expect(ViewportView.waiting(in: model) == nil)
        model.beginSketch(on: .xy)
        let first = ViewportView.waiting(in: model)
        #expect(first != nil)
        model.finishSketch()
        #expect(ViewportView.waiting(in: model) == nil)
        model.beginSketch(on: .xz)
        #expect(ViewportView.waiting(in: model) != nil && ViewportView.waiting(in: model) != first, "another sketch takes it again")
    }
}
#endif

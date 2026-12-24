// The next size of bugs from the review of 22 December 2026, one test or more each (the Linear issue is named above each).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct SmallFixTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box(_ id: String, _ name: String, u: String = "0", size: String = "20 mm") -> Feature {
        Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: size, length: size, height: "10 mm")))
    }

    private func open(_ features: [Feature]) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = features
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func pick(_ model: DocumentModel, _ face: String) throws -> PickID {
        PickID(body: 0, face: try #require(model.meshes.first?.mesh.faceNames.firstIndex(of: face)))
    }

    // MARK: Strength

    /// A box held by its bottom and pushed on its top, tested.
    private func tested() async throws -> DocumentModel {
        let model = try await open([box("b", "Box1")])
        model.printSettings = { BambuStudioProcess(name: "Usual", layerHeight: 0.2, lineWidth: 0.42, wallLoops: 2, infill: 0.15) }
        model.setWorkspace(.test)
        model.click(try pick(model, "b.bottom"), additive: false)
        model.holdSelectedFaces()
        model.click(try pick(model, "b.top"), additive: false)
        model.pushOnSelectedFaces(amount: 5, unit: .kilograms, direction: .plusX)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.runStressTest()
        await model.stressTask?.value
        try #require(model.stressOutcome != nil, "\(model.stressMessage ?? "")")
        try #require(!model.stressStale)
        return model
    }

    /// DIM-38: a result worked out for PLA was shown as up to date after the body was given another filament.
    @Test func anotherFilamentMakesTheResultOld() async throws {
        let model = try await tested()
        model.mutate("Filament") { $0.bodyFilaments["b"] = "PETG HF" }
        #expect(model.stressStale)
        model.mutate("Filament") { $0.bodyFilaments["b"] = nil }
        #expect(!model.stressStale, "back to what it was tested in")
    }

    /// DIM-38: a new body against the tested one would be glued to it and carry part of the load.
    @Test func aNewBodyTouchingTheTestedOneMakesTheResultOld() async throws {
        let model = try await tested()
        model.mutate("Far Box") { $0.features.append(box("far", "Box2", u: "200 mm")) }
        try await settle(model)
        try #require(model.bodies.count == 2)
        #expect(!model.stressStale, "a body far from it changes nothing")
        model.mutate("Box Beside") { $0.features.append(box("near", "Box3", u: "20 mm")) }
        try await settle(model)
        try #require(model.bodies.count == 3)
        #expect(model.stressStale)
    }

    // MARK: Print

    /// DIM-41: the check stayed as it was when the fit gap in Settings changed.
    @Test func theCheckRunsAgainWhenTheFitGapChanges() async throws {
        let model = try await open([box("b", "Box1")])
        let defaults = UserDefaults.standard, saved = defaults.object(forKey: Preferences.fitClearance)
        defer { defaults.set(saved, forKey: Preferences.fitClearance) }
        defaults.set(0.2, forKey: Preferences.fitClearance)
        let before = PrintCheckMoment(model)
        #expect(PrintCheckMoment(model) == before)
        defaults.set(0.35, forKey: Preferences.fitClearance)
        #expect(PrintCheckMoment(model) != before)
    }

    /// DIM-41: and when the size of a printer typed in by hand changed.
    @Test func theCheckRunsAgainWhenTheCustomBedChanges() async throws {
        let model = try await open([box("b", "Box1")])
        let defaults = UserDefaults.standard
        let keys = [Preferences.printer, Preferences.printerCustomX], saved = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }
        defaults.set(PrinterPreset.customID, forKey: Preferences.printer)
        defaults.set(200.0, forKey: Preferences.printerCustomX)
        let before = PrintCheckMoment(model)
        defaults.set(120.0, forKey: Preferences.printerCustomX)
        #expect(PrintCheckMoment(model) != before)
    }

    /// DIM-47: Layers always drew 0.2 mm layers, whatever the part is printed at.
    @Test func layersStartAtTheHeightThePartIsPrintedAt() async throws {
        let model = try await open([box("b", "Box1")])
        model.printSettings = { BambuStudioProcess(name: "Fine", layerHeight: 0.08, lineWidth: 0.42, wallLoops: 2, infill: 0.15) }
        model.setWorkspace(.print)
        model.setPrintPreview(true)
        #expect(model.printLayer == 0.08)
        model.printLayer = 0.24
        model.setPrintPreview(false)
        model.setPrintPreview(true)
        #expect(model.printLayer == 0.24, "a height picked by hand stays")
    }

    /// DIM-47: Layers turned on in Print stayed on in Design.
    @Test func layersTurnedOnInPrintGoWhenPrintIsLeft() async throws {
        let model = try await open([box("b", "Box1")])
        model.setWorkspace(.print)
        model.setPrintPreview(true)
        model.setWorkspace(.design)
        #expect(!model.printPreview)

        model.setPrintPreview(true)  // from the View menu, in Design
        model.setWorkspace(.print)
        model.setWorkspace(.design)
        #expect(model.printPreview, "turned on in Design, it is Design's")
    }

    // MARK: Sketch

    private func click(_ s: SketchSession, _ x: Double, _ y: Double) {
        for phase in [SketchMouse.Phase.moved, .down, .up] { _ = s.handle(SketchMouse(phase: phase, uv: SIMD2(x, y), pick: nil)) }
    }

    /// DIM-51: after an undo in the middle of a chain of lines the next click drew from a point that was gone.
    @Test func undoingMidChainOfLinesStartsOver() throws {
        let s = SketchSession(featureID: "sk", frame: .xy, sketch: Sketch(), parameters: ParameterEvaluator.evaluate([]))
        s.setTool(.line)
        click(s, 0, 0)
        click(s, 30, 7)
        try #require(s.sketch.curves.count == 1)
        s.reload(Sketch(), parameters: ParameterEvaluator.evaluate([]))
        #expect(s.clicks.isEmpty, "the chain is over")
        click(s, 50, 50)
        click(s, 80, 63)
        #expect(s.sketch.curves.count == 1)
        for c in s.sketch.curves {
            guard case .line(let a, let b) = c.geometry else { continue }
            #expect(s.sketch.position(a) != nil && s.sketch.position(b) != nil, "both ends are there")
        }
    }

    private func sketching() async throws -> (DocumentModel, SketchSession) {
        var sketch = Sketch()
        sketch.addRectangle(0, 0, 10, 10, lineIDs: ["B", "R", "T", "L"])
        let model = try await open([Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: sketch)))])
        model.editSketch("sk")
        let session = try #require(model.sketchSession)
        session.selection = ["B", "R", "T", "L"]
        return (model, session)
    }

    private func drawn(_ model: DocumentModel) throws -> Sketch {
        guard case .sketch(let f)? = model.document.features.first?.kind else { throw CocoaError(.coderValueNotFound) }
        return f.sketch
    }

    /// DIM-52: Finish Sketch threw an open pattern away.
    @Test func finishingTheSketchKeepsAnOpenPattern() async throws {
        let (model, session) = try await sketching()
        session.beginPattern()
        session.setTyped(.countX, "3")
        session.setTyped(.spacingX, "20")
        model.finishSketch()
        #expect(try drawn(model).patterns.count == 1)
        #expect(try drawn(model).patterns.first?.countX == "3")
    }

    /// DIM-52: and an open offset.
    @Test func finishingTheSketchKeepsAnOpenOffset() async throws {
        let (model, session) = try await sketching()
        session.beginOffset()
        try #require(session.offsetSetup != nil)
        model.finishSketch()
        #expect(try drawn(model).curves.count == 8)
    }

    /// DIM-52: one that can't be made is let go, and the sketch is as it was.
    @Test func finishingTheSketchDropsAPatternThatCannotBeMade() async throws {
        let (model, session) = try await sketching()
        let before = try drawn(model)
        session.beginPattern()
        session.setTyped(.countX, "abc")
        model.finishSketch()
        #expect(model.sketchSession == nil)
        #expect(try drawn(model) == before)
    }

    // MARK: Paste

    /// DIM-54: Cancel after a paste took the Move away and left the pasted body lying on the first; and undoing took two steps.
    @Test func cancelAfterAPasteTakesThePastedBodyAwayToo() async throws {
        let model = try await open([box("b", "Box1")])
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let board = NSPasteboard(name: NSPasteboard.Name("dimensions.test.\(UUID().uuidString)"))
        model.selection = [PickID(wholeBody: 0)]
        try #require(model.copyBodies(to: board))
        let before = model.document

        undo.beginUndoGrouping()
        #expect(model.pasteBodies(from: board))
        undo.endUndoGrouping()
        try await settle(model)
        #expect(model.bodies.count == 2)
        undo.beginUndoGrouping()
        model.cancelNewFeature()
        undo.endUndoGrouping()
        try await settle(model)
        #expect(model.bodies.count == 1)
        #expect(model.document == before, "names and colours go with it")
    }

    @Test func aPasteIsOneUndoStep() async throws {
        let model = try await open([box("b", "Box1")])
        let board = NSPasteboard(name: NSPasteboard.Name("dimensions.test.\(UUID().uuidString)"))
        model.selection = [PickID(wholeBody: 0)]
        try #require(model.copyBodies(to: board))
        let before = model.documentRevision
        #expect(model.pasteBodies(from: board))
        #expect(model.documentRevision == before + 1, "the body and its Move come in together")
    }

    // MARK: Timeline

    /// DIM-59: resting the pointer on a failed step showed the kernel's own words.
    @Test func aFailedStepSaysWhyInPlainWords() async throws {
        let model = try await open([box("b", "Box1"),
                                    Feature(id: "f", name: "Fillet1", .fillet(EdgeFeature(edges: [EdgeRef(body: "b", edge: "b.top|b.nothing")], size: "2 mm")))])
        let step = try #require(model.document.features.last)
        try #require(model.result?.errors["f"] != nil)
        let tip = TimelineBar.tip(step, in: model)
        #expect(tip == "Fillet1: \(try #require(model.errorText(of: "f")))")
        #expect(!tip.contains("not found"), "\(tip)")
    }

    // MARK: Palette

    /// DIM-66: ⌘K found some workspaces and not others.
    @Test func thePaletteOffersEveryWorkspaceTheWindowMenuDoes() async throws {
        let model = try await open([box("b", "Box1")])
        for workspace in Workspace.inWindowMenu {
            let found = PaletteSearch.rank("\(workspace.rawValue) workspace", model.paletteItems()).first
            #expect(found?.title == "\(workspace.rawValue) Workspace")
        }
        let print = try #require(model.paletteItems().first { $0.title == "Print Workspace" })
        print.perform()
        #expect(model.workspace == .print)
    }

    // MARK: Files

    /// DIM-68: a part dropped on the window "can't be imported".
    @Test func aPartDroppedOnTheWindowIsOpened() async throws {
        let model = try await open([])
        var opened: [URL] = []
        model.openParts = { opened += $0 }
        let part = URL(fileURLWithPath: "/tmp/Holder.dimensions"), old = URL(fileURLWithPath: "/tmp/Old.SIMPLMAKER")
        model.importDropped([part, old])
        #expect(opened == [part, old])
        #expect(model.alert == nil)
    }

    /// DIM-68: files left out of a mixed drop were left out without a word.
    @Test func aMixedDropSaysWhatItLeftOut() async throws {
        let model = try await open([])
        model.openParts = { _ in }
        model.importDropped([URL(fileURLWithPath: "/tmp/Holder.dimensions"), URL(fileURLWithPath: "/tmp/Notes.png")])
        #expect(model.alert?.title.contains("Notes.png") == true, "\(model.alert?.title ?? "nothing said")")
    }

    // MARK: AI connection

    /// A port nothing listens on, so the test keeps clear of the app the user has open.
    private func freePort(_ s: AIConnectionTests.Setup) async throws -> UInt16 {
        let probe = MCPHTTPServer(handler: MCPHTTPHandler(server: AITools.makeServer(service: s.connection().serviceForTests, version: "x"),
                                                          token: { "t" }, port: { 0 }))
        let port = try await probe.start(port: 0)
        probe.stop()
        try await Task.sleep(for: .milliseconds(100))
        return port
    }

    /// DIM-73: Connect turned it on and then asked again before it was up: two servers, the second on another port.
    @Test func turningItOnAndAskingAgainStartsOneServer() async throws {
        let s = AIConnectionTests.Setup(); defer { s.cleanUp() }
        let port = try await freePort(s)
        s.defaults.set(Int(port), forKey: AIConnection.portKey)
        let ai = s.connection()
        ai.setEnabled(true)
        await ai.refresh()
        try await Task.sleep(for: .milliseconds(300))
        defer { ai.stop() }
        #expect(ai.port == port)
        #expect(s.defaults.integer(forKey: AIConnection.portKey) == Int(port), "the address the user set up is kept")
    }

    /// DIM-73: switched on and straight off again, the server came up all the same.
    @Test func turningItOffWhileItStartsLeavesItOff() async throws {
        let s = AIConnectionTests.Setup(); defer { s.cleanUp() }
        s.defaults.set(Int(try await freePort(s)), forKey: AIConnection.portKey)
        let ai = s.connection()
        ai.setEnabled(true)
        let starting = Task { await ai.refresh() }
        await Task.yield()
        ai.setEnabled(false)
        await starting.value
        try await Task.sleep(for: .milliseconds(300))
        defer { ai.stop() }
        #expect(ai.status == .off && ai.endpoint == nil)
        #expect(s.file.read()?.running != true)
    }

    /// DIM-74: an assistant from before stayed "connected" after the connection was turned off.
    @Test func turnedOffNobodyIsConnected() async throws {
        let s = AIConnectionTests.Setup(); defer { s.cleanUp() }
        s.defaults.set(Int(try await freePort(s)), forKey: AIConnection.portKey)
        let ai = s.connection()
        s.defaults.set(true, forKey: AIConnection.enabledKey)
        await ai.refresh()
        ai.noteClient(name: "claude-ai", version: "1")
        s.defaults.set(false, forKey: AIConnection.enabledKey)
        await ai.refresh()
        #expect(ai.clients.isEmpty && ai.lastConnected("Claude Desktop") == nil)
    }

    // MARK: Picking

    /// DIM-77: after the view moved under a still pointer, a click took what had been there before.
    @Test func aClickAfterTheViewMovedAsksAgainWhatIsThere() async throws {
        let model = try await open([box("b", "Box1")])
        let view = ViewportMTKView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), device: nil)
        let renderer = try #require(Renderer())
        view.device = renderer.device
        view.renderer = renderer
        view.model = model
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        let face = try pick(model, "b.top")
        let scale = window.backingScaleFactor
        let at = SIMD2(Int(400 * scale), Int(300 * scale))
        func press() {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                view.perform(type == .leftMouseDown ? #selector(NSView.mouseDown(with:)) : #selector(NSView.mouseUp(with:)),
                             with: NSEvent.mouseEvent(with: type, location: NSPoint(x: 400, y: 300), modifierFlags: [], timestamp: 0,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
        }
        view.pickResult(face.raw, at: at)
        press()
        try #require(model.selection == [face], "a still view: the click takes what is lit up")
        model.selection = []
        view.pickResult(face.raw, at: at)
        renderer.camera.yaw += 0.5
        press()
        #expect(model.selection.isEmpty, "it waits for the new answer")
    }

    // MARK: Render

    /// DIM-83: picking the quality of the exported picture turned the view's quality into "Custom".
    @Test func theExportQualityIsNotPartOfTheViewsQuality() {
        for quality in RenderSettings.Quality.allCases {
            for export in RenderSettings.ExportQuality.allCases {
                var s = RenderSettings.fresh
                s.apply(quality)
                s.exportQuality = export
                #expect(s.matchingQuality == quality, "\(quality) with \(export)")
            }
        }
    }

    /// DIM-83: and started the traced picture over.
    @Test func theExportQualityDoesNotStartTheTracedPictureOver() {
        var s = RenderSettings.fresh
        s.apply(.rayTraced)
        let before = s.traced
        s.exportQuality = .maximum
        #expect(s.traced == before)
        s.exposure = 1
        #expect(s.traced != before, "what is in the picture still does")
    }
}

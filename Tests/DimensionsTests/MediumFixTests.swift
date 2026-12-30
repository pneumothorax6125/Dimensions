// The size-3 bugs from the review of 22 December 2026, one test or more each (the Linear issue is named above each).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct MediumFixTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box(_ id: String, _ name: String, u: String = "0", size: String = "20 mm", height: String = "10 mm") -> Feature {
        Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: size, length: size, height: height)))
    }

    private func open(_ features: [Feature], parameters: [Parameter] = []) async throws -> DocumentModel {
        var d = CADDocument()
        d.parameters = parameters
        d.features = features
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func pick(_ model: DocumentModel, _ face: String, body: Int = 0) throws -> PickID {
        PickID(body: body, face: try #require(model.meshes[safe: body]?.mesh.faceNames.firstIndex(of: face)))
    }

    /// Lets the run loop go round, so that the next change is an undo step of its own.
    private func nextTurn() async throws { try await Task.sleep(for: .milliseconds(20)) }

    // MARK: Print

    /// DIM-43: every step of the slider was an undo step of its own.
    @Test func turningOnTheBedIsOneUndoStep() async throws {
        let model = try await open([box("b", "Box1")])
        let undo = UndoManager()
        model.undoManager = undo
        for angle in [10.0, 20, 30] {
            model.previewPrintTurn(angle)
            #expect(model.printTurn == angle, "the bed follows the slider")
            try await nextTurn()
        }
        #expect(!undo.canUndo, "nothing is saved while the slider moves")
        model.setPrintTurn(model.printTurn)
        #expect(model.document.printTurn == 30 && model.printTurn == 30)
        try await nextTurn()
        undo.undo()
        #expect(model.document.printTurn == 0 && !undo.canUndo, "one undo goes back to where it began")
    }

    /// DIM-43: the slider's left end jumped to its right end.
    @Test func theLeftEndOfTheTurnSliderStaysThere() async throws {
        let model = try await open([box("b", "Box1")])
        model.setPrintTurn(-180)
        #expect(model.document.printTurn == -180)
        model.setPrintTurn(-190)
        #expect(model.document.printTurn == 170)
        model.setPrintTurn(540)
        #expect(model.document.printTurn == 180)
    }

    private func bedLabel(_ model: DocumentModel) throws -> String { try #require(model.bedVerdict).text }

    /// DIM-45: outside Print the label measured one box round everything, so two small parts far apart were "too big".
    @Test func theBedLabelJudgesPartsOneByOne() async throws {
        let model = try await open([box("a", "Box1"), box("b", "Box2", u: "900 mm")])
        model.showPrinterBed = true
        let label = try bedLabel(model)
        #expect(label.hasPrefix("Fits the "), "\(label)")
        #expect(!model.sketchOverlay().bedTooBig)
    }

    /// DIM-45: a reference body (a table, a pencil) is never printed, so it doesn't count.
    @Test func theBedLabelLeavesReferencesOut() async throws {
        let model = try await open([box("a", "Box1"), box("table", "Table", size: "900 mm")])
        model.showPrinterBed = true
        #expect(try bedLabel(model).hasPrefix("Too big for the "))
        model.setReference(["table"], true)
        let label = try bedLabel(model)
        #expect(label.hasPrefix("Fits the "), "\(label)")
    }

    // MARK: small things (DIM-49)

    @Test func oneWallIsAWall() {
        #expect(PrintCheckPanel.settingsText(infill: 0.15, walls: 1, fromBambu: false) == "15 % infill and 1 wall")
        #expect(PrintCheckPanel.settingsText(infill: 0.2, walls: 3, fromBambu: true) == "20 % infill and 3 walls, from Bambu Studio")
    }

    @Test func theLayerHeightsAreThoseOfA04Nozzle() {
        #expect(DocumentModel.printLayerHeights == [0.08, 0.12, 0.16, 0.2, 0.24, 0.28])
    }

    @Test func aFailedExportSaysWhatToDo() async throws {
        let model = try await open([box("b", "Box1")])
        let nowhere = URL(fileURLWithPath: "/no/such/folder/Hook.stl")
        #expect(!model.write(model.bodies, format: .stl, to: nowhere))
        let alert = try #require(model.alert)
        #expect(alert.title == "Hook.stl couldn't be saved")
        #expect(alert.message.contains("another folder"), "\(alert.message)")
        #expect(!alert.message.contains("/no/such") && !alert.message.contains("Error"), "\(alert.message)")
    }

    @Test func aFileThatWouldHaveAHoleNamesTheFace() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Hook.stl")
        let hole = KernelError(message: "STL export: the face lid.top can't be cut into triangles, so the file would have a hole there")
        #expect(AlertInfo.notSaved(file, because: hole).message.contains("lid.top"))
        #expect(!AlertInfo.notSaved(file, because: KernelError(message: "STL export failed: x")).message.contains("STL export"))
    }

    @Test func aResinMoldSaysResin() {
        #expect(MoldCasting.silicone.pourWord == "silicone" && MoldCasting.resin.pourWord == "resin")
    }

    /// The colours of a tested body stayed in the view after it was hidden.
    @Test func theColouredPartFollowsItsBody() async throws {
        let model = try await open([box("a", "Other", u: "60 mm"), box("b", "Box1")])
        model.printSettings = { BambuStudioProcess(name: "Usual", layerHeight: 0.2, lineWidth: 0.42, wallLoops: 2, infill: 0.15) }
        model.setHidden(["a"], true)
        model.setWorkspace(.test)
        model.click(try pick(model, "b.bottom", body: 1), additive: false)
        model.holdSelectedFaces()
        model.click(try pick(model, "b.top", body: 1), additive: false)
        model.pushOnSelectedFaces(amount: 5, unit: .kilograms, direction: .plusX)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.runStressTest()
        await model.stressTask?.value
        try #require(model.stressOutcome != nil, "\(model.stressMessage ?? "")")
        let before = try #require(model.stressOverlay())
        #expect(Set(before.vertices.map { PickID(raw: $0.id).body }) == [1])

        model.setHidden(["b"], true)
        #expect(model.stressOverlay()?.vertices.isEmpty ?? true, "a hidden body has no colours")
        #expect(model.stressOverlay()?.run != before.run, "the view draws it anew")
        model.setHidden(["b"], false)
        #expect(model.stressOverlay()?.vertices.count == before.vertices.count, "shown again, they are back")
    }

    // MARK: Design

    /// A 20 × 20 × 10 box with a 6 mm square drawn on its top and pushed out 4 mm.
    private func boss(_ operation: BodyOperation = .join, flipped: Bool = false) throws -> [Feature] {
        var s = Sketch()
        let r = s.addRectangle(7, 7, 13, 13, lineIDs: ["A", "B", "C", "D"])
        s.constrain(.fix(r.corners[0], x: 7, y: 7)); s.constrain(.fix(r.corners[2], x: 13, y: 13))
        var e = ExtrudeFeature(sketch: "sk", profiles: [ProfileRef(curves: ["A", "B", "C", "D"])], extent: .distance("4 mm"))
        e.operation = operation
        e.flipped = flipped
        return [box("b", "Box1"),
                Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .face(FaceRef(body: "b", face: "b.top")), sketch: s))),
                Feature(id: "ex", name: "Extrude1", .extrude(e))]
    }

    private func volume(_ model: DocumentModel) -> Double { model.result?.body("b")?.volume ?? 0 }

    /// DIM-50: Cut chosen for an extrude that goes out of the body cut nothing, and nothing said so.
    @Test func choosingCutGoesIntoTheBody() async throws {
        let model = try await open(try boss())
        #expect(abs(volume(model) - (4000 + 144)) < 1)
        model.setOperation(.cut, of: "ex")
        try await settle(model)
        #expect(abs(volume(model) - (4000 - 144)) < 1, "\(volume(model))")
        #expect(model.warningText(of: "ex") == nil)
        model.setOperation(.join, of: "ex")
        try await settle(model)
        #expect(abs(volume(model) - (4000 + 144)) < 1, "and Join goes out again: \(volume(model))")
    }

    /// The same with another choice tried in between: it stayed turned into the body, where Join added nothing.
    @Test(arguments: [BodyOperation.intersect, .newBody]) func joinGoesOutAgainAfterAnyChoice(between: BodyOperation) async throws {
        let model = try await open(try boss())
        for operation in [BodyOperation.cut, between, .join] {
            model.setOperation(operation, of: "ex")
            try await settle(model)
        }
        #expect(abs(volume(model) - (4000 + 144)) < 1, "\(volume(model))")
    }

    /// A pin meant to go right through the body and out of its far side stays that way when it is joined.
    @Test func joinLeavesAPinThatComesOutTheFarSide() async throws {
        var features = try boss(.newBody, flipped: true)
        guard case .extrude(var e) = features[2].kind else { return }
        e.extent = .distance("15 mm")
        features[2].kind = .extrude(e)
        let model = try await open(features)
        model.setOperation(.join, of: "ex")
        try await settle(model)
        #expect(model.isFlipped("ex") == true)
        #expect(abs(volume(model) - (4000 + 5 * 36)) < 1, "\(volume(model))")
    }

    /// DIM-50: a cut that already goes into the body is left as it is.
    @Test func choosingCutKeepsAnExtrudeThatReachesTheBody() async throws {
        let model = try await open(try boss(.newBody, flipped: true))
        model.setOperation(.cut, of: "ex")
        try await settle(model)
        #expect(abs(volume(model) - (4000 - 144)) < 1, "\(volume(model))")
    }

    /// DIM-50: a cut in the air says so. It is no error: the part is what it was, and older files with one still open.
    @Test func aCutThatReachesNothingSaysSo() async throws {
        let model = try await open(try boss(.cut))
        #expect(model.result?.errors.isEmpty == true)
        #expect(model.warningText(of: "ex") == "This cut doesn't reach any body. Flip its direction, or make it longer.")
        #expect(model.warningText(of: "b") == nil)
    }

    /// DIM-56: ⌫ outside a sketch only beeped.
    @Test func deleteTakesOutTheSelectedStep() async throws {
        let model = try await open([box("a", "Box1"), box("b", "Box2", u: "40 mm")])
        #expect(!model.deleteSelected(), "nothing is selected")
        model.selectedFeature = "b"
        #expect(model.deleteSelected())
        #expect(model.document.features.map(\.id) == ["a"])
        try await settle(model)

        // A body picked in the browser, which ⌫ only answered with a beep.
        model.selection = [PickID(wholeBody: 0)]
        let before = model.document
        #expect(model.deleteSelected() && model.document.features.isEmpty)
        model.mutate("Put it back") { $0 = before }
        try await settle(model)
        model.selection = []
        model.selectedFeature = "a"
        model.setWorkspace(.print)
        #expect(!model.deleteSelected() && model.document.features.count == 1, "only where the timeline is")
    }

    /// Something clicked in the view and ⌫: it only beeped. It deletes the step that made what was clicked, as a double-click opens it.
    @Test func deleteTakesOutWhatIsClickedInTheView() async throws {
        let demo = CADDocument.demo()
        func clicked(_ name: @escaping (String) -> Bool, edge: Bool = false, answer: DeleteQuestion.Answer = .delete) async throws
            -> (deleted: Bool, gone: Set<FeatureID>, asked: Int) {
            let model = DocumentModel(document: demo)
            try await settle(model)
            var asked = 0
            model.confirmDelete = { _ in asked += 1; return answer }
            let mesh = try #require(model.meshes.first).mesh
            let i = try #require((edge ? mesh.edgeNames : mesh.faceNames).firstIndex(where: name))
            model.click(edge ? PickID(body: 0, edge: i) : PickID(body: 0, face: i), additive: false)
            let deleted = model.deleteSelected()
            try await settle(model)
            if deleted, answer == .delete { #expect(model.selection.isEmpty, "nothing stays picked") }
            return (deleted, Set(demo.features.map(\.id)).subtracting(model.document.features.map(\.id)), asked)
        }
        let hole = try await clicked { $0.hasPrefix("pin.") }
        #expect(hole.deleted && hole.gone == ["pin"], "the wall of a hole: the hole goes, not the plate: \(hole)")
        let rim = try await clicked({ $0.contains("pin.") && $0.contains("plate.") }, edge: true)
        #expect(rim.deleted && rim.gone == ["pin"], "its rim, where it meets the plate: the later of the two: \(rim)")
        let top = try await clicked { $0 == "plate.end" }
        #expect(top.gone == ["plate"] && top.asked == 1, "other steps are built on the plate: it asks first: \(top)")
        let kept = try await clicked({ $0 == "plate.end" }, answer: .cancel)
        #expect(kept.deleted && kept.gone.isEmpty, "Cancel keeps it, without a beep")

        let model = DocumentModel(document: demo)
        try await settle(model)
        model.confirmDelete = { _ in .delete }
        let slot = try #require(model.sketchSlots.firstIndex(of: "base")) + 1
        model.click(PickID(region: 0, slot: slot), additive: false)
        #expect(model.deleteSelected() && !model.document.features.contains { $0.id == "base" }, "a sketch's area: the sketch")
        try await settle(model)
    }

    /// A whole part picked and ⌫: only the step it is named after went, and the steps built on it were left broken.
    @Test func deleteTakesOutAWholePart() async throws {
        func press(_ features: [Feature], _ bodies: [FeatureID], answer: DeleteQuestion.Answer = .delete, locked: [FeatureID] = [],
                   parameters: [Parameter] = []) async throws
            -> (deleted: Bool, left: [FeatureID], asked: [DeleteQuestion], model: DocumentModel) {
            let model = try await open(features, parameters: parameters)
            if !locked.isEmpty { model.setLocked(locked, true) }
            var asked: [DeleteQuestion] = []
            model.confirmDelete = { asked.append($0); return answer }
            for id in bodies {
                let i = try #require(model.meshes.firstIndex { $0.id == id }, "\(id) is there")
                model.click(PickID(body: i, face: 0), additive: true, whole: true)
            }
            let deleted = model.deleteSelected()
            try await settle(model)
            return (deleted, model.document.features.map(\.id), asked, model)
        }
        // The demo part is one body: its sketches, its holes and its rounding go with it, without a question.
        let demo = CADDocument.demo()
        let whole = try await press(demo.features, ["plate"], parameters: demo.parameters)
        #expect(whole.deleted && whole.asked.isEmpty && whole.model.meshes.isEmpty && whole.model.selection.isEmpty)
        #expect(whole.left.isEmpty, "nothing is left behind: \(whole.left)")

        let two = [box("a", "Box1"), box("b", "Box2", u: "40 mm")]
        func move(_ ids: [FeatureID]) -> Feature { Feature(id: "m", name: "Move1", .move(MoveFeature(bodies: ids, dx: "5 mm"))) }
        let moved = try await press(two + [move(["a", "b"])], ["a"])
        #expect(moved.left == ["b", "m"] && moved.asked.isEmpty && moved.model.result?.errors.isEmpty == true, "the other part keeps its move")
        guard case .move(let m)? = moved.model.document.features.last?.kind else { Issue.record("no move"); return }
        #expect(m.bodies == ["b"])
        let alone = try await press(two + [move(["a"])], ["a"])
        #expect(alone.left == ["b"], "a move of this part alone goes")
        let together = try await press(two, ["a", "b"])
        #expect(together.left.isEmpty, "two parts at once")
        let locked = try await press(two, ["a"], locked: ["a"])
        #expect(!locked.deleted && locked.left.count == 2, "a locked part stays")

        // Joined out of two boxes: both go.
        let joined = Feature(id: "j", name: "Combine1", .combine(CombineFeature(target: "a", tools: ["b"])))
        let both = try await press([box("a", "Box1"), box("b", "Box2", u: "10 mm"), joined], ["a"])
        #expect(both.left.isEmpty, "\(both.left)")

        // Another part that needs this one: it asks, naming the step.
        let copy = Feature(id: "p", name: "Pattern1", .pattern(PatternFeature(kind: .linear, bodies: ["a"], count: "2", spacing: "60 mm", operation: .newBody)))
        let asked = try await press([box("a", "Box1"), copy], ["a"], answer: .cancel)
        #expect(asked.deleted && asked.left == ["a", "p"] && asked.asked.first?.message.contains("Pattern1") == true, "\(asked.asked)")

        // One half of a cut box: there is no taking it out alone.
        let cut = Feature(id: "s", name: "Split1", .split(SplitFeature(bodies: ["a"], tool: .plane(.yz))))
        let halves = try await open([box("a", "Box1"), cut])
        try #require(halves.meshes.count == 2)
        let half = try await press([box("a", "Box1"), cut], [halves.meshes[0].id], answer: .cancel)
        #expect(half.asked.count == 1 && half.left == ["a", "s"], "the other half would go too: it asks")
        let pair = try await press([box("a", "Box1"), cut], halves.meshes.map(\.id))
        #expect(pair.asked.isEmpty && pair.left.isEmpty, "both halves picked: nothing to ask")
    }

    /// DIM-58: "plate.end" says nothing to a person.
    @Test func facesAndEdgesAreNamedByWhereTheyAre() async throws {
        let model = try await open([box("b", "Box1"), Feature(id: "c", name: "Cylinder1", .primitive(PrimitiveFeature(
            kind: .cylinder, plane: .xy, u: "60 mm", height: "10 mm")))])
        #expect(model.faceName(FaceRef(body: "b", face: "b.top")) == "Top face of \(model.bodyName("b"))")
        #expect(model.faceName(FaceRef(body: "b", face: "b.bottom")) == "Bottom face of \(model.bodyName("b"))")
        let round = try #require(model.result?.body("c").flatMap { body in body.faceNames.first { (try? body.faceCylinder($0)) != nil } })
        #expect(model.faceName(FaceRef(body: "c", face: round)) == "Round face of \(model.bodyName("c"))")
        let second = try #require(model.meshes.first?.mesh.edgeNames[safe: 1])
        #expect(model.edgeName(EdgeRef(body: "b", edge: second)) == "Edge 2 of \(model.bodyName("b"))")
        #expect(model.faceName(FaceRef(body: "b", face: "b.gone")) == "Face of \(model.bodyName("b"))", "one that is gone has no place")
    }

    /// DIM-58: a face that a later step took away is still named by where it was.
    @Test func anOpenedFaceKeepsItsName() async throws {
        let top = FaceRef(body: "b", face: "b.top")
        let model = try await open([box("b", "Box1"), Feature(id: "sh", name: "Shell1", .shell(ShellFeature(body: "b", faces: [top])))])
        try #require(model.result?.errors.isEmpty == true)
        #expect(model.faceName(top, before: "sh") == "Top face of \(model.bodyName("b"))")
    }

    /// DIM-61: a shell or a draft whose faces are gone could only be deleted.
    @Test func shellAndDraftFacesCanBePickedAgain() async throws {
        let gone = FaceRef(body: "b", face: "b.gone")
        let model = try await open([box("b", "Box1"), Feature(id: "sh", name: "Shell1", .shell(ShellFeature(body: "b", faces: [gone])))])
        try #require(model.result?.errors["sh"] != nil)
        #expect(model.canPickAgain("sh"), "\(model.result?.errors["sh"] ?? "")")
        model.pickAgain("sh")
        #expect(model.pendingTool == .shell)
        model.click(try pick(model, "b.top"), additive: false)
        #expect(model.finishPickAgain("sh", confirmed: true))
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        guard case .shell(let s)? = model.document.features.last?.kind else { Issue.record("no shell"); return }
        #expect(s.faces == [FaceRef(body: "b", face: "b.top")])

        let leaning = try await open([box("b", "Box1"), Feature(id: "dr", name: "Draft1", .draft(
            DraftFeature(body: "b", faces: [gone], fixed: FaceRef(body: "b", face: "b.bottom"))))])
        try #require(leaning.result?.errors["dr"] != nil)
        #expect(leaning.canPickAgain("dr"), "\(leaning.result?.errors["dr"] ?? "")")
        leaning.pickAgain("dr")
        let side = try #require(leaning.meshes.first?.mesh.faceNames.first { $0 != "b.top" && $0 != "b.bottom" })
        leaning.click(try pick(leaning, side), additive: false)
        #expect(leaning.finishPickAgain("dr", confirmed: true))
        try await settle(leaning)
        #expect(leaning.result?.errors.isEmpty == true, "\(leaning.result?.errors ?? [:])")
    }

    /// DIM-62: a size let go before the view knew it can't be built was kept.
    @Test func aQuickReleaseKeepsNoImpossibleSize() async throws {
        let base = box("b", "Box1")
        var plain = CADDocument()
        plain.features = [base]
        let edge = try #require(Regenerator.regenerate(plain).body("b")?.edgeNames.first)
        let model = try await open([base, Feature(id: "f", name: "Fillet1", .fillet(
            EdgeFeature(edges: [EdgeRef(body: "b", edge: edge)], size: "1 mm")))])
        try #require(model.result?.errors.isEmpty == true)
        model.selectedFeature = "f"
        let handle = try #require(model.dragHandle)
        model.beginHandleDrag(slot: handle.slot)
        let p = handle.base + handle.direction * 60
        let across = simd_normalize(simd_cross(handle.direction, abs(handle.direction.z) < 0.9 ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0)))
        model.dragHandle(rayOrigin: p + across * 300, direction: -across)
        model.endHandleDrag()  // at once: the rebuild has not answered
        await model.rebuilt()
        try await settle(model)
        guard case .fillet(let e)? = model.document.features.last?.kind else { Issue.record("no fillet"); return }
        #expect(e.size == "1 mm", "\(e.size)")
        #expect(model.result?.errors.isEmpty == true)
    }

    // MARK: files

    /// DIM-67: File ▸ Export wrote hidden bodies too, and nothing said so.
    @Test func exportLeavesHiddenBodiesOutUnlessAsked() async throws {
        let model = try await open([box("a", "Box1"), box("b", "Box2", u: "40 mm")])
        #expect(model.bodiesToExport(nil).count == 2)
        model.setHidden(["b"], true)
        #expect(model.bodiesToExport(nil).map(\.id) == ["a"])
        #expect(model.bodiesToExport(["b"]).map(\.id) == ["b"], "asked for by name, it is written")
        var asked: (shown: Int, layOut: Bool, hidden: Int)?
        model.exportChoice = { asked = ($0, $1, $2); return nil }
        model.exportWithDialog()
        #expect(asked?.shown == 1 && asked?.hidden == 1)
        model.setHidden(["a"], true)
        asked = nil
        model.exportWithDialog()
        #expect(asked == nil && model.alert?.title == "Every body is hidden")
    }

    /// DIM-67: an assistant's export writes what the user sees too, and says what it left out.
    @Test func anAssistantsExportLeavesHiddenBodiesOut() async throws {
        let rig = AIServiceTests.Rig()
        var d = CADDocument()
        d.features = [box("a", "Box1"), box("b", "Box2", u: "40 mm")]
        let (id, model) = await rig.open(d)
        await model.rebuilt()
        model.setHidden(["b"], true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("medium-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let shown = try await rig.service.exportFile(documentID: id, bodyIDs: nil, format: "stl", fileName: "x", folder: folder)
        #expect(shown.bodies == ["a"] && shown.message.contains("hidden"), "\(shown.message)")
        let named = try await rig.service.exportFile(documentID: id, bodyIDs: ["a", "b"], format: "stl", fileName: "x", folder: folder)
        #expect(named.bodies == ["a", "b"])
    }

    /// DIM-70: a part with a name but no file yet was exported as "Untitled".
    @Test func anUnsavedPartKeepsItsName() async throws {
        let model = try await open([box("b", "Box1")])
        #expect(model.partName == "Untitled")
        var told: String?
        model.nameHostDocument = { told = $0 }
        model.namePart("Pencil Dock")
        #expect(told == "Pencil Dock" && model.partName == "Pencil Dock")
        #expect(CADService.name(of: model) == "Pencil Dock")
        model.fileURL = URL(fileURLWithPath: "/tmp/Dock 2.dimensions")
        #expect(model.partName == "Dock 2", "once saved, the file's name counts")
    }

    // MARK: parameters (DIM-96)

    @Test func aParameterRemembersItIsStillToMeasure() throws {
        var p = Parameter("BagWidth", "62 mm")
        #expect(!p.toMeasure)
        let plain = try JSONEncoder().encode(p)
        #expect(!String(decoding: plain, as: UTF8.self).contains("toMeasure"), "files without the mark look as they did")
        p.toMeasure = true
        #expect(try JSONDecoder().decode(Parameter.self, from: JSONEncoder().encode(p)) == p)
        let old = try JSONDecoder().decode(Parameter.self, from: Data(#"{"name":"w","expression":"2 mm","unit":"length","comment":"x"}"#.utf8))
        #expect(old.name == "w" && old.comment == "x" && !old.toMeasure)
    }

    @Test func sizesStillToMeasureAreNamedBeforeExporting() async throws {
        let model = try await open([box("b", "Box1")], parameters: [Parameter("BagWidth", "62 mm"), Parameter("Wall", "2 mm")])
        var asked = 0
        model.exportChoice = { _, _, _ in asked += 1; return nil }
        var warned: [String] = []
        model.confirmToMeasure = { warned = $0; return false }
        model.exportWithDialog()
        #expect(asked == 1 && warned.isEmpty, "nothing marked, nothing asked")

        let undo = UndoManager()
        model.undoManager = undo
        model.setToMeasure("BagWidth", true)
        #expect(model.document.parameters[0].toMeasure && undo.canUndo)
        model.exportWithDialog()
        #expect(asked == 1 && warned == ["BagWidth"], "Cancel stops the export")
        model.confirmToMeasure = { _ in true }
        model.exportWithDialog()
        #expect(asked == 2)
        model.setToMeasure("BagWidth", false)
        #expect(!model.document.parameters[0].toMeasure)
    }

    @Test func anAssistantCanMarkASizeToMeasure() async throws {
        let rig = AIServiceTests.Rig()
        let (id, model) = await rig.open(CADDocument())
        let mark = try AIOperationParser.parse(tool: "set_parameter", arguments: ["name": "BagWidth", "value": 62, "to_measure": true])
        _ = try await rig.service.change(documentID: id, expectedRevision: nil, mark)
        #expect(model.document.parameters.first?.toMeasure == true)
        #expect(rig.service.parameters(of: model).first?.toMeasure == true)
        let measured = try AIOperationParser.parse(tool: "set_parameter", arguments: ["name": "BagWidth", "value": 63.5, "to_measure": false])
        _ = try await rig.service.change(documentID: id, expectedRevision: nil, measured)
        #expect(model.document.parameters.first?.toMeasure == false)
        #expect(rig.service.parameters(of: model).first?.toMeasure == nil)
    }
}

// MARK: Render

/// DIM-84: at Ray Traced the depth blur did nothing in an orthographic view.
@Suite(.serialized) struct OrthographicLensTests {
    /// How soft the left edge of a plate is, `behind` mm behind the plane in focus: the pixels that are neither plate nor backdrop.
    private func softPixels(behind: Float, lens: Float) throws -> Int {
        var camera = PathTracerTests.camera(eye: SIMD3(0, 0, 100), target: .zero, up: SIMD3(0, 1, 0), half: 12)
        camera.focusDistance = 99  // the near plane of this camera is 1 mm in front of it
        camera.lensRadius = lens
        let plate = PathTracerTests.box(SIMD3(0, -50, -behind - 1), SIMD3(50, 50, -behind))
        let look = PathTracer.Look(kind: .lambert, color: SIMD3(repeating: 0.2), roughness: 1)
        let light = try PathTracerTests.trace(plate, look: look, camera: camera, size: 64, samples: 256)
        return (0..<64).filter { light[32 * 64 + $0].w > 0.05 && light[32 * 64 + $0].w < 0.95 }.count
    }

    @Test func depthBlurWorksInAnOrthographicView() throws {
        #expect(try softPixels(behind: 0, lens: 5) <= 2, "in focus it is sharp")
        #expect(try softPixels(behind: 40, lens: 0) <= 2, "no lens, no blur")
        #expect(try softPixels(behind: 40, lens: 5) >= 6, "out of focus it is soft")
    }
}

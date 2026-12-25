// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

/// Linked parts: a copy of another part file that notices when its original changes and follows it on a click. Every file here is in a
/// temporary folder of its own.
@Suite @MainActor struct LinkedPartTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("linked-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// One and the same part throughout: `demo()` makes new ids for its sketches' points every time.
    private static let demo = CADDocument.demo()

    private func save(_ document: CADDocument, _ url: URL) throws { try document.encoded().write(to: url, options: .atomic) }

    private func number(_ document: inout CADDocument, _ name: String, _ expression: String) throws {
        let i = try #require(document.parameters.firstIndex { $0.name == name })
        document.parameters[i].expression = expression
    }

    /// The demo plate (60 x 40 x 10 with holes, rounded corners and a chamfer), saved.
    private func plate(in dir: URL, _ name: String = "Plate.dimensions") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try save(Self.demo, url)
        return url
    }

    /// An empty part "Holder" in the folder with the plate linked in it, and the Move that came with it done.
    private func holder(in dir: URL, _ original: URL, saved: Bool = true) async throws -> (model: DocumentModel, link: FeatureID) {
        let model = DocumentModel()
        model.originalIsUnsaved = { _ in false }
        if saved { model.fileURL = dir.appendingPathComponent("Holder.dimensions") }
        await model.rebuilt()
        try #require(await model.insertLinkedPart(from: original), "\(model.alert?.message ?? "")")
        await model.rebuilt()
        try #require(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        return (model, try #require(model.document.partLinks.first?.id))
    }

    private func import_(_ model: DocumentModel, _ id: FeatureID) throws -> ImportFeature {
        guard case .importBody(let i)? = model.document.features.first(where: { $0.id == id })?.kind else { throw LinkProblem(message: "not an import") }
        return i
    }

    private func size(_ model: DocumentModel, _ id: FeatureID) throws -> SIMD3<Double> {
        let box = try #require(model.result?.body(id)?.bounds)
        return box.max - box.min
    }

    private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.01 }

    // MARK: bringing one in

    @Test func aPartComesInWithItsNameLooksAndFaceNames() async throws {
        let dir = try folder(), url = dir.appendingPathComponent("Plate.dimensions")
        var plate = Self.demo
        plate.bodyColors["plate"] = BodyColor(red: UInt8(200), green: UInt8(30), blue: UInt8(30))
        plate.faceAppearance["plate"] = ["plate.start": FaceAppearance(material: .wood)]
        plate.referenceBodies = ["plate"]
        try save(plate, url)
        let before = try Data(contentsOf: url)

        let (model, id) = try await holder(in: dir, url)
        let step = try import_(model, id)
        #expect(model.bodies.map(\.name) == ["Plate"], "a body without a name of its own is called after its file")
        #expect(model.document.features.first?.name == "Linked Part1" && model.document.features.first?.typeName == "Linked Part")
        #expect(model.document.bodyColors[id] == plate.bodyColors["plate"])
        #expect(model.document.faceAppearance[id]?["\(id).plate.start"]?.material == .wood)
        #expect(model.isReference(id), "it stands for a real thing there, so here too, until the user says otherwise")
        #expect(step.link?.relativePath == "Plate.dimensions" && step.link?.body == "plate")
        // Every face is called what it is called in the original.
        let own = Regenerator.regenerate(plate).body("plate")
        let expected = Set(try #require(own).faceNames.map { "\(id)." + $0.replacingOccurrences(of: "|", with: "+") })
        #expect(Set(model.result?.body(id)?.faceNames ?? []) == expected)
        // Move is open on it, as after Paste, and one undo takes the whole thing out.
        #expect(model.document.features.count == 2 && model.newFeature == model.document.features.last?.id)
        #expect(try Data(contentsOf: url) == before, "the original is only read")
    }

    @Test func allShownBodiesComeInTogetherAndHiddenOnesDoNot() async throws {
        let dir = try folder(), url = dir.appendingPathComponent("Set.dimensions")
        func box(_ id: String, _ width: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: width, length: "10", height: "10")))
        }
        var set = CADDocument(features: [box("a", "10"), box("b", "20"), box("c", "30")])
        set.bodyNames = ["a": "Lid"]
        set.hidden = ["c"]
        try save(set, url)
        let (model, _) = try await holder(in: dir, url)
        #expect(model.document.partLinks.map(\.link.body) == ["a", "b"])
        #expect(model.bodies.map(\.name) == ["Lid", "Set Body2"])
        guard case .move(let move)? = model.document.features.last?.kind else { Issue.record("expected a Move"); return }
        #expect(move.bodies == model.document.partLinks.map(\.id), "they move together")
    }

    @Test func aFileThatCannotBeUsedSaysWhyAndChangesNothing() async throws {
        let dir = try folder(), model = DocumentModel()
        await model.rebuilt()
        let damaged = dir.appendingPathComponent("Damaged.dimensions")
        try Data("{ \"version\": 1, \"features\": [".utf8).write(to: damaged)
        #expect(!(await model.insertLinkedPart(from: damaged)))
        #expect(model.alert?.message.contains("damaged") == true, "\(model.alert?.message ?? "")")

        let newer = dir.appendingPathComponent("Newer.dimensions")
        try Data("{ \"version\": 99, \"features\": [{ \"unheard\": \"of\" }] }".utf8).write(to: newer)
        #expect(!(await model.insertLinkedPart(from: newer)))
        #expect(model.alert?.message.contains("newer version") == true, "\(model.alert?.message ?? "")")

        let empty = dir.appendingPathComponent("Empty.dimensions")
        try save(CADDocument(), empty)
        #expect(!(await model.insertLinkedPart(from: empty)))
        #expect(model.alert?.message.contains("no bodies") == true)
        #expect(!(await model.insertLinkedPart(from: dir.appendingPathComponent("Nowhere.dimensions"))))
        #expect(model.document.features.isEmpty && !model.isImporting)
    }

    @Test func aPartCannotFollowItselfDirectlyOrThroughAnother() async throws {
        let dir = try folder(), a = try plate(in: dir, "A.dimensions")
        let model = DocumentModel(document: Self.demo)
        model.fileURL = a
        await model.rebuilt()
        #expect(!(await model.insertLinkedPart(from: a)))
        #expect(model.alert?.message.contains("linked to itself") == true)
        let alias = dir.appendingPathComponent("Alias.dimensions")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: a)
        #expect(!(await model.insertLinkedPart(from: alias)), "the same file by another name")

        // B has A in it, and C has B in it.
        let (b, _) = try await holder(in: dir, a)
        let bFile = dir.appendingPathComponent("B.dimensions"), cFile = dir.appendingPathComponent("C.dimensions")
        try save(b.document, bFile)
        let (c, _) = try await holder(in: dir, bFile)
        try save(c.document, cFile)
        #expect(!(await model.insertLinkedPart(from: bFile)))
        #expect(model.alert?.message.contains("in circles") == true, "\(model.alert?.message ?? "")")
        #expect(!(await model.insertLinkedPart(from: cFile)), "two parts away")
        #expect(model.document == Self.demo)
    }

    @Test func anOriginalOpenWithUnsavedChangesComesInAsSavedAndSaysSo() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let model = DocumentModel()
        model.originalIsUnsaved = { $0 == url }
        await model.rebuilt()
        #expect(await model.insertLinkedPart(from: url))
        #expect(model.handleNote?.text.contains("saved version") == true)
    }

    // MARK: noticing

    @Test func aChangedOriginalIsNoticedAndAnUnchangedOneIsNot() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let (model, id) = try await holder(in: dir, url)
        model.finishFeatureEdit()
        let link = try #require(model.link(of: id)), before = model.document
        await model.checkOriginals()
        #expect(model.linkState(link) == .current && model.originalsToTell.isEmpty)

        // Saved again with another colour, name and picture: the same design.
        var plate = Self.demo
        plate.bodyColors["plate"] = BodyColor(red: UInt8(1), green: UInt8(2), blue: UInt8(3))
        plate.parameters[0].comment = "how wide"
        try plate.encoded(thumbnail: Data([1, 2, 3])).write(to: url)
        await model.checkOriginals()
        #expect(model.linkState(link) == .current && !LinkedPartNotice.shows(model))

        try number(&plate, "width", "80 mm")
        try save(plate, url)
        await model.checkOriginals()
        #expect(model.linkState(link) == .changed)
        #expect(model.originalsToTell == [url])
        #expect(LinkedPartNotice.text(model.originalsToTell) == "“Plate” has changed since it was put in here.")
        model.setWorkspace(.design)
        #expect(LinkedPartNotice.shows(model))
        #expect(model.document == before, "noticing changes nothing")
        #expect(try close(size(model, id).x, 60))

        // Put off, it stays quiet until the next version; the step still offers it.
        model.putOffOriginals()
        await model.checkOriginals()
        #expect(model.originalsToTell.isEmpty && model.changedOriginals == [url])
        try number(&plate, "width", "90 mm")
        try save(plate, url)
        await model.checkOriginals()
        #expect(model.originalsToTell == [url])
    }

    /// A file that hasn't been written since the last look isn't opened again.
    @Test func anUntouchedFileIsNotReadAgain() throws {
        let dir = try folder(), url = try plate(in: dir), place = LinkPlace(path: url.path)
        let date = Date(timeIntervalSince1970: 1_700_000_000), size = try Data(contentsOf: url).count
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        let first = LinkedParts.look(place, from: nil, known: nil, taken: ["other"])
        #expect(first.designMark != nil)
        // The same size and date, but no longer readable as a part: only a second reading would find out.
        try Data(repeating: 32, count: size).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        #expect(LinkedParts.look(place, from: nil, known: first, taken: ["other"]) == first)
        #expect(LinkedParts.look(place, from: nil, known: nil, taken: ["other"]).problem != nil)
    }

    // MARK: updating

    @Test func anUpdateKeepsThePlaceAndTheLaterStepsAndIsOneUndo() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let (model, id) = try await holder(in: dir, url)
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }

        // Moved 100 along and turned, and a round put on an upright edge that has a name of its own in the original.
        let moveID = try #require(model.document.features.last?.id)
        model.finishFeatureEdit()
        let edge = "\(id).plate.side.L0|\(id).plate.side.L3"
        #expect(model.result?.body(id)?.hasEdge(edge) == true)
        step {
            model.updateFeature(moveID, "Move") { f in
                guard case .move(var m) = f.kind else { return }
                m.dx = "100 mm"; m.rz = "90 deg"
                f.kind = .move(m)
            }
            model.commit(Feature(id: "round", name: "Fillet1", .fillet(EdgeFeature(edges: [EdgeRef(body: id, edge: edge)], size: "3 mm"))))
        }
        await model.rebuilt()
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        let before = model.document, stood = try #require(model.result?.body(id)?.bounds)

        // The new version is wider and has one hole more, so its faces are not in the order they were.
        var plate = Self.demo
        try number(&plate, "width", "80 mm")
        var sketch = Sketch()
        sketch.addCircle(center: sketch.addPoint(60, 10), radius: 2, id: "X")
        plate.features.insert(Feature(id: "xs", name: "Extra", .sketch(SketchFeature(plane: .xy, sketch: sketch))), at: 2)
        plate.features.insert(Feature(id: "x", name: "Extra Hole", .extrude(ExtrudeFeature(
            sketch: "xs", profiles: [ProfileRef(curves: ["X"])], extent: .distance("20 mm"), operation: .cut, target: "plate"))), at: 3)
        try save(plate, url)
        let file = try Data(contentsOf: url)
        await model.checkOriginals()
        undo.beginUndoGrouping()
        #expect(await model.updateLinkedParts())
        undo.endUndoGrouping()
        #expect(model.alert == nil, "\(model.alert?.message ?? "")")
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        let now = try size(model, id), box = try #require(model.result?.body(id)?.bounds)
        #expect(close(now.y, 80) && close(now.x, 40), "turned a quarter, so its width runs along y: \(now)")
        // Only the side that grew is somewhere else.
        #expect(close(box.min.x, stood.min.x) && close(box.max.x, stood.max.x) && close(box.min.y, stood.min.y) && close(box.min.z, stood.min.z),
                "it stands where it was put: \(box) for \(stood)")
        #expect(model.result?.body(id)?.faceNames.contains { $0.hasPrefix("round.") } == true, "the round is on it")
        #expect(model.document.features.count == before.features.count && model.document.bodyNames == before.bodyNames)
        #expect(model.linkState(try #require(model.link(of: id))) == .current)
        #expect(try Data(contentsOf: url) == file, "the original is only read")

        undo.undo()
        #expect(model.document == before, "one undo takes the whole update back")
        #expect(model.linkState(try #require(model.link(of: id))) == .changed, "and the newer version is known to be there")
        undo.redo()
        await model.rebuilt()
        #expect(try close(size(model, id).y, 80))
    }

    @Test func aStepWhoseFaceIsGoneSaysSoAfterTheUpdate() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let (model, id) = try await holder(in: dir, url)
        model.finishFeatureEdit()
        // A sketch on the plate's own chamfer face, which the new version hasn't got.
        let face = try #require(model.result?.body(id)?.faceNames.first { $0.hasPrefix("\(id).topedge") })
        model.commit(Feature(id: "sk", name: "On Chamfer", .sketch(SketchFeature(plane: .face(FaceRef(body: id, face: face)), sketch: Sketch()))))
        await model.rebuilt()
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        var plate = Self.demo
        plate.features.removeAll { $0.id == "topedge" }
        try save(plate, url)
        await model.checkOriginals()
        #expect(await model.updateLinkedParts())
        #expect(model.result?.errors["sk"] != nil, "it is not put on another face")
        #expect(model.alert?.message.contains("On Chamfer") == true, "\(model.alert?.message ?? "")")
        #expect(model.document.features.contains { $0.id == "sk" }, "the step stays, to be mended or undone")
    }

    @Test func oneOriginalOrAllCanBeUpdatedAndAMissingBodyIsLeftAlone() async throws {
        let dir = try folder(), one = try plate(in: dir, "One.dimensions"), two = try plate(in: dir, "Two.dimensions")
        let (model, a) = try await holder(in: dir, one)
        model.finishFeatureEdit()
        try #require(await model.insertLinkedPart(from: two))
        model.finishFeatureEdit()
        await model.rebuilt()
        let b = try #require(model.document.partLinks.last?.id)
        var plate = Self.demo
        try number(&plate, "width", "80 mm")
        try save(plate, one)
        try save(plate, two)
        await model.checkOriginals()
        #expect(LinkedPartNotice.text(model.originalsToTell) == "“One” and “Two” have changed since they were put in here.")
        #expect(await model.updateLinkedParts([one]))
        #expect(try close(size(model, a).x, 80) && close(size(model, b).x, 60))
        #expect(model.originalsToTell == [two])

        // Both again: one has another version, the other has lost its body.
        try number(&plate, "width", "70 mm")
        try save(plate, one)
        try save(CADDocument(features: [Feature(id: "z", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "5", length: "5", height: "5")))]), two)
        await model.checkOriginals()
        #expect(await model.updateLinkedParts())
        #expect(try close(size(model, a).x, 70) && close(size(model, b).x, 60))
        #expect(model.alert?.message.contains("no longer in “Two”") == true, "\(model.alert?.message ?? "")")
    }

    @Test func aDamagedOriginalLeavesTheCopyAlone() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let (model, id) = try await holder(in: dir, url)
        let before = model.document
        try Data("not a part".utf8).write(to: url)
        await model.checkOriginals()
        guard case .unreadable(let why) = model.linkState(try #require(model.link(of: id))) else { Issue.record("should be unreadable"); return }
        #expect(why.contains("damaged") && model.originalsToTell.isEmpty)
        #expect(!(await model.updateLinkedParts([url])))
        #expect(model.alert?.message.contains("stays as it was") == true)
        #expect(model.document == before && !model.isImporting)
    }

    // MARK: moved and missing originals

    @Test func aMissingOriginalChangesNothingAndCanBeFoundAgain() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let (model, id) = try await holder(in: dir, url)
        let before = model.document
        let moved = dir.appendingPathComponent("Renamed.dimensions")
        try FileManager.default.moveItem(at: url, to: moved)
        await model.checkOriginals()
        #expect(model.linkState(try #require(model.link(of: id))) == .missing)
        #expect(model.document == before && model.originalsToTell.isEmpty)

        let other = dir.appendingPathComponent("Other.dimensions")
        try save(CADDocument(features: [Feature(id: "z", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "5", length: "5", height: "5")))]), other)
        #expect(!(await model.findOriginal(id, at: other)), "another part is not the original")
        #expect(model.document == before)

        var plate = Self.demo
        try number(&plate, "width", "80 mm")
        try save(plate, moved)
        #expect(await model.findOriginal(id, at: moved))
        #expect(model.linkState(try #require(model.link(of: id))) == .changed)
        #expect(try close(size(model, id).x, 60), "pointing to it takes nothing yet")
        #expect(await model.updateLinkedParts())
        #expect(try close(size(model, id).x, 80))
    }

    @Test func movingBothFilesTogetherKeepsTheLink() async throws {
        let dir = try folder(), parts = dir.appendingPathComponent("Old/Parts")
        try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: true)
        let url = try plate(in: parts), home = dir.appendingPathComponent("Old")
        let (model, id) = try await holder(in: home, url)
        #expect(model.link(of: id)?.relativePath == "Parts/Plate.dimensions")
        let file = home.appendingPathComponent("Holder.dimensions")
        try save(model.document, file)
        try FileManager.default.moveItem(at: home, to: dir.appendingPathComponent("New"))

        let reopened = DocumentModel(document: try CADDocument.decode(Data(contentsOf: dir.appendingPathComponent("New/Holder.dimensions"))))
        reopened.fileURL = dir.appendingPathComponent("New/Holder.dimensions")
        await reopened.rebuilt()
        await reopened.checkOriginals()
        #expect(reopened.linkState(try #require(reopened.link(of: id))) == .current)
    }

    @Test func aPartSavedLaterLearnsTheWayToItsOriginal() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let (model, id) = try await holder(in: dir, url, saved: false)
        #expect(model.link(of: id)?.relativePath == nil)
        await model.checkOriginals()
        #expect(model.linkState(try #require(model.link(of: id))) == .current, "it is found where it was")
        let sub = dir.appendingPathComponent("Sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        model.fileURL = sub.appendingPathComponent("Holder.dimensions")
        model.fileMoved(from: nil, to: model.fileURL)
        #expect(model.link(of: id)?.relativePath == "../Plate.dimensions")
        #expect(model.linkState(try #require(model.link(of: id))) == .current)
    }

    // MARK: breaking, saving, pasting

    @Test func aBrokenLinkLeavesAPlainCopyThatLaterStepsStillFind() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let (model, id) = try await holder(in: dir, url)
        model.finishFeatureEdit()
        model.commit(Feature(id: "sk", name: "On Top", .sketch(SketchFeature(plane: .face(FaceRef(body: id, face: "\(id).plate.end")), sketch: Sketch()))))
        await model.rebuilt()
        model.breakLink(id)
        await model.rebuilt()
        #expect(model.document.partLinks.isEmpty && model.document.features.first?.typeName == "Import")
        #expect(model.document.features.first?.name == "Import1")
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        var plate = Self.demo
        try number(&plate, "width", "80 mm")
        try save(plate, url)
        await model.checkOriginals()
        #expect(model.changedOriginals.isEmpty)
        #expect(!(await model.updateLinkedParts()))
    }

    @Test func aSavedPartOpensInFullWithoutTheOriginal() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let (model, id) = try await holder(in: dir, url)
        let volume = try #require(model.result?.body(id)?.volume), names = model.result?.body(id)?.faceNames
        let data = try model.document.encoded()
        try FileManager.default.removeItem(at: url)

        let document = try CADDocument.decode(data)
        #expect(document == model.document)
        let reopened = DocumentModel(document: document)
        await reopened.rebuilt()
        await reopened.checkOriginals()
        #expect(reopened.result?.errors.isEmpty == true)
        #expect(close(reopened.result?.body(id)?.volume ?? 0, volume) && reopened.result?.body(id)?.faceNames == names)
        #expect(reopened.linkState(try #require(reopened.link(of: id))) == .missing)
        #expect(reopened.document == document, "opening it changed nothing")
    }

    /// An import from before links: nothing is added to its file, and its faces go by their place in it.
    @Test func anOldImportIsUnchanged() throws {
        let box = try KBody.primitive(.box(width: 20, length: 10, height: 5), on: .xy, featureID: "b")
        let step = try DocumentModel.stepData(of: box)
        let old = """
        {"version":1,"parameters":[],"features":[{"id":"imp","name":"Import1","suppressed":false,
        "kind":{"importBody":{"_0":{"fileName":"box.step","data":"\(step.base64EncodedString())"}}}}]}
        """
        let document = try CADDocument.decode(Data(old.utf8))
        let body = try #require(Regenerator.regenerate(document).body("imp"))
        #expect(body.faceNames == (1...6).map { "imp.face\($0)" })
        let text = String(decoding: try document.encoded(), as: UTF8.self)
        #expect(!text.contains("faceNames") && !text.contains("\"link\""))
        #expect(document.features[0].typeName == "Import" && document.partLinks.isEmpty)
    }

    @Test func aCopiedBodyPastesLinkedFromItsSavedFile() async throws {
        let dir = try folder(), url = try plate(in: dir)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("dimensions.test.\(UUID().uuidString)"))
        let source = DocumentModel(document: .demo())
        await source.rebuilt()
        source.selection = [PickID(wholeBody: 0)]
        let target = DocumentModel()
        target.originalIsUnsaved = { _ in false }
        await target.rebuilt()

        #expect(source.copyBodies(to: pasteboard))
        #expect(!(await target.pasteLinked(from: pasteboard)), "that part has no file yet")
        #expect(target.alert?.message.contains("Save that part") == true)
        source.fileURL = url
        #expect(source.copyBodies(to: pasteboard))
        #expect(await target.pasteLinked(from: pasteboard))
        await target.rebuilt()
        #expect(target.document.partLinks.map(\.link.body) == ["plate"])
        // The plain Paste makes a plain copy, as ever.
        #expect(target.pasteBodies(from: pasteboard))
        #expect(target.document.partLinks.count == 1)

        // A body made since the last save isn't in the file.
        source.commit(Feature(id: "new", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "5", length: "5", height: "5"))))
        await source.rebuilt()
        source.selection = [PickID(wholeBody: 1)]
        #expect(source.copyBodies(to: pasteboard))
        #expect(!(await target.pasteLinked(from: pasteboard)))
        #expect(target.alert?.message.contains("saved file yet") == true, "\(target.alert?.message ?? "")")
    }
}

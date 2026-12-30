// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd
import Testing
@testable import Dimensions

/// A sketch whose face or body is gone is put on another one, and so is a sound one: offered where it is met, one Undo, Esc leaves it.
@Suite @MainActor struct SketchOnAnotherFaceTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        await model.sketchMove?.value
        await model.rebuilt()
    }

    /// A plate, a block beside it, a circle on the plate's right side with a peg out of it, and a rod that comes last.
    private func open() async throws -> DocumentModel {
        var s = Sketch()
        let c = s.addPoint(4, 2, id: "c")
        s.addCircle(center: c, radius: 3, id: "ring")
        s.dimension(.radius("ring"), "3 mm")
        var d = CADDocument()
        d.features = [
            Feature(id: "a", name: "Plate", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "10 mm"))),
            Feature(id: "b", name: "Block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "100 mm", width: "30 mm", length: "30 mm", height: "20 mm"))),
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .face(FaceRef(body: "a", face: "a.right")), sketch: s))),
            Feature(id: "e", name: "Peg", .extrude(ExtrudeFeature(sketch: "sk", profiles: [ProfileRef(curves: ["ring"], hintU: 4, hintV: 2)],
                                                                  extent: .distance("5 mm"), operation: .join, target: "a"))),
            Feature(id: "r", name: "Rod", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "-80 mm", height: "20 mm", diameter: "10 mm"))),
        ]
        let model = DocumentModel(document: d)
        model.undoManager = UndoManager()
        model.undoManager?.groupsByEvent = false
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true)
        return model
    }

    private func change(_ model: DocumentModel, _ edit: (inout CADDocument) -> Void) async throws {
        model.undoManager?.beginUndoGrouping()
        model.mutate("Change", edit)
        model.undoManager?.endUndoGrouping()
        try await settle(model)
    }

    private func pick(_ model: DocumentModel, _ body: FeatureID, _ face: String) throws -> PickID {
        let i = try #require(model.meshes.firstIndex { $0.id == body })
        return PickID(body: i, face: try #require(model.meshes[i].mesh.faceNames.firstIndex(of: face)))
    }

    /// A click, and all it brings about, as one undo step at most.
    private func click(_ model: DocumentModel, _ pick: PickID?) async throws {
        model.undoManager?.beginUndoGrouping()
        model.click(pick, additive: false)
        try await settle(model)
        model.undoManager?.endUndoGrouping()
    }

    private func plane(_ model: DocumentModel) -> PlaneRef? {
        guard case .sketch(let sf)? = model.document.features.first(where: { $0.id == "sk" })?.kind else { return nil }
        return sf.plane
    }

    private let blockTop = PlaneRef.face(FaceRef(body: "b", face: "b.top"))

    // MARK: broken

    /// The plate becomes round, so its right side is gone.
    @Test func aSketchWhoseFaceIsGoneSaysSoAndIsPutOnAnother() async throws {
        let model = try await open()
        try await change(model) { doc in
            guard case .primitive(var p) = doc.features[0].kind else { return }
            p.kind = .cylinder
            doc.features[0].kind = .primitive(p)
        }
        #expect(model.brokenSteps == ["sk", "e"])
        #expect(model.errorText(of: "sk") == "The face this sketch was drawn on is gone after an earlier change. Click Put on Another Face and choose where it goes.")
        #expect(model.hasLostItsFace("sk") && model.canPutOnAnotherFace("sk"))
        #expect(!model.hasLostItsFace("e") && !model.canPutOnAnotherFace("e"))
        #expect(model.stepTrouble?.lostSketch(in: model) == "sk", "the message offers it too")
        model.stepTrouble = nil

        model.putOnAnotherFace("sk")
        #expect(model.isPickingSketchPlane && model.movingSketch == "sk")
        #expect(model.cursorPrompt == "Click a flat face, or the floor, front or side plane, to put Sketch1 on")
        try await click(model, try pick(model, "b", "b.top"))
        #expect(plane(model) == blockTop)
        #expect(model.result?.errors.isEmpty == true && model.brokenSteps.isEmpty && model.stepTrouble == nil, "\(model.result?.errors ?? [:])")
        #expect(!model.isPickingSketchPlane && model.movingSketch == nil && model.selectedFeature == "sk" && model.sketchSession == nil)
        #expect(abs((model.result?.body("b")?.volume ?? 0) - (18000 + 45 * .pi)) < 1e-3)
    }

    @Test func aSketchWhoseBodyIsGoneIsPutOnThePlane() async throws {
        let model = try await open()
        try await change(model) { $0.features.remove(at: 0) }
        #expect(model.errorText(of: "sk") == "The part this sketch was drawn on is gone after an earlier change. Click Put on Another Face and choose where it goes.")
        model.stepTrouble = nil
        model.editSketch("sk")
        #expect(model.alert?.message.contains("Put on Another Face") == true && model.sketchSession == nil)
        model.alert = nil
        model.putOnAnotherFace("sk")
        try await click(model, OriginPlane.xy.pickID)
        #expect(plane(model) == .xy)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
    }

    // MARK: sound

    @Test func aSoundSketchMovesInOneUndo() async throws {
        let model = try await open(), before = model.document
        model.putOnAnotherFace("sk")
        #expect(model.document == before, "nothing changes until a face is clicked")
        try await click(model, try pick(model, "b", "b.top"))
        #expect(plane(model) == blockTop)
        #expect(model.undoManager?.undoActionName == "Put on Another Face")
        model.undoManager?.undo()
        try await settle(model)
        #expect(model.document == before && model.undoManager?.canUndo == false)
        #expect(model.result?.errors.isEmpty == true)
    }

    @Test func escLeavesEverythingAsItWas() async throws {
        let model = try await open(), before = model.document
        model.putOnAnotherFace("sk")
        model.cancelSketchPlanePick()
        #expect(!model.isPickingSketchPlane && model.movingSketch == nil && model.cursorPrompt == nil)
        #expect(model.document == before && model.undoManager?.canUndo == false)
        // Esc while the click is still being worked out.
        model.putOnAnotherFace("sk")
        model.click(try pick(model, "b", "b.top"), additive: false)
        model.cancelSketchPlanePick()
        try await settle(model)
        #expect(model.document == before)
        // The next plane asked for is for a new sketch again.
        model.startSketch()
        #expect(model.movingSketch == nil && model.cursorPrompt == DocumentModel.sketchPlanePrompt)
    }

    @Test func aFaceThatCannotTakeItSaysWhyAndKeepsAsking() async throws {
        let model = try await open(), before = model.document
        model.putOnAnotherFace("sk")
        func refused(_ pick: PickID) async throws -> String? {
            try await click(model, pick)
            defer { model.alert = nil }
            #expect(model.alert?.title == "Sketch1 can't go there")
            #expect(model.document == before && model.isPickingSketchPlane && model.movingSketch == "sk")
            return model.alert?.message
        }
        let end = try #require(model.meshes.first { $0.id == "a" }?.mesh.faceNames.first { $0.hasPrefix("e.") && $0.contains("end") })
        #expect(try await refused(try pick(model, "a", end)) == "That face is made from Sketch1 itself, by Peg. Choose a face or plane that was there before it.")
        #expect(try await refused(try pick(model, "r", "r.top")) == "Rod comes after Sketch1 in the timeline. Choose a face or plane that was there before it.")
        try await change(model) { doc in  // the rod before the sketch: its top will do then, its round side won't
            let rod = doc.features.removeLast()
            doc.features.insert(rod, at: 0)
        }
        #expect(!model.document.features.isEmpty)
        try await click(model, try pick(model, "r", "r.side"))
        #expect(model.alert?.message == "That face isn't flat. Choose a flat face, or the floor, front or side plane.")
    }

    @Test func lostEdgesAreNamed() async throws {
        let model = try await open()
        try await change(model) { doc in
            guard case .sketch(var sf) = doc.features[2].kind else { return }
            _ = sf.sketch.project(ModelSnap(edge: EdgeRef(body: "a", edge: "a.right|a.top"), start: SIMD2(-20, 10), end: SIMD2(20, 10)))
            doc.features[2].kind = .sketch(sf)
        }
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        model.putOnAnotherFace("sk")
        try await click(model, try pick(model, "b", "b.top"))
        #expect(model.alert?.title == "1 edge no longer follows the part")
        #expect(model.alert?.message == "Sketch1 had brought it in from Plate. It is a plain dashed line now, where it was in the drawing.")
        #expect(model.result?.errors.isEmpty == true)
    }

    @Test func aLockedSketchStays() async throws {
        let model = try await open()
        try await change(model) { $0.locked.insert("sk") }
        #expect(!model.canPutOnAnotherFace("sk"))
        model.putOnAnotherFace("sk")
        #expect(!model.isPickingSketchPlane)
    }
}

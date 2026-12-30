// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

/// The right-click menu, double-click to edit, and the options panel's operations and Cancel.
@Suite @MainActor struct ContextActionTests {
    private func loaded(_ doc: CADDocument) async throws -> DocumentModel {
        let model = DocumentModel(document: doc)
        try await settle(model)
        return model
    }

    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func titles(_ items: [ContextItem]) -> [String] { items.compactMap(\.title) }

    private func run(_ items: [ContextItem], _ title: String) {
        for item in items {
            if case .action(let t, _, _, let action) = item, t == title { action(); return }
        }
        Issue.record("no menu item \(title) in \(titles(items))")
    }

    private func face(_ model: DocumentModel, _ name: String) throws -> PickID {
        PickID(body: 0, face: try #require(model.meshes.first?.mesh.faceNames.firstIndex(of: name)))
    }

    @Test func menusFollowWhatIsUnderTheCursor() async throws {
        let model = try await loaded(.demo())
        #expect(titles(model.contextItems(for: nil)).starts(with: ["New Sketch…", "Add Shape", "Fit All"]))
        let top = try face(model, "plate.end")
        #expect(titles(model.contextItems(for: top)) == ["Sketch on Face", "Extrude Face", "Canvas (Reference Image)…", "Hole Here", "Thread…", "Fillet Face Edges", "Chamfer Face Edges", "Draft Face", "Measure", "Section Analysis at Face", "Move or Rotate Body", "Scale Body", "Lay Face on Floor", "Cut Body Apart…", "Separate Loose Pieces", "Combine with Other Bodies…", "Split to Print…", "Make a Mold…", "Edit Plate", "Colour & Filament…", "Hide Plate", "Make Reference Only", "Export Plate"])
        #expect(titles(model.contextItems(for: PickID(body: 0, edge: 0))).starts(with: ["Fillet", "Chamfer", "Measure"]))
        model.selectedFeature = "base"
        let s = try #require(model.sketchSlots.firstIndex(of: "base")) + 1
        #expect(titles(model.contextItems(for: PickID(region: 0, slot: s))) == ["Extrude", "Revolve", "Sweep", "Loft", "Edit Base Sketch", "Put Base Sketch on Another Face…", "Move or Rotate Base Sketch", "Scale Base Sketch", "Hide Base Sketch", "Export Base Sketch as DXF…", "Delete Base Sketch"])
        model.run(.box)
        #expect(titles(model.contextItems(for: top)) == ["Cancel Box"])
        model.cancelTool()
        try await settle(model)
    }

    /// "Separate Loose Pieces" was offered on every body, and then said there was nothing to separate.
    @Test func separatingIsOnlyOfferedWhereThereAreLoosePieces() async throws {
        var d = CADDocument()
        let box = PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "10 mm")
        d.features = [Feature(id: "a", name: "Box1", .primitive(box)),
                      Feature(id: "p", name: "Pattern1", .pattern(PatternFeature(kind: .linear, bodies: ["a"], axis: .x, count: "3", spacing: "15 mm", operation: .newBody)))]
        let model = try await loaded(d)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        #expect(!model.hasLooseParts("a"))
        #expect(model.hasLooseParts("p"))
    }

    @Test func bodyMenuOffersSTLThreeMFAndSTEPExport() async throws {
        let model = try await loaded(.demo())
        for pick in [try face(model, "plate.end"), PickID(body: 0, edge: 0)] {
            let items = model.contextItems(for: pick)
            guard case .submenu(let title, let children)? = items.last else { Issue.record("no export submenu in \(titles(items))"); return }
            #expect(title == "Export Plate" && titles(children) == ["STL…", "3MF…", "STEP…"])
        }
        // Writing the picked body gives files other CAD programs can read back.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let body = try #require(model.result?.bodies.first)
        let step = dir.appendingPathComponent("b.step"), stl = dir.appendingPathComponent("b.stl")
        #expect(model.write([body], format: .step, to: step) && model.write([body], format: .stl, to: stl))
        let back = try KBody.importSTEP(try Data(contentsOf: step), featureID: "x")
        #expect(abs(back.volume - body.body.volume) < 1e-3 * body.body.volume)
        #expect(try Data(contentsOf: stl).count > 100)
    }

    @Test func menuActionsDoWhatTheySay() async throws {
        let model = try await loaded(.demo())
        let top = try face(model, "plate.end")
        run(model.contextItems(for: top, ray: (SIMD3(30, 20, 100), SIMD3(0, 0, -1))), "Hole Here")
        guard case .hole(let h)? = model.document.features.last?.kind else { Issue.record("expected a hole"); return }
        #expect(h.face == FaceRef(body: "plate", face: "plate.end"))
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")

        run(model.contextItems(for: try face(model, "plate.end")), "Sketch on Face")
        #expect(model.sketchSession != nil)
        #expect(titles(model.contextItems(for: nil)).first == "Finish Sketch")
        run(model.contextItems(for: nil), "Finish Sketch")
        #expect(model.sketchSession == nil)
        try await settle(model)
    }

    /// In Test it opened the step that made the face, and the next number typed, meant for the push, went into its size.
    @Test func aDoubleClickOutsideDesignEditsNothing() async throws {
        let model = try await loaded(.demo())
        let fillet = try #require(model.meshes.first?.mesh.faceNames.firstIndex { $0.hasPrefix("corners.fillet") })
        let before = model.document
        for space in [Workspace.test, .print, .render] {
            model.setWorkspace(space)
            model.doubleClick(PickID(body: 0, face: fillet))
            #expect(model.dragHandle == nil && model.sketchSession == nil && model.document.features == before.features, "\(space)")
        }
    }

    @Test func doubleClickEditsTheFeatureThatMadeAFace() async throws {
        let model = try await loaded(.demo())
        let fillet = try #require(model.meshes.first?.mesh.faceNames.firstIndex { $0.hasPrefix("corners.fillet") })
        model.doubleClick(PickID(body: 0, face: fillet))
        #expect(model.selectedFeature == "corners" && model.dragHandle?.label == "Radius")
        model.doubleClick(nil)  // nothing under the cursor: no change
        #expect(model.selectedFeature == "corners")
        model.editFeature("pinsk")
        #expect(model.sketchSession?.featureID == "pinsk")
        model.finishSketch()
        try await settle(model)
    }

    @Test func cancelTakesANewFeatureOutAndOKKeepsIt() async throws {
        var doc = CADDocument.demo()
        doc.features = Array(doc.features.prefix(1))
        let model = try await loaded(doc)
        let region = PickID(region: 0, slot: 1)
        model.selection = [region]
        model.run(.extrude)
        let id = try #require(model.newFeature)
        #expect(model.isHidden("base"))
        try await settle(model)
        #expect(model.operation(of: id) == .newBody)
        model.setOperation(.join, of: id)
        #expect(model.operation(of: id) == .join)
        #expect(model.isFlipped(id) == false)
        model.toggleFlip(id)
        #expect(model.isFlipped(id) == true)
        model.cancelNewFeature()
        #expect(model.document.features.count == 1 && !model.isHidden("base"), "gone, and its sketch shows again")
        #expect(model.selectedFeature == nil && model.newFeature == nil)
        try await settle(model)

        model.selection = [region]
        model.run(.extrude)
        #expect(model.newFeature != nil)
        model.finishFeatureEdit()
        #expect(model.newFeature == nil && model.document.features.count == 2 && model.dragHandle == nil)
        try await settle(model)

        // Esc on a new step is its Cancel button; on one that was there it is only done with.
        let kept = try #require(model.document.features.last?.id)
        model.selectedFeature = kept
        #expect(model.dragHandle != nil)
        model.leaveFeatureEdit()
        #expect(model.document.features.count == 2 && model.dragHandle == nil, "one that was there stays")
        model.setHidden(["base"], false)
        model.selection = [region]
        model.run(.extrude)
        #expect(model.newFeature != nil && model.document.features.count == 3)
        model.leaveFeatureEdit()
        #expect(model.document.features.count == 2 && model.newFeature == nil && model.selectedFeature == nil, "a new one goes again")
    }
}

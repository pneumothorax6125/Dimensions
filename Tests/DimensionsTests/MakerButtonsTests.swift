// The buttons a maker reaches for that used to be only in the menus: Import, Compare Size, the ready-made holes.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@MainActor @Suite struct MakerButtonsTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "20 mm")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func group(_ id: String, _ model: DocumentModel) throws -> ToolGroupSpec {
        try #require(DesignToolbar(model: model).groups.first { $0.id == id })
    }

    private func top(_ model: DocumentModel) throws -> PickID {
        let body = try #require(model.result?.bodies.first).body
        let names = model.meshes[0].mesh.faceNames
        let face = try #require(names.indices.first { ((try? body.faceFrame(names[$0]))?.normal.z ?? 0) > 0.99 })
        return PickID(body: 0, face: face)
    }

    @Test func importAndCompareSizeAreInTheToolbar() async throws {
        let model = try await box()
        let create = try group("design.create", model), inspect = try group("design.inspect", model)
        #expect(create.defaults.contains("Import"))
        #expect(create.tools.first { $0.id == "Import" }?.modes.map(\.title) == ["STEP…", "STL…", "SVG as Sketch…", "DXF as Sketch…", "Outline From Photo…", "Linked Part…"])
        #expect(inspect.defaults == ["Measure", "Section Analysis", "Exploded View", "Compare Size"])
        let coin = try #require(inspect.tools.first { $0.id == "Compare Size" }?.modes.first)
        coin.action()
        #expect(model.showsSizeObject(.coin))
        #expect(try group("design.inspect", model).tools.first { $0.id == "Compare Size" }?.active == true)
    }

    /// Draft and Project are for few parts: they wait in the list, not in the row.
    @Test func draftAndProjectWaitInTheList() async throws {
        let modify = try group("design.modify", try await box())
        #expect(!modify.defaults.contains("Draft") && !modify.defaults.contains("Project"))
        #expect(modify.tools.contains { $0.id == "Draft" } && modify.tools.contains { $0.id == "Project" })
    }

    @Test func aReadyMadeHoleGoesWhereTheFaceIsClicked() async throws {
        let model = try await box()
        let insert = try #require(HolePreset.preset("m3-insert"))
        model.startHole(insert)
        #expect(model.pendingTool == .hole)
        #expect(model.toolPrompt?.contains("M3 heat-set insert") == true)
        #expect(model.place(.hole, on: try top(model)))
        guard case .hole(let hole)? = model.document.features.last?.kind else { Issue.record("no hole"); return }
        #expect(hole.diameter == insert.diameter && hole.depth == insert.depth)
        #expect(model.holePreset == nil)
    }

    /// Esc, then the plain Hole button: a plain hole, not the insert from before.
    @Test func aCancelledReadyMadeHoleIsForgotten() async throws {
        let model = try await box()
        model.startHole(try #require(HolePreset.preset("m3-insert")))
        model.cancelTool()
        #expect(model.holePreset == nil)
        model.run(.hole)
        #expect(model.place(.hole, on: try top(model)))
        guard case .hole(let hole)? = model.document.features.last?.kind else { Issue.record("no hole"); return }
        #expect(hole.diameter == HoleFeature(face: hole.face, u: "0 mm", v: "0 mm").diameter)
    }

    /// A group saved exactly as it once came gets the new buttons, once; one the user arranged stays.
    @Test func groupsLeftAsTheyCameGetTheNewButtons() throws {
        let name = "dimensions-pins-test-\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let inspect = Preferences.toolbarPins("design.inspect"), create = Preferences.toolbarPins("design.create")
        store.set("Measure,Section Analysis", forKey: inspect)
        store.set("Extrude,Rib", forKey: create)
        ToolPins.adoptNewDefaults(store)
        #expect(store.string(forKey: inspect) == nil)
        #expect(store.string(forKey: create) == "Extrude,Rib")
        store.set("Measure,Section Analysis", forKey: inspect)  // taken out by hand afterwards
        ToolPins.adoptNewDefaults(store)
        #expect(store.string(forKey: inspect) == "Measure,Section Analysis")
    }
}

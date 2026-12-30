// The buttons a maker reaches for that used to be only in the menus: Import, Compare Size, the ready-made holes.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import SwiftUI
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
        #expect(create.tools.first { $0.id == "Import" }?.modes.map(\.title) == ["STEP…", "STL or 3MF…", "SVG as Sketch…", "DXF as Sketch…", "Outline From Photo…", "Linked Part…"])
        #expect(inspect.defaults == ["Measure", "Section Analysis", "Exploded View", "Compare Size"])
        let coin = try #require(inspect.tools.first { $0.id == "Compare Size" }?.modes.first)
        coin.action()
        #expect(model.showsSizeObject(.coin))
        #expect(try group("design.inspect", model).tools.first { $0.id == "Compare Size" }?.active == true)
    }

    /// The print preview's options stay inside their panel: seven layer heights side by side ran over its edges.
    @Test func theLayerOptionsFitTheirPanel() async throws {
        let model = try await box()
        let room = PrintPreviewPanel.width - 2 * DS.Spacing.space6
        let rows = VStack(alignment: .leading) { PrintLayerRows(model: model) }
        let size = NSHostingController(rootView: rows).sizeThatFits(in: CGSize(width: room, height: 1000))
        #expect(size.width <= room && size.height > 60, "\(size) in \(room)")
    }

    /// Draft and Project are for few parts: they wait in the list, not in the row.
    @Test func draftAndProjectWaitInTheList() async throws {
        let modify = try group("design.modify", try await box())
        #expect(!modify.defaults.contains("Draft") && !modify.defaults.contains("Project"))
        #expect(modify.tools.contains { $0.id == "Draft" } && modify.tools.contains { $0.id == "Project" })
    }

    /// What holds printed parts together has a group of its own after Modify, and is in no other.
    @Test func fittingsHaveTheirOwnGroup() async throws {
        let model = try await box()
        let groups = DesignToolbar(model: model).groups
        #expect(groups.map(\.title) == ["Create", "Shapes", "Modify", "Fittings", "Construct", "Inspect"])
        let fittings = ["Add Bolt", "Snap Lid", "Hinge", "Screw Post", "Print Shape"]
        let group = try group("design.fittings", model)
        let all = fittings + ["Mounts", "Ready-Made Parts"]
        #expect(group.tools.map(\.title) == all && group.tools.map(\.id) == group.defaults, "all in the row")
        let mounts = try #require(group.tools.first { $0.id == "mounts" }), shapes = try #require(group.tools.first { $0.id == DesignTool.printShape.id })
        #expect(mounts.modes.map(\.title) == PrintShapeFeature.Style.mounts.map(\.title))
        #expect(!shapes.modes.contains { mode in mounts.modes.contains { $0.id == mode.id } }, "each is in one list")
        mounts.modes.first?.action()
        #expect(model.pendingTool == .printShape && model.printShapeStyle == .snapClip)
        model.cancelTool()
        let ready = try #require(group.tools.last)
        #expect(ready.modes.map(\.title) == ReadyMadePart.allCases.map(\.title))
        ready.modes.last?.action()
        #expect(model.wantedPart == ReadyMadePart.allCases.last)
        #expect(try !self.group("design.modify", model).tools.contains { fittings.contains($0.title) })
        for tool in DesignTool.allCases where fittings.contains(tool.rawValue) { #expect(DesignTool.modifiers.contains(tool), "still in the Modify menu") }
    }

    /// Scale and Cut Body Apart wait in Modify's list; their menu items and keys are as they were.
    @Test func scaleAndCutBodyApartWaitInTheList() async throws {
        let modify = try group("design.modify", try await box())
        #expect(modify.defaults == ["Fillet", "Chamfer", "Hole", "Thread", "Shell", "Move", "Lay on Floor", "Combine"])
        for tool in [DesignTool.scale, .split] {
            #expect(modify.tools.contains { $0.id == tool.id } && DesignTool.modifiers.contains(tool))
        }
        #expect(DesignTool.scale.defaultKey == "z" && DesignTool.split.defaultKey == "s" && DesignTool.split.defaultModifiers == .shift)
    }

    #if os(macOS)
    /// Every group gives up its last tools in a narrower window. With only four, Fittings would lose the lid, the hinge and the post at once.
    @Test func aNarrowerWindowKeepsTheFittings() async throws {
        let model = try await box()
        func width(_ id: String, _ trim: Int) throws -> CGFloat {
            NSHostingView(rootView: SectionedToolbar.content(try group(id, model).section(.trimmed(trim))).fixedSize()).fittingSize.width
        }
        #expect(try width("design.fittings", 3) == width("design.fittings", 0), "all four are still there")
        #expect(try width("design.modify", 3) < width("design.modify", 0))
        #expect(try width("design.fittings", 7) < width("design.fittings", 0), "in a very narrow one they give way too")
    }
    #endif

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

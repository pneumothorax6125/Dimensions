// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Testing
@testable import Dimensions

/// One name for one thing: the same panel, tool or hole is called the same everywhere.
@Suite struct OneNameTests {
    @Test func theDesignSplitToolIsCutBodyApartButKeepsItsSavedID() {
        #expect(DesignTool.split.rawValue == "Cut Body Apart")
        // Pinned toolbar buttons and custom keys are saved by id: a renamed tool must not lose them.
        #expect(DesignTool.split.id == "Split Body")
        #expect(ShortcutCommand.tool(.split).id == "tool.Split Body")
    }

    /// A part too big for the bed comes with the button that goes to Split.
    @Test @MainActor func theTooBigFindingOpensSplit() throws {
        let model = DocumentModel(document: CADDocument())
        let finding = DesignFinding(severity: "warning", code: "TOO_BIG", message: "Too big")
        let remedy = try #require(PrintCheckPanel.remedy(finding, model))
        #expect(remedy.title == "Split It…")
        remedy.action()
        #expect(model.workspace == .split)
    }

    /// Create was live with nothing picked, and pressing it did nothing.
    @Test @MainActor func createWaitsUntilThereIsSomethingToCreate() async throws {
        let empty = DocumentModel(document: CADDocument())
        for tool in DesignTool.allCases {
            empty.pendingTool = tool
            #expect(!empty.canConfirmTool, "\(tool.rawValue) has nothing to work with in an empty part")
        }

        var document = CADDocument()
        document.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20", length: "20", height: "20"))),
                             Feature(id: "b", name: "Box2", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10", length: "10", height: "40")))]
        let model = DocumentModel(document: document)
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        // The button and the tool agree: it is grey exactly when pressing it would do nothing.
        for tool in [DesignTool.fillet, .shell, .combine, .extrude] {
            model.run(tool)
            #expect(!model.canConfirmTool, "\(tool.rawValue) with nothing picked")
            model.confirmTool()
            #expect(model.pendingTool == tool && model.document.features.count == 2, "\(tool.rawValue) made nothing and still waits")
            model.cancelTool()
        }
        model.run(.combine)
        model.toolClick(.combine, PickID(body: 0, face: 0))
        #expect(!model.canConfirmTool, "one body is not enough to combine")
        model.toolClick(.combine, PickID(body: 1, face: 0))
        #expect(model.canConfirmTool)
        model.confirmTool()
        #expect(model.document.features.count == 3 && model.pendingTool == nil)
    }

    /// The names inside the file ("Face fce02210.end") are nobody's business but the kernel's.
    @Test @MainActor func stepsAreCalledWhatTheirToolIsCalled() {
        let model = DocumentModel(document: CADDocument())
        let cut = Feature(id: "s", name: "Cut1", .split(SplitFeature(bodies: ["a"], tool: .plane(.xy))))
        let loose = Feature(id: "p", name: "Separate1", .split(SplitFeature(bodies: ["a"], tool: .parts)))
        #expect(model.stepType(cut) == "Cut Body Apart")
        #expect(model.stepType(loose) == "Separate Loose Pieces")
    }
}

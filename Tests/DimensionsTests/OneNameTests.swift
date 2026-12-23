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

}

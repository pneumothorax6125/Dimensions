// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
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

    @Test func theTooBigAdvicePointsAtSplitInThePrintToolbar() {
        #expect(PrintCheckPanel.advice["TOO_BIG"] == "Use Split in the Print toolbar to cut it into pieces that fit, or make it smaller.")
    }

}

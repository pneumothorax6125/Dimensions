// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Testing
@testable import Dimensions

/// Small word fixes: the workspace switcher, what Design calls things, and Render's tooltips.
@Suite @MainActor struct SmallWordFixTests {
    @Test func bodyOperationsHavePlainNamesButKeepTheirSavedValues() {
        #expect(BodyOperation.intersect.title == "Keep Overlap" && BodyOperation.newBody.title == "New Body")
        #expect(BodyOperation.intersect.rawValue == "Intersect", "files store the raw value")
    }

    @Test func moldIsMarkedExperimentalAndTheSwitcherSaysWhatEachHolds() {
        #expect(Workspace.mold.isExperimental && !Workspace.print.isExperimental)
        #expect(Workspace.mold.switcherHelp.contains("Experimental"))
        #expect(Workspace.print.switcherHelp.contains(Workspace.print.contents))
    }

    @Test func theIdleHintSaysWhatADoubleClickPicks() async throws {
        let model = DocumentModel(document: .demo())
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.idleHint.contains("double-click an edge to pick the whole outline"), "\(model.idleHint)")
    }
}

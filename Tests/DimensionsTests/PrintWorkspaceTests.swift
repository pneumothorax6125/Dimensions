// The Print workspace: the bed always there, the job in the right column, the filament a click away.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Testing
@testable import Dimensions

@MainActor @Suite struct PrintWorkspaceTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy)))]
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    @Test func inPrintTheBedIsAlwaysDrawn() async throws {
        let model = try await box()
        #expect(!model.showPrinterBed)
        model.setWorkspace(.print)
        #expect(model.sketchOverlay().bed.count == 12)
        model.setWorkspace(.design)
        #expect(model.sketchOverlay().bed.isEmpty)
        #expect(!model.showPrinterBed, "the View menu's own switch is left as it was")
    }

    /// The job is in the right column, so Test and Print open it, and Design gets it back as it was.
    @Test func testAndPrintOpenTheirColumnAndPutItBack() async throws {
        let model = try await box()
        model.showInspector = false
        for workspace in [Workspace.print, .test] {
            model.setWorkspace(workspace)
            #expect(model.showInspector && !model.showAppearance)
            model.setWorkspace(.design)
            #expect(!model.showInspector)
        }
        model.showInspector = true
        model.showAppearance = true
        model.setWorkspace(.test)
        model.setWorkspace(.print)  // from one to the other: still what Design had
        #expect(model.showInspector && !model.showAppearance)
        model.setWorkspace(.design)
        #expect(model.showInspector && model.showAppearance)
    }

    /// The colours open over the job there, and closing them leaves the job.
    @Test func inPrintTheFilamentButtonNeverClosesTheJob() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        model.toggleAppearanceColumn()
        #expect(model.showInspector && model.showAppearance)
        model.toggleAppearanceColumn()
        #expect(model.showInspector && !model.showAppearance)
    }

    /// Lay on Floor changes the design, so it is done there.
    @Test func layOnFloorGoesToDesign() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        model.run(.layOnFloor)
        #expect(model.workspace == .design)
        #expect(model.pendingTool == .layOnFloor)
    }

    @Test func theFilamentButtonOpensTheColours() async throws {
        let model = try await box()
        model.showInspector = false
        model.toggleAppearanceColumn()
        #expect(model.showInspector && model.showAppearance)
        model.toggleAppearanceColumn()
        #expect(!model.showInspector)
    }

    @Test func anEmptyPartHasNothingToPrint() async throws {
        let model = DocumentModel(document: CADDocument())
        model.setWorkspace(.print)
        #expect(model.sketchOverlay().bed.isEmpty)
        #expect(PrintToolbar.statusText(model) == "Nothing to print yet")
    }

    /// Once Bambu Studio has sliced it, the status bar says its weight too: "About 4.8 g" stood under a panel that said 30 g.
    @Test func theStatusBarAgreesWithTheSlicer() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        #expect(PrintToolbar.statusText(model, estimate: .ready(PrintEstimate(seconds: 60, grams: 321))).hasPrefix("About 321 g"))
        #expect(!PrintToolbar.statusText(model, estimate: .working).contains("321"))
    }

    @Test func thePrintToolsAreAllThere() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        #expect(PrintToolbar(model: model).sections.map(\.id) == ["printer", "filament", "preview", "split", "side", "paint", "fit", "order", "drawing"])
        #expect(PrintToolbar.statusText(model).hasPrefix("About "))
    }
}

// The Print workspace: the bed always there, the print check opened for you, Lay on Floor at hand, the filament a click away.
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
        #expect(model.sketchOverlay().bed.count == 4)
        model.setWorkspace(.design)
        #expect(model.sketchOverlay().bed.isEmpty)
        #expect(!model.showPrinterBed, "the View menu's own switch is left as it was")
    }

    @Test func printOpensTheCheckAndClosesOnlyWhatItOpened() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        #expect(model.showPrintCheck)
        model.setWorkspace(.design)
        #expect(!model.showPrintCheck)

        model.showPrintCheck = true
        model.setWorkspace(.print)
        model.setWorkspace(.design)
        #expect(model.showPrintCheck, "it was open before, so it stays open")
    }

    @Test func layOnFloorStaysInPrint() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        model.run(.layOnFloor)
        #expect(model.workspace == .print)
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

    @Test func thePrintToolsAreAllThere() async throws {
        let model = try await box()
        model.setWorkspace(.print)
        #expect(PrintToolbar(model: model).sections.map(\.id) == ["printer", "filament", "check", "preview", "arrange", "split", "send"])
        #expect(PrintToolbar.statusText(model).hasPrefix("About "))
    }
}

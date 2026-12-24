// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import Foundation
import SwiftUI
import Testing
@testable import Dimensions

/// The window's workspaces (Design and the Mold studio): which are offered, and what switching does to what is open.
@Suite(.serialized) @MainActor struct WorkspaceTests {
    /// Runs `body`: Mold is in every build, so there is nothing to switch on.
    private func withMold(_ body: () throws -> Void) rethrows { try body() }

    @Test func anEmptyPartOpensOnTheStartPageAndOneWithFeaturesInDesign() {
        #expect(DocumentModel(document: CADDocument()).workspace == .start)
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20", length: "20", height: "10")))]
        #expect(DocumentModel(document: d).workspace == .design)
    }

    @Test func everyWorkspaceIsOffered() {
        #expect(Workspace.available == [.start, .design, .test, .print, .render, .mold, .split])
    }

    @Test func theFanListsTheWorkspacesInTheOrderOfTheWork() {
        #expect(Workspace.switchable == [.design, .test, .print, .render, .mold])
    }

    private func part() -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy)))]
        return DocumentModel(document: d)
    }

    @Test func splitIsEnteredFromPrintAndGoesBackThere() {
        let model = part()
        model.setWorkspace(.print)
        model.setWorkspace(.split)
        #expect(model.workspace == .split)
        model.leaveSplit()
        #expect(model.workspace == .print)
    }

    @Test func theTimelineComesBackOnceAfterTheFocusedWorkspaces() {
        let model = part()
        model.setWorkspace(.design)
        model.showTimeline = true
        model.setWorkspace(.print)
        #expect(!model.showTimeline)
        model.setWorkspace(.split)
        #expect(!model.showTimeline)
        model.setWorkspace(.test)
        #expect(!model.showTimeline)
        model.setWorkspace(.design)
        #expect(model.showTimeline)

        model.showTimeline = false
        model.setWorkspace(.print)
        model.setWorkspace(.split)
        model.setWorkspace(.design)
        #expect(!model.showTimeline, "it was closed before, so it stays closed")
    }

    /// Mold used to put the timeline away by itself, and brought it back into Test and Print when it was left.
    @Test func theTimelineStaysAwayFromMoldToTestAndPrint() {
        withMold {
            for next in [Workspace.test, .print] {
                let model = part()
                model.showTimeline = true
                model.setWorkspace(.mold)
                #expect(!model.showTimeline)
                model.setWorkspace(next)
                #expect(!model.showTimeline, "\(next) has no timeline, wherever it is entered from")
                model.setWorkspace(.mold)
                #expect(!model.showTimeline)
                model.setWorkspace(.design)
                #expect(model.showTimeline, "it was open before, so it is open again")
            }
        }
    }

    /// "Saved Hook.stl" is about the screen it was exported from; it used to follow into every other one.
    @Test func theSavedNoteStaysWhereItWasExported() {
        let model = part()
        model.setWorkspace(.print)
        model.lastExport = (model.documentRevision, [URL(fileURLWithPath: "/tmp/hook.stl")])
        #expect(model.savedFiles != nil)
        model.setWorkspace(.test)
        #expect(model.savedFiles == nil)
    }

    /// "There's nothing to print" stayed up over Render and Mold after Print had been left.
    @Test func aMessageStaysWhereItWasShown() {
        let model = part()
        model.setWorkspace(.print)
        model.alert = AlertInfo(title: "There's nothing to print", message: "")
        model.setWorkspace(.test)
        #expect(model.alert == nil)
    }

    @Test func everyWorkspaceButStartHasToolRows() {
        #expect(Workspace.allCases.filter(\.hasTools) == [.design, .test, .print, .render, .mold, .split])
    }

    @Test func switchingFinishesTheSketchBeingEdited() {
        withMold {
            let model = DocumentModel(document: CADDocument())
            model.beginSketch(on: .xy)
            #expect(model.workspace == .design)
            #expect(model.sketchSession != nil)
            model.setWorkspace(.mold)
            #expect(model.workspace == .mold)
            #expect(model.sketchSession == nil)
        }
    }

    @Test func switchingDropsAToolWaitingForPicksAndAPlanePick() {
        withMold {
            let model = DocumentModel(document: CADDocument())
            model.startSketch()
            #expect(model.isPickingSketchPlane)
            #expect(model.workspace == .design)  // the sketch button took the start page's place
            model.setWorkspace(.mold)
            #expect(!model.isPickingSketchPlane)
            model.setWorkspace(.design)
            model.run(.revolve)
            #expect(model.pendingTool == .revolve)
            model.setWorkspace(.mold)
            #expect(model.pendingTool == nil)
        }
    }

    @Test func switchingBackLeavesTheDocumentAlone() {
        withMold {
            let model = DocumentModel(document: CADDocument())
            let before = model.document
            model.setWorkspace(.mold)
            model.setWorkspace(.design)
            #expect(model.workspace == .design)
            #expect(model.document == before)
        }
    }

    @Test func aDesignToolRunFromTheStartPageGoesToDesign() {
        let model = DocumentModel(document: CADDocument())
        #expect(model.workspace == .start)
        model.run(.revolve)
        #expect(model.workspace == .design)
        #expect(model.pendingTool == .revolve)
    }

    @Test func theRenderWorkspaceTurnsTheRenderViewOnAndOff() {
        let model = DocumentModel(document: CADDocument())
        model.setWorkspace(.design)
        model.setWorkspace(.render)
        #expect(model.renderView)
        model.setWorkspace(.design)
        #expect(!model.renderView)
        #expect(model.workspace == .design)
    }

    @Test func turningTheRenderViewOnFromAMenuMovesTheSelectorAndBackAgain() {
        let model = DocumentModel(document: CADDocument())
        model.setWorkspace(.design)
        model.setRenderView(true)
        #expect(model.workspace == .render)
        model.setRenderView(false)
        #expect(model.workspace == .design)
    }

    @Test func leavingRenderForStartTurnsTheViewOffToo() {
        let model = DocumentModel(document: CADDocument())
        model.setWorkspace(.render)
        model.setWorkspace(.start)
        #expect(!model.renderView)
        #expect(model.workspace == .start)
    }

    @Test func startingASketchLeavesTheRenderView() {
        let model = DocumentModel(document: CADDocument())
        model.setWorkspace(.render)
        model.startSketch()
        #expect(!model.renderView)
        #expect(model.workspace == .design)
    }

    /// Render's options are in the right column, so the view keeps the part clear of them, also with the inspector away.
    @Test func rendersOptionsTakeTheRightColumn() {
        let model = DocumentModel(document: CADDocument())
        model.setWorkspace(.render)
        #expect(!model.showInspector && model.showsRightColumn)
        model.showRenderOptions = false
        #expect(!model.showsRightColumn, "closed, the whole view is the picture's")
        model.toggleAppearanceColumn()
        #expect(model.showsRightColumn && !model.inspectorOpen, "the colours alone")
        model.setWorkspace(.design)
        #expect(model.showInspector && model.showsRightColumn)
    }

    /// What is in the panel fits the column: wider than it, its left edge was cut off ("ender", "ustom"). In a sheet the panel sets no
    /// width of its own, so its size is what its rows need.
    @Test(arguments: RenderPanel.Tab.allCases) func rendersOptionsFitTheColumn(_ tab: RenderPanel.Tab) {
        let model = DocumentModel(document: CADDocument())
        model.setWorkspace(.render)
        let panel = NSHostingController(rootView: RenderPanel(model: model, tab: tab, inSheet: true))
        let size = panel.sizeThatFits(in: CGSize(width: Panel.inspectorWidth, height: 4000))
        #expect(size.width <= Panel.inspectorWidth)
    }

    @Test func pressingRenderAgainBringsItsOptionsBack() {
        let model = DocumentModel(document: CADDocument())
        model.setWorkspace(.render)
        model.showRenderOptions = false
        model.setWorkspace(.render)
        #expect(model.showRenderOptions)
        #expect(model.workspace == .render)
    }

    /// The workspace list draws each workspace's glyph: a name that is neither in the icon set nor an SF Symbol would draw nothing.
    @Test func everyWorkspaceHasAGlyphAndWords() {
        for workspace in Workspace.allCases {
            let known = IconGlyphs.table[workspace.symbol] != nil || NSImage(systemSymbolName: workspace.symbol, accessibilityDescription: nil) != nil
            #expect(known, "\(workspace.rawValue): no glyph or SF Symbol called \(workspace.symbol)")
            #expect(!workspace.summary.isEmpty && !workspace.contents.isEmpty)
        }
    }

    @Test func aPartMadeOnPurposeOpensInDesignAndTheFirstOneOnTheStartPage() {
        #expect(CADFile().model.workspace == .start)
        #expect(CADFile(startsInDesign: true).model.workspace == .design)
    }

    @Test func aStartPageIsRememberedAsOneUntilItStopsBeingOne() {
        let number = 987_654
        #expect(!StartPageWindows.contains(number))
        StartPageWindows.set(number, true)
        #expect(StartPageWindows.contains(number))
        StartPageWindows.set(number, false)
        #expect(!StartPageWindows.contains(number))
    }
}

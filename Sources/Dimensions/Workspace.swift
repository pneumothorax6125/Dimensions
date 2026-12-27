// The window's workspaces: the part of the app the tools and panels belong to. Design is the modelling the app
// began with (sketches, features, the timeline); Mold is the studio for making a printable mold of a body. A
// workspace is a way of working with the same document, not a feature: it is not saved and has no undo step. Split sits between them: it cuts a
// body that is too big for the printer into pieces with connectors, and the pieces can then go on to be a mold or be printed.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation

extension Preferences {
    /// Shows the Mold workspace in the window's mode selector while it is being built (Settings has no switch for it yet).
}

enum Workspace: String, CaseIterable, Identifiable, Sendable {
    // In the order of the work: the floating button lists them so (see `switchable`).
    case start = "Start"
    case design = "Design"
    case test = "Test"
    case print = "Print"
    case render = "Render"
    case mold = "Mold"
    case split = "Split"

    var id: String { rawValue }

    /// The workspaces there are. The iPad has its own start screen, so no Start there, and neither Test nor Print (their
    /// checks are the Mac's, like Check for Printing).
    static var available: [Workspace] {
        #if os(macOS)
        allCases
        #else
        allCases.filter { $0 != .start && $0 != .test && $0 != .print }
        #endif
    }

    /// The workspaces the floating button offers: Split is entered from Print, as Sketch is from Design.
    static var switchable: [Workspace] { available.filter { $0 != .start && $0 != .split } }

    /// What the Window menu lists: a workspace's key works only from there.
    static var inWindowMenu: [Workspace] { switchable + [.split] }

    /// Workspaces about the finished part rather than its making: the timeline is put away while one is open.
    var hidesTimeline: Bool { self == .split || self == .print || self == .test || self == .mold }

    /// Workspaces whose right column is the job itself, not the design's inspector: it opens with them.
    var hasJobPanel: Bool { self == .print || self == .test }

    /// Whether the workspace has a row of tool islands under the toolbar. Start is a page of its own.
    var hasTools: Bool { self != .start }

    var help: String {
        switch self {
        case .start: "The start page: new and recent parts, and the ways to begin"
        case .design: "Draw the part: sketches, shapes and the timeline of steps"
        case .test: "Test the part before you print it: whether it holds a weight, and whether its moving pieces run without hitting anything"
        case .print: "Get the part ready to print: the bed, its weight, the print check and the hand-off to Bambu Studio"
        case .split: "Cut a part that is too big for the bed into pieces, with connectors (from Print)"
        case .mold: "Make a printable mold of a body, to cast copies of it"
        case .render: "Show the part on a floor with a light you set, for presentation"
        }
    }
}

/// The two sides of the Test workspace.
enum TestMode: String, CaseIterable, Sendable {
    /// Whether the part holds a weight (StrengthTests.swift).
    case strength = "Strength"
    /// Whether its moving pieces run free (MotionTests.swift).
    case motion = "Motion"
}

extension DocumentModel {
    /// Whether the right column is there: the inspector or the workspace's job, and in Render its options too.
    var showsRightColumn: Bool {
        #if os(macOS)
        showInspector || (renderView && showRenderOptions && sketchSession == nil)
        #else
        showInspector
        #endif
    }

    /// The workspace a part opens in: the start page while it is empty, otherwise Design.
    static func openingWorkspace(for document: CADDocument) -> Workspace {
        #if os(macOS)
        document.features.isEmpty ? .start : .design
        #else
        .design  // the iPad's start screen is outside the part
        #endif
    }

    /// Moves the window to a workspace. A sketch being edited is finished and a tool waiting for picks is dropped first,
    /// since the tools they belong to are not there any more; leaving Render turns its view off, entering it turns it on.
    func setWorkspace(_ next: Workspace) {
        guard next != workspace else {
            if next == .render { showRenderOptions = true }  // the Render segment pressed again brings its panel back
            return
        }
        guard Workspace.available.contains(next) else { return }
        alert = nil  // a message still open is about the screen being left
        if sketchSession != nil { finishSketch() }
        if isPickingSketchPlane { cancelSketchPlanePick() }
        if pendingTool != nil { cancelTool() }
        endSideDownPick()
        endFitSpotPick()
        showFitPiece = false
        endMakingMove()
        // Read before the Render view is switched: turning it on or off moves `workspace` itself, and the workspace
        // being left (Mold, Split) must still be told it was left, or its scene and bounds linger (a floor under a body that floats).
        let previous = workspace
        if previous.hasJobPanel, !next.hasJobPanel { jobPanelChanged(entering: false) }  // before Render notes what it puts away
        if renderView, next != .render { applyRenderView(false) }
        if next == .render { applyRenderView(true) }
        workspace = next
        if previous == .print, printPreviewIsPrints { setPrintPreview(false) }  // Layers is Print's own button
        #if os(macOS)
        arrangingPlate = false
        plateDrag = nil
        endPainting()
        #endif
        dropUnusableEdges()
        // The timeline goes on the way into Split, Print, Test or Mold, and comes back (if it was open) on the way out of them.
        if next.hidesTimeline && !previous.hidesTimeline {
            timelineHiddenByWorkspace = showTimeline
            showTimeline = false
        } else if !next.hidesTimeline && previous.hidesTimeline {
            if timelineHiddenByWorkspace {
                if renderView { panelsHiddenByRender.timeline = true } else { showTimeline = true }  // Render keeps its panels away until it is left
            }
            timelineHiddenByWorkspace = false
        }
        if next.hasJobPanel, !previous.hasJobPanel { jobPanelChanged(entering: true) }
        if next.hidesTimeline { selectedFeature = nil }  // a step can't be seen or changed there, nor its arrows
        #if os(macOS)
        lastExport = nil  // "Saved…" is about the screen it was exported from        // The bodies lie on the bed in Print, and go back to where they are drawn after it.
        if next == .print || previous == .print { sceneRevision += 1; overlayRevision += 1; fitRevision += 1 }
        if next == .test, testMode == .strength { rerunStaleStressTests() }
        // A step of the move check is drawn in place of the part: only there.
        if motion.step != nil || motion.frame != nil, next == .test || previous == .test { sceneRevision += 1; overlayRevision += 1 }
        #endif
        // The one left first, then the one entered: both set what a click on a body does, and the last word is the new one's.
        if previous == .mold { moldWorkspaceChanged(entering: false) }
        if previous == .split { splitWorkspaceChanged(entering: false) }
        if next == .mold { moldWorkspaceChanged(entering: true) }
        if next == .split { splitWorkspaceChanged(entering: true) }
    }

    /// Whether a body's edges can be picked here. A strength test holds and pushes faces only.
    var edgesCanBePicked: Bool { !(workspace == .test && testMode == .strength) && pendingTool?.accepts(.edge) != false }

    /// Lets go of edges picked where they were of use, on the way to where they are not.
    func dropUnusableEdges() {
        if !edgesCanBePicked, selection.contains(where: \.isEdge) { selection.removeAll(where: \.isEdge) }
    }

    #if os(macOS)
    /// Back in Strength after a change:the tests that had run are run again, so the colours and margins are the part's.
    func rerunStaleStressTests() {
        watchStressFacing()
        guard !stressRunning else { return }
        // A part turned in the design asks what down is first (StressTurn.swift).
        let stale = document.stressTests.filter { stressStale($0.id) && stressTurn($0) == nil }
        if !stale.isEmpty { runStressTests(stale) }
    }

    /// View ▸ Strength, View ▸ Motion and the command palette's: the Test workspace on that side.
    func openTest(_ mode: TestMode) {
        if workspace == .test { setTestMode(mode) } else { testMode = mode; setWorkspace(.test) }
    }
    #endif

    /// Split's Done: back to Print, where it was entered from.
    func leaveSplit() { setWorkspace(.print) }

    /// A design tool is about to run (from a key, a menu or a button of the start page): the window goes to Design first.
    func ensureDesignWorkspace() {
        if workspace != .design { setWorkspace(.design) }
    }
}

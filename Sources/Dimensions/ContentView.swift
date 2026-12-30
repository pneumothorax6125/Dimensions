// Main window: browser + parameters on the left, viewport in the middle, inspector on the right, timeline along the bottom.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
#endif
import CADCore
import CADKernel
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
/// One document window.
struct ContentView: View {
    let file: CADFile
    let fileURL: URL?

    var body: some View {
        // Every open (and the first save) draws a new picture of the part for the recent parts list. A part that comes back behind
        // another, as after a restart, keeps the one it has until its tab is shown: 91 parts drew 182 pictures first.
        DocumentWindow(model: file.model, guide: file.guide, fileURL: fileURL, whenShown: captureThumbnail)
            .onAppear { file.fileURL = fileURL }
            .onChange(of: fileURL) { captureThumbnail() }
            // Revert To gives the window a new copy of the part: everything in it (the view, Undo…) is made again for that one.
            .id(ObjectIdentifier(file.model))
    }

    /// Tells the document which file it is shown from and has it draw a new picture of the part.
    private func captureThumbnail() {
        file.fileURL = fileURL
        if fileURL != nil { file.captureThumbnailOnOpen() }
    }
}

struct DocumentWindow: View {
    @Bindable var model: DocumentModel
    let guide: TutorialGuide
    let fileURL: URL?
    /// Called once, when the window is first shown.
    var whenShown: () -> Void = {}
    private var shortcuts = ShortcutStore.shared  // tooltips name the shortcuts, which the user can change
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Preferences.showGrid) private var showGrid = true
    @AppStorage(Preferences.unitSystem) private var unitSystem = Preferences.UnitSystem.system
    @AppStorage(Preferences.gridSizeMetric) private var gridSizeMetric = 0.0
    @AppStorage(Preferences.gridSizeUS) private var gridSizeUS = 0.0
    @AppStorage(Preferences.sketchPaper) private var sketchPaper = Preferences.SketchPaper.blue
    @AppStorage(Preferences.showAxes) private var showAxes = true
    @AppStorage(Preferences.studioLook) private var studioLook = true
    @AppStorage(Preferences.showConstraints) private var showConstraints = true
    /// The window's width: below this, the Finish Sketch button drops its title so the sketch
    /// tools still fit, and below the width they need, each group gives up its tools one at a time, then they become
    /// one Tools menu.
    @State private var windowWidth: CGFloat = 1200
    static let titledSketchWidth: CGFloat = 1100
    /// How wide the tool row is in each layout, for the current mode, the pins and the title setting. Measured on a copy of the row
    /// that is never shown, so that a layout too wide for the window can be measured too.
    @State private var toolRowWidths: [ToolbarLayout: CGFloat] = [:]
    /// The `toolRowSignature` they were measured for.
    @State private var toolRowsMeasured = ""
    /// How tall the island bar is, so the panels start under it and the camera centres on what it leaves free.
    @State private var barHeight: CGFloat = 68
    /// What this window tells the system: whether it is a Start page.
    @State private var chrome = WindowChrome()
    /// The list of workspaces under the ribbon is open.
    @State private var workspaceListOpen = false
    /// The tools pinned in each group, read again when a preference changes (this window is drawn again only when they differ).
    @State private var pins = Self.readPins()
    private static func readPins() -> String {
        pinnedGroups.map { UserDefaults.standard.string(forKey: Preferences.toolbarPins($0)) ?? "-" }.joined(separator: "|")
    }

    private static let pinnedGroups = ["design.create", "design.shapes", "design.modify", "design.fittings", "design.construct", "design.inspect",
                                       "sketch.draw", "sketch.modify", "sketch.transform", "sketch.constraints"]
    private var titled: Bool { model.sketchSession == nil || windowWidth >= Self.titledSketchWidth }
    /// What the width of the tool row depends on, for the task that measures it.
    private var toolRowSignature: String {
        "\(model.workspace.rawValue) \(model.sketchSession != nil) \(titled) \(model.isPickingSketchPlane) \(pins)"
    }
    /// The widest layout that fits between the window's edges (see `ToolbarLayout`).
    private var toolbarLayout: ToolbarLayout {
        .fitting(Self.toolRoom(windowWidth: windowWidth, stripWidth: tabStrip.width), widths: toolRowWidths)
    }
    /// What the toolbar keeps clear at each side of its centred groups: the window buttons at the left, undo and redo at the right.
    static let toolbarSideRoom: CGFloat = 110
    /// The room the tools have: centred in the toolbar, the same room at both sides (the window buttons' width at the left and
    /// undo/redo's at the right), less the tab strip that follows the window buttons. The tools are let off centre by the strip's
    /// width rather than kept clear of it at both sides, which would fold them into menus long before they need to be.
    static func toolRoom(windowWidth: CGFloat, stripWidth: CGFloat) -> CGFloat {
        windowWidth - 2 * toolbarSideRoom - stripWidth
    }
    /// The size of the tab strip in the title row, for the tabs this window has.
    private var tabStrip: TabStripLayout { TabStripLayout(count: chrome.tabs.count, windowWidth: windowWidth) }
    /// What each group adds to its tools' own width in the toolbar: its capsule's padding and the gap to the next.
    static let toolbarGroupRoom: CGFloat = 32

    /// Measures every layout on copies of the row's sections, as the toolbar shows them and with each one's capsule added, narrowing
    /// until each group is down to one tool.
    private func measureToolRows() -> [ToolbarLayout: CGFloat] {
        Self.measureToolRows(titled: titled, sections: sections)
    }
    static func measureToolRows(titled: Bool, sections: (ToolbarLayout) -> [ToolSection]) -> [ToolbarLayout: CGFloat] {
        func row(_ layout: ToolbarLayout) -> [CGFloat] {
            sections(layout).map { NSHostingView(rootView: SectionedToolbar.content($0, titled: titled)).fittingSize.width + toolbarGroupRoom }
        }
        func sum(_ row: [CGFloat]) -> CGFloat { row.reduce(0, +) }
        let groups = sections(.full).map(\.isGroup)
        var bare: [[CGFloat]] = []
        for trim in 0..<32 {
            let next = row(.trimmed(trim))
            if let last = bare.last, sum(next) >= sum(last) - 0.5 { break }
            bare.append(next)
        }
        var widths = ToolbarLayout.widths(bare, groups: groups) { .trimmed($0, back: $1) }
        widths.merge(ToolbarLayout.widths(ToolbarLayout.namedTrims.map { row(.named($0)) }, groups: groups) { .named($0, back: $1) }) { $1 }
        widths[.single] = sum(row(.single))
        return widths
    }

    @Environment(\.controlActiveState) private var activeState
    /// Sketch mode tints the band behind the toolbar's islands while the window is active.
    private var sketchTint: Bool {
        #if DEBUG
        // DIMENSIONS_FORCE_TINT=1 tints a sketching window that is not the active one too, to look at it in a test copy.
        if ProcessInfo.processInfo.environment["DIMENSIONS_FORCE_TINT"] == "1" { return model.sketchSession != nil }
        #endif
        return model.sketchSession != nil && activeState != .inactive
    }
    /// Files are being dragged over the window.
    @State private var fileDropTargeted = false
    /// How much the window's (transparent) titlebar covers at the top, where the content's safe area starts.
    @State private var safeTop: CGFloat = 0

    /// What the ribbon's buttons draw in while the band is tinted: black or white by contrast with the tint; nil off the tint.
    private var panelToggleInk: Color? { sketchTint ? ContrastColor.ink(on: sketchPaper.toolbarNSColor) : nil }

    var body: some View {
        let _ = shortcuts.watch()
        documentContent
        .toolbar {
            // The open parts, right of the window buttons, in place of the system's tab bar (see `WindowTabStrip`).
            TabStripToolbarItem(chrome: chrome, layout: tabStrip)
            SectionedToolbar(sections: nativeSections, titled: titled)
            if showsTools {
                ToolbarItem(placement: .primaryAction) { UndoRedoButtons(model: model, ink: nil).chromeGroup() }
                    .withoutSharedBackground()  // the system's glass stays light on Render's black backdrop, under white arrows
            }
        }
        .toolbar(removing: .title)
        // No band behind the toolbar: its groups are glass of their own, over the 3D view.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar(model.uiHidden ? .hidden : .visible, for: .windowToolbar)
        .background(HideUIKeyMonitor { model.toggleUIHidden() })
        .background(WindowChromeAttach(chrome: chrome))
        .modifier(WindowLook(dark: model.renderView && model.renderSettings.hasDarkBackdrop))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .task(id: chrome.isAwake ? toolRowSignature : toolRowsMeasured) {
            guard chrome.isAwake, toolRowsMeasured != toolRowSignature else { return }
            toolRowWidths = measureToolRows()
            toolRowsMeasured = toolRowSignature
        }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let now = Self.readPins()
            if now != pins { pins = now }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.printedModel.recheckPresets()  // other presets may have been picked in Bambu Studio meanwhile
            model.printEstimator.presetsMayHaveChanged()
            Task { await model.checkOriginals() }
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { safeTop = $0 }
        .modifier(AccentScope(sketching: model.sketchSession != nil))
        .focusedSceneValue(\.documentModel, model)
        .focusedSceneValue(\.tutorialGuide, guide)
        .environment(\.tutorialSpotlight, guide.spotlight)
        .environment(\.completionModel, model)
        .onAppear {
            model.undoManager = undoManager
            model.fileURL = fileURL
            if AIFeature.isAvailable, activeState == .key { DocumentRegistry.shared.activate(model) }
            if let fileURL { RecentParts.note(fileURL) }
            AppWindows.openWindow = openWindow
            if guide.isActive, model.workspace == .start { model.setWorkspace(.design) }  // a part opened to its tutorial
            #if os(macOS)
            importPendingFile()
            Task { await model.checkOriginals() }
            chrome.cameToFront = { [weak model] in
                guard let model else { return }
                if AIFeature.isAvailable { DocumentRegistry.shared.activate(model) }
                Task { await model.checkOriginals() }  // an original may have been changed in another tab or window
            }
            chrome.isBusy = { [weak model, weak guide] in
                guard let model else { return false }
                return model.sketchSession != nil || model.pendingTool != nil || model.showPalette || model.makingPicture
                    || model.importProgress != nil || guide?.isActive == true
            }
            model.hostDocument = { [weak chrome] in chrome?.document }  // so an assistant can save the part
            model.nameHostDocument = { [weak chrome] in chrome?.nameUnsavedPart($0) }
            #endif
        }
        .onChange(of: chrome.wasShown, initial: true) { if chrome.wasShown { whenShown() } }
        .onChange(of: undoManager) { model.undoManager = undoManager }
        // A part that is only a Start page is a launcher, not a part (see `StartPageWindows`).
        .onChange(of: model.isOnlyStartPage, initial: true) { chrome.setStartPage($1) }
        // The part's picture is the small icon in front of its tab's title.
        .onChange(of: model.thumbnailPNG, initial: true) { chrome.setIcon($1) }
        // The start page makes way when the part gets something in it (an import, or an AI client building) or the tutorial begins.
        .onChange(of: model.document.features.isEmpty) { if !model.document.features.isEmpty, model.workspace == .start { model.setWorkspace(.design) } }
        .onChange(of: guide.isActive) { if guide.isActive, model.workspace == .start { model.setWorkspace(.design) } }
        .onChange(of: activeState) {
            if AIFeature.isAvailable, activeState == .key { DocumentRegistry.shared.activate(model) }
        }
        .onChange(of: fileURL) { old, _ in
            model.fileURL = fileURL
            model.fileMoved(from: old, to: fileURL)
            if let fileURL { RecentParts.note(fileURL) }  // saved for the first time, or saved as
        }
        .modifier(DocumentDialogs(model: model))
        // STEP, STL, SVG and DXF files dropped anywhere on the window are imported.
        .onDrop(of: [.fileURL], isTargeted: $fileDropTargeted) { model.importDropped(providers: $0) }
        .overlay { if fileDropTargeted { FileDropHighlight() } }
        .animation(.easeOut(duration: DS.Duration.fast), value: fileDropTargeted)
    }

    #if os(macOS)
    /// A part opened from a STEP or STL file in Finder imports it now that its window is up, and takes the file's name.
    private func importPendingFile() {
        guard let url = model.pendingImport else { return }
        model.pendingImport = nil
        Task {
            if await model.importSTEP(from: url) { model.namePart(url.deletingPathExtension().lastPathComponent) }
        }
    }
    #endif

    /// The tools are in the window's native toolbar, each group a glass capsule of its own, in every workspace but Start (a page of its
    /// own, with its own way out) and not while the UI is hidden.
    /// Nor in a tab that has long been out of use (see `OpenTabs`).
    private var showsTools: Bool { chrome.isAwake && !model.uiHidden && model.workspace != .start }
    /// The groups of the toolbar for the workspace (and sketch mode), at the layout the window has room for.
    private func sections(_ layout: ToolbarLayout) -> [ToolSection] {
        switch model.workspace {
        case .split: SplitToolbar(model: model).sections
        case .test: model.testMode == .motion ? MotionToolbar(model: model).sections : StrengthToolbar(model: model).sections
        case .print: PrintToolbar(model: model).sections
        case .mold: MoldToolbar(model: model).sections
        case .render: RenderToolbar(model: model).sections
        case .design:
            if let session = model.sketchSession {
                SketchToolbar(model: model, session: session, layout: layout).sections
            } else {
                DesignToolbar(model: model, layout: layout).sections
            }
        case .start: []
        }
    }
    private var nativeSections: [ToolSection] { showsTools ? sections(toolbarLayout) : [] }
    /// How far the toolbar reaches down from the top of the window: the content's safe area starts under it.
    private var ribbonBottom: CGFloat { safeTop }
    /// How far the tools reach below the top of the safe area, which is where the panels start: nothing, the toolbar is the window's own.
    private var chromeTop: CGFloat { 0 }

    /// The window's content and its floating panels. The dialogs are added in `body`.
    private var documentContent: some View {
        DocumentPanels(model: model, guide: guide, viewport: viewport,
                       chrome: EmptyView(), topChrome: chromeTop, showsStartCard: false, showsPanels: chrome.isAwake)
        // The Start workspace is a page as big as the window, over the view and the panels; the toolbar and the ribbon stay over it.
        // What it covers is hidden from VoiceOver and out of the Tab key loop (disabled, so no button or field under the page can be
        // reached with the keyboard; the page is opaque, so nothing shows of it).
        .accessibilityHidden(model.workspace == .start)
        .disabled(model.workspace == .start)
        .overlay {
            if model.workspace == .start, chrome.isAwake {
                StartPage(model: model, guide: guide)
                    .transition(.opacity)
            }
        }
        // What can open or run while the Start page is up is drawn over it (elsewhere DocumentPanels draws them): the command
        // palette, and how far a big import is.
        .overlay {
            if model.workspace == .start {
                ZStack {
                    if model.showPalette { CommandPaletteView(model: model) }
                    if let progress = model.importProgress {
                        LoadingCard(title: progress.title, fraction: progress.fraction, detail: progress.detail)
                    }
                }
            }
        }
        // The workspaces (and Sketch) are a floating button at the bottom right of the view, over everything but the Start page.
        .overlay(alignment: .bottomTrailing) {
            if showsTools {
                WorkspaceFab(model: model)
                    .padding(.trailing, (model.showsRightColumn ? Panel.inspectorWidth + Panel.margin : 0) + Panel.margin)
                    .padding(.bottom, Panel.bottomInset(timeline: model.showTimeline) + Panel.margin)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: DS.Duration.fast), value: model.workspace == .start)
    }

    /// The 3D view, once the window has been shown (see `WindowChrome.wasShown`).
    @ViewBuilder private var viewport: some View {
        if chrome.wasShown {
            ViewportView(model: model, sceneRevision: model.sceneRevision, overlayRevision: model.overlayRevision,
                             highlighted: model.highlighted, picked: model.selection, fitRevision: model.fitRevision,
                             cameraRevision: model.cameraCommand?.revision ?? 0, orthographic: model.orthographic,
                             visualStyle: model.shownStyle, printPreview: model.printPreview,
                             printLayer: model.printLayer, printNozzle: model.printNozzle,
                             renderSettings: model.renderView ? model.renderSettings : nil, studioLook: studioLook,
                             printedRevision: model.printedModel.revision, supports: model.shownSupports,
                             spinning: model.renderView && model.renderSpinning && model.sketchSession == nil,
                             sectionPlane: model.sectionClip, explodeOffsets: model.explodeOffsets, sketchSlice: model.sketchSlicePlane,
                             showGrid: model.hasOwnGridSetting ? model.workspaceShowsGrid : showGrid, gridSetting: "\(unitSystem.rawValue)/\(gridSizeMetric)/\(gridSizeUS)", sketchPaper: sketchPaper, showAxes: showAxes && model.sketchSession == nil, showConstraints: showConstraints,
                             panelInsets: (model.showSidebar ? Panel.sidebarWidth + Panel.margin : 0,
                                           model.showsRightColumn ? Panel.inspectorWidth + Panel.margin : 0,
                                           Panel.bottomInset(timeline: model.showTimeline)),
                             chromeTop: ribbonBottom)
        } else {
            Color(nsColor: .windowBackgroundColor)
        }
    }
}
#endif

/// The instruction next to the cursor while the app waits for a pick ("Select a plane or planar face"),
/// just below and right of the pointer and kept inside the window.
struct CursorPrompt: View {
    let model: DocumentModel
    @State private var size = CGSize.zero

    var body: some View {
        GeometryReader { geo in
            if let text = model.cursorPrompt, let p = model.cursorPromptAt {
                Text(text)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: DS.Radius.checkbox))
                    .overlay(RoundedRectangle(cornerRadius: DS.Radius.checkbox).strokeBorder(Color(nsColor: .separatorColor)))
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                    .offset(x: min(max(p.x + 18, 0), max(geo.size.width - size.width, 0)),
                            y: min(max(p.y + 18, 0), max(geo.size.height - size.height, 0)))
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

#if os(macOS)
/// Runs `action` when the Show/Hide UI shortcut is pressed in this window. Read from the key event itself rather
/// than a menu key equivalent, which doesn't match a symbol like @ on every keyboard layout.
struct HideUIKeyMonitor: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.action = action }

    final class MonitorView: NSView {
        var action: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.matches(event) else { return false }
                    self.action()
                    return true
                }
                return handled ? nil : event
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }

        private func matches(_ event: NSEvent) -> Bool {
            guard event.window === window, !event.isARepeat, let chord = Shortcuts.chord(.hideUI) else { return false }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            // The key may be typed with shift or option (@), so for a symbol only the other modifiers must agree.
            let symbol = !(chord.key.isLetter || chord.key.isNumber)
            let wanted = chord.modifiers
            var held: KeyChord.Modifiers = []
            if flags.contains(.command) { held.insert(.command) }
            if flags.contains(.control) { held.insert(.control) }
            if !symbol {
                if flags.contains(.option) { held.insert(.option) }
                if flags.contains(.shift) { held.insert(.shift) }
            }
            let need = symbol ? wanted.subtracting([.shift, .option]) : wanted
            guard held == need else { return false }
            let typed = event.characters?.first.map { Character($0.lowercased()) }
            let bare = event.characters(byApplyingModifiers: [])?.first.map { Character($0.lowercased()) }
            return typed == chord.key || bare == chord.key
        }
    }
}

/// Shown on an empty part: the two ways to begin.
#endif

struct StartCard: View {
    let model: DocumentModel
    let guide: TutorialGuide

#if os(macOS)
    private static let footnote = "Right-click in the view for more · File › Open Example Parts to learn from"
#else
    private static let footnote = "Press and hold in the view for more · Help › Load Example Part to learn from"
#endif

    var body: some View {
        VStack(spacing: DS.Spacing.space5) {
            Text("Start your part").font(.title2.weight(.semibold))
            Text("Draw a sketch on a plane and extrude it, or place a shape and change it from there.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            HStack(spacing: DS.Spacing.space4) {
                Button { model.startSketch() } label: { Label("Sketch", systemImage: "pencil.and.outline") }
                    .buttonStyle(.borderedProminent)
                Button { model.run(.box) } label: { Label("Box", systemImage: "cube") }
                Button { model.run(.cylinder) } label: { Label("Cylinder", systemImage: "cylinder") }
            }
            .controlSize(.large)
            Button { guide.start() } label: { Label("New to CAD? Follow the tutorial: a \(guide.kind.title.lowercased())", systemImage: "graduationcap") }
                .buttonStyle(.platformLink)
                .padding(.top, DS.Spacing.space5)  // a bigger gap below the three buttons
            Text(Self.footnote)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(DS.Spacing.space8)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
    }
}

/// Shown while something takes a while before the model can be shown: a bar for how far it has got (a bar that
/// just moves if that can't be told), and what it is on.
struct LoadingCard: View {
    let title: String
    let fraction: Double?
    let detail: String

    /// A part that opens slowly: how many features are built, and the one being built.
    init(progress: RegenProgress) {
        self.init(title: "Building the model…", fraction: Double(progress.done) / Double(max(progress.total, 1)),
                  detail: "\(progress.feature) · \(progress.done + 1) of \(progress.total)")
    }

    /// `cancel`: a button to stop it, for what can be stopped.
    init(title: String, fraction: Double?, detail: String, cancel: (() -> Void)? = nil) {
        self.title = title
        self.fraction = fraction
        self.detail = detail
        self.cancel = cancel
    }
    private let cancel: (() -> Void)?

    var body: some View {
        VStack(spacing: DS.Spacing.space4) {
            Text(title).font(.headline)
            Group {
                if let fraction { ProgressView(value: min(max(fraction, 0), 1)) } else { ProgressView() }
            }
            .progressViewStyle(.linear)
            .frame(width: 220)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .frame(width: 240)
            if let cancel { Button("Cancel", role: .cancel, action: cancel) }
        }
        .padding(DS.Spacing.space8)
        .floatingMaterial(in: .rect(cornerRadius: DS.Radius.window))
        .accessibilityElement(children: cancel == nil ? .combine : .contain)
    }
}

/// Sizes of the floating panels.
enum Panel {
    static let sidebarWidth: CGFloat = 280
    static let inspectorWidth: CGFloat = 290
    /// Gap between a panel and the window edge.
    static let inset: CGFloat = DS.Spacing.space4
    /// A panel's width plus its gaps: how much of the viewport it covers.
    static let margin: CGFloat = 2 * DS.Spacing.space4

    /// The status bar's height: its tallest pill's, the filament's weight.
    static let statusBarHeight: CGFloat = DS.ControlHeight.xlarge

    /// The room the system keeps at the bottom edge for its swipe bar (the iPad's home indicator): the timeline and the status bar sit above
    /// it. Set by the iPad's editor from the safe area; 0 on the Mac.
    nonisolated(unsafe) static var bottomSafe: CGFloat = 0

    /// How much the timeline and status bar cover at the bottom of the viewport.
    static func bottomInset(timeline: Bool) -> CGFloat {
        (timeline ? TimelineBar.height + inset : 0) + statusBarHeight + 2 * inset + bottomSafe
    }

    /// Where a bar that belongs to the step or tool in hand sits: above the status bar, and on the Mac above the workspace
    /// button too, which would cover its end in a small window.
    static func barInset(timeline: Bool) -> CGFloat {
        #if os(macOS)
        bottomInset(timeline: timeline) + margin + WorkspaceFab.size + inset
        #else
        (timeline ? TimelineBar.height + 2 * inset : inset) + statusBarHeight + inset
        #endif
    }
}

extension View {
    /// A floating glass panel: rounded, inset from the window edge, full height.
    func floatingPanel(width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.window, style: .continuous)
        return self
            .scrollContentBackground(.hidden)
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .clipShape(shape)
            .background { Color.clear.panelMaterial(in: shape) }
    }
}

/// The bottom line: a pill for each thing it says. What the mouse does or the tool wants at the left, what is known of the part
/// (what is picked, whether it fits the bed, its weight) at the right.
struct StatusBar: View {
    let model: DocumentModel
    @AppStorage(Preferences.mousePicks) private var mousePicks = 0

    var body: some View {
        HStack(spacing: DS.Spacing.space3) {
            if model.pendingTool == .pattern { patternPicker.statusPill() }
            if !saysNothing { message.lineLimit(1).statusPill().layoutPriority(1) }  // the first to be cut short in a narrow window
            Spacer(minLength: 0)
            BrokenStepsPill(model: model).layoutPriority(4)
            #if os(macOS)
            BedVerdictPill(model: model).layoutPriority(2)
            #endif
            Group {
                if !model.selection.isEmpty, model.workspace != .mold, model.workspace != .split { Text("\(model.selection.count) selected") }
                if let ai = model.aiActivity { Label("AI is editing the model · \(ai)", systemImage: "sparkles").foregroundStyle(.tint) }
                if model.isImporting { Text(model.importProgress?.title ?? "Reading the file…").foregroundStyle(.secondary) }
                if let step = model.regenProgress {
                    Text("Building \(step.feature) · \(step.done + 1) of \(step.total)").foregroundStyle(.secondary)
                }
                #if os(macOS)
                // Print, Split and Mold say it beside their Export button.
                if ![.print, .split, .mold].contains(model.workspace), let saved = model.savedFiles { Label(model.savedFilesWords(saved), systemImage: "checkmark.circle") }
                #endif
                if model.isRegenerating || model.isImporting {
                    ProgressView().controlSize(.small)
                } else if model.workspace == .split {
                    if model.splitBuilding { ProgressView().controlSize(.small) }
                } else if model.workspace == .mold {
                    if model.moldBuilding { ProgressView().controlSize(.small) }
                } else if model.workspace == .test {
                    #if os(macOS)
                    if model.stressRunning || model.motion.running { ProgressView().controlSize(.small) }
                    Text(model.testMode == .motion ? MotionToolbar.statusText(model) : StrengthToolbar.statusText(model)).foregroundStyle(.secondary)
                    #endif
                } else if model.workspace == .print, PrintToolbar.statusWords(model) == nil {
                    Text(PrintToolbar.statusText(model)).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .fixedSize()
            .statusPill()  // on a Group: each of them gets its own
            .layoutPriority(3)
            if showsWeight, let words = PrintToolbar.statusWords(model) {
                // The same words everywhere, so Design can't say another weight than Print.
                WeightPill(weight: words.weight, rest: words.rest, sketching: model.sketchSession != nil)
                    .help(PrintToolbar.statusHelp(model))
                    .layoutPriority(3)
            }
        }
        .frame(height: Panel.statusBarHeight)
        .onChange(of: model.selection) { _, picked in
            if !picked.isEmpty, !Preferences.knowsTheMouse(picks: mousePicks) { mousePicks += 1 }
        }
    }

    /// Whether the filament's weight is said now: in Print, and wherever the design is worked on, once it is built.
    private var showsWeight: Bool {
        guard !model.isRegenerating, !model.isImporting, ![.split, .mold, .test].contains(model.workspace) else { return false }
        return model.workspace == .print || model.result != nil && !model.printBodies.isEmpty
    }

    /// Whether the hint has no words now, as in Print and Test before there is a body, or only the mouse help the user knows by now:
    /// no pill then.
    private var saysNothing: Bool {
        if model.workspace == .split { return model.splitStatusText.isEmpty }
        if model.workspace == .mold { return model.moldStatusText.isEmpty }
        return isIdle && (model.idleHint.isEmpty || model.idleHintIsMouseHelp && Preferences.knowsTheMouse(picks: mousePicks))
    }

    /// Whether `message` has come to its last case, the idle hint: nothing is open, being picked, dragged or pointed at.
    private var isIdle: Bool {
        model.sketchSession == nil && !model.isPickingSketchPlane && !model.pickingSideDown && model.paintBrush == nil
            && !model.pickingFitSpot && model.makingMove == nil && model.pendingTool == nil && model.holeMoveStart == nil
            && model.dragHandle == nil && model.selectedProfiles.isEmpty && model.hovered == nil
    }

    /// The Pattern tool's choices: what to repeat, and whether the next click picks that or the axis.
    private var patternPicker: some View {
        HStack(spacing: DS.Spacing.space3) {
            SegmentedPicker(selection: Binding(get: { model.patternSource }, set: { model.setPatternSource($0) }), compact: true,
                            label: "Repeat") { $0.rawValue }
            SegmentedPicker(selection: Binding(get: { model.patternChoosingAxis }, set: { model.setPatternChoosingAxis($0) }),
                            options: [false, true], compact: true, label: "Next click picks") { $0 ? "Axis or Path" : model.patternSource.rawValue }
        }
        .fixedSize()
    }

    @ViewBuilder private var message: some View {
        if model.workspace == .split {
            Text(Hint.text(model.splitStatusText)).foregroundStyle(.secondary)
        } else if model.workspace == .mold {
            Text(Hint.text(model.moldStatusText)).foregroundStyle(.secondary)
        } else if let session = model.sketchSession {
            hintText(session.statusText)
                .foregroundStyle(session.messageIsRefusal || session.solve?.status == .failed ? Color.red : Color.secondary)
        } else if model.isPickingSketchPlane {
            hintText(model.sketchPlaneQuestion + " · Esc to cancel")
        } else if model.pickingSideDown {
            hintText(model.sideDownPrompt + " · Esc to cancel")
        } else if model.paintBrush != nil {
            hintText(model.paintPrompt + " · Esc when done")
        } else if model.pickingFitSpot {
            hintText(model.fitSpotPrompt + " · Esc to cancel")
        } else if model.makingMove != nil {
            hintText(model.makingMovePrompt + " · Esc to cancel")
        } else if let tool = model.pendingTool, let prompt = model.toolPrompt {
            Text(verbatim: Hint.toolText("\(tool.rawValue): \(prompt) · Esc to cancel"))
        } else if model.holeMoveStart != nil || model.hovered == .moveHandle {
            Text(model.previewInvalid ? "The hole doesn't fit there · let go to keep it where it was"
                                      : "Drag the dot to move the hole · it snaps to the face's centre lines")
                .foregroundStyle(model.previewInvalid ? Color.red : Color.secondary)
        } else if let h = model.dragHandle, model.hovered == nil || model.hovered?.kind == .handle {
            Text(model.previewInvalid ? "That size doesn't fit · the previous one is kept"
                                      : model.selectedHole != nil
                                        ? "Drag the dot to move the hole, or an arrow to change its depth or diameter · Tab moves between the fields"
                                        : model.manipulatedFeature != nil
                                        ? "Drag an arrow, square or ring dot · or type the \(h.label.lowercased()) in the field"
                                        : h.dial != nil && model.selectedIsDraft
                                        ? "Drag the dot round the arc to lean the drafted faces, or click it and type the angle · positive narrows the body away from the face that stays put, negative widens it"
                                        : h.dial != nil && model.selectedIsTwist
                                        ? "Drag the dot round the end of the shape to set how far it has turned by the far end, or click it and type the angle"
                                        : h.dial != nil && model.selectedIsRevolve
                                        ? "Drag the dot round the body to set the angle, or click it and type the angle"
                                        : h.dial != nil
                                        ? "Drag the dot round the arc to taper the sides, or click it and type the angle · negative narrows, positive widens"
                                        : model.selectedIsTwist
                                        ? "Drag the arrow to change the length, or type it in the field next to it · the dot at the far end sets the turn"
                                        : model.showsDial
                                        ? "Drag the arrow to change the \(h.label.lowercased()), or type it in the field next to it · the dot on the arc tapers the sides"
                                        : "Drag the arrow to change the \(h.label.lowercased()), or type it in the field next to it")
                .foregroundStyle(model.previewInvalid ? Color.red : Color.secondary)
        } else if !model.selectedProfiles.isEmpty, model.hovered == nil {
            hintText("Press E to extrude the selected profile\(model.selectedProfiles.count == 1 ? "" : "s"), or pick another tool")
                .foregroundStyle(.secondary)
        } else if let hovered = model.hovered, let title = model.title(of: hovered) {
            Label(title,systemImage: hovered.isEdge ? "line.diagonal" : "square")
                .truncationMode(.middle)
        } else {
            hintText(model.idleHint).foregroundStyle(.secondary)
        }
    }
}

private extension View {
    /// One pill of the bottom line, in the material of the toolbar's groups.
    func statusPill() -> some View {
        font(.callout)
            .padding(.horizontal, DS.Spacing.space5)
            .frame(height: DS.ControlHeight.large)
            .floatingMaterial(in: .capsule)
    }
}

/// The bottom line's reminder that steps don't work; a click opens the first (see StepTrouble.swift).
struct BrokenStepsPill: View {
    let model: DocumentModel

    var body: some View {
        if let words = model.brokenStepsWords {
            Button {
                if let first = model.brokenSteps.first { model.showBrokenStep(first) }
            } label: {
                Label(words, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .lineLimit(1)
            .fixedSize()
            .help("Not working: \(StepTrouble.list(model.brokenSteps.map(model.featureName))). Click to see what is wrong")
            .statusPill()
        }
    }
}

/// How many grams of which filament the part takes: taller than the other pills, with its words in the accent colour, as it is what a
/// design is weighed by. The same glass as theirs and the toolbar's; in light mode an accent too pale to read on it (a yellow one) gives
/// way to the usual text colour.
private struct WeightPill: View {
    let weight: String
    let rest: String
    let sketching: Bool
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let readable = colorScheme == .dark || ContrastColor.prefersWhite(on: Preferences.nsAccent(sketching: sketching))
        let ink = readable ? accent : Color.primary
        HStack(spacing: DS.Spacing.space3) {
            Icon("palette", size: 20)  // the spool of the Colour & Filament button
                .environment(\.toolsOnTint, true)  // all in the words' colour, the wound filament fainter
                .environment(\.toolsInk, ink)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(weight).font(.system(size: 16, weight: .bold))
                Text(rest).font(.system(size: 14, weight: .semibold))
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(ink)
        .padding(.horizontal, DS.Spacing.space6)
        .frame(height: Panel.statusBarHeight)
        .floatingMaterial(in: .capsule)
        .accessibilityElement(children: .combine)
    }
}

#if os(macOS)
/// Whether the part fits the printer's bed and the room it leaves, while the bed is shown.
private struct BedVerdictPill: View {
    let model: DocumentModel
    /// Read so that the words follow the printer chosen, also between two with the same bed.
    @AppStorage(Preferences.printer) private var printerID = Preferences.defaultPrinterID

    var body: some View {
        let _ = printerID
        if let verdict = model.bedVerdict {
            Label(verdict.text, systemImage: verdict.fits ? "checkmark.circle" : "exclamationmark.triangle")
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(verdict.fits ? Color.secondary : Color.red)
                .help(verdict.text)
                .statusPill()
        }
    }
}
#endif

// MARK: - Sidebar

/// The parameters with their header: the Versions menu, and buttons for a folder and a parameter. In Design and in Print.
struct ParametersPanel: View {
    @Bindable var model: DocumentModel

    var body: some View {
        SidebarPanel(title: "Parameters", open: $model.parametersOpen, accessory: {
            HStack(spacing: 2) {
                VersionsMenu(model: model)
                HeaderIconButton(systemImage: "folder.badge.plus", help: "Add a folder") {
                    model.parametersOpen = true
                    model.pendingParameterFolderRename = model.newParameterFolder()
                }
                HeaderIconButton(systemImage: "plus", help: "Add a parameter") {
                    model.parametersOpen = true  // show the new one
                    model.addParameterToName()
                }
            }
        }) {
            ParametersList(model: model)
        }
    }
}

/// The left column: the browser and the parameters, two glass panels that each fold up to their header. The
/// panel that stays open takes the room the other gives up, and the heights animate together.
struct Sidebar: View {
    @Bindable var model: DocumentModel
    /// The share of the room the browser gets while both panels are open; dragging the gap between them changes it.
    @State private var split: CGFloat = 0.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The least a panel can be dragged down to: its header and a few rows.
    static let minimumHeight = SidebarPanel<EmptyView, EmptyView>.headerHeight + 80

    /// A panel's height: the header alone when it is closed, else the share `split` gives it when both are open,
    /// or everything the closed one leaves.
    static func heights(total: CGFloat, browserOpen: Bool, parametersOpen: Bool, split: CGFloat = 0.5) -> (browser: CGFloat, parameters: CGFloat) {
        let head = SidebarPanel<EmptyView, EmptyView>.headerHeight
        let room = max(total - Panel.inset, 2 * head)
        switch (browserOpen, parametersOpen) {
        case (true, true):
            let least = min(minimumHeight, room / 2)
            let browser = min(max(room * split, least), room - least)
            return (browser, room - browser)
        case (true, false): return (room - head, head)
        case (false, true): return (head, room - head)
        case (false, false): return (head, head)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let h = Self.heights(total: geo.size.height, browserOpen: model.browserOpen, parametersOpen: model.parametersOpen, split: split)
            VStack(spacing: 0) {
                SidebarPanel(title: "Browser", open: $model.browserOpen, headerLeading: max(0, PanelTouch.panelToggleRoom - 8), accessory: {
                    HeaderIconButton(systemImage: "folder.badge.plus", help: "Add a folder") {
                        model.browserOpen = true
                        model.pendingFolderRename = model.newFolder()
                    }
                }) {
                    BrowserList(model: model)
                }
                .frame(height: h.browser)
                .tutorialSpot("browser", cornerRadius: DS.Radius.window, outset: 0, filled: false)
                divider(room: max(geo.size.height - Panel.inset, 1), browserHeight: h.browser)
                ParametersPanel(model: model)
                .frame(height: h.parameters)
                .tutorialSpot("parameters", cornerRadius: DS.Radius.window, outset: 0, filled: false)
                Spacer(minLength: 0)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: model.browserOpen)
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: model.parametersOpen)
            // No GlassEffectContainer here: SidebarPanel's glass is a background layer of its own (see there), and a
            // container draws its glass above plain content, which blurred every panel's text away.
        }
        .frame(width: Panel.sidebarWidth)
        .frame(maxHeight: .infinity)
    }

    /// The gap between the panels, which drags to give one panel more room than the other (double-click to even them out).
    private func divider(room: CGFloat, browserHeight: CGFloat) -> some View {
        PanelDivider(split: $split, resizable: model.browserOpen && model.parametersOpen, room: room, firstHeight: browserHeight)
    }
}

/// The gap between two stacked panels, which drags to give the first more or less of the room (double-click to even them out).
struct PanelDivider: View {
    @Binding var split: CGFloat
    let resizable: Bool
    /// The room both panels share, and the first panel's height now.
    let room: CGFloat
    let firstHeight: CGFloat
    /// The first panel's height when the current drag began.
    @State private var dragStart: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .frame(height: Panel.inset)
            .contentShape(Rectangle())
            .platformRowResizePointer(resizable)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    guard resizable else { return }
                    let start = dragStart ?? firstHeight
                    dragStart = start
                    let least = min(Sidebar.minimumHeight, room / 2)  // stay inside the range, so the drag can turn back at once
                    split = min(max(start + drag.translation.height, least), room - least) / room
                }
                .onEnded { _ in dragStart = nil })
            .onTapGesture(count: 2) { if resizable { withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { split = 0.5 } } }
            .accessibilityHidden(true)
    }
}

/// The right column: the inspector and Colour & Filament, two glass panels that each fold up to their header, like the browser and
/// the parameters on the left. In a sketch, or before there is a body to colour, the inspector has the column alone.
struct InspectorColumn: View {
    @Bindable var model: DocumentModel
    @State private var split: CGFloat = 0.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let withAppearance = model.canColour
            // Colour & Filament on top, the Inspector under it; without it the Inspector has the whole column.
            let h = Sidebar.heights(total: geo.size.height, browserOpen: model.showAppearance,
                                    parametersOpen: model.inspectorOpen, split: split)
            VStack(spacing: 0) {
                if withAppearance {
                    SidebarPanel(title: "Colour & Filament", open: $model.showAppearance,
                                 headerTrailing: PanelTouch.panelToggleRoom, accessory: { EmptyView() }) {
                        AppearancePanel(model: model)
                    }
                    .frame(height: h.browser)
                    PanelDivider(split: $split, resizable: model.inspectorOpen && model.showAppearance,
                                 room: max(geo.size.height - Panel.inset, 1), firstHeight: h.browser)
                }
                SidebarPanel(title: "Inspector", open: withAppearance ? $model.inspectorOpen : .constant(true),
                             headerTrailing: withAppearance ? 0 : PanelTouch.panelToggleRoom, accessory: { EmptyView() }) {
                    InspectorView(model: model)
                }
                .frame(height: withAppearance ? h.parameters : max(geo.size.height - Panel.inset, 0))
                .tutorialSpot("inspector", cornerRadius: DS.Radius.window, outset: 0, filled: false)
                Spacer(minLength: 0)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: model.inspectorOpen)
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: model.showAppearance)
            // No GlassEffectContainer: see Sidebar.
        }
        .frame(width: Panel.inspectorWidth)
        .frame(maxHeight: .infinity)
    }
}

/// A floating glass panel with a header that folds its content away.
struct SidebarPanel<Accessory: View, Content: View>: View {
    static var headerHeight: CGFloat { PanelTouch.headerHeight }
    let title: String
    @Binding var open: Bool
    /// Room kept at the title's leading side (the panel's show/hide button sits there on iPad).
    var headerLeading: CGFloat = 0
    /// Room kept at the header's trailing side (the inspector's show/hide button floats there on iPad).
    var headerTrailing: CGFloat = 0
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.window, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: PanelTouch.buttonSpacing) {
                Button { open.toggle() } label: {
                    HStack(spacing: DS.Spacing.space1) {
                        Text(title)
                            .font(.headline.weight(.semibold))  // as the group titles in Settings ▸ Shortcuts
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(open ? "expanded" : "collapsed")
                accessory()
                HeaderIconButton(systemImage: "chevron.down", rotation: open ? 0 : -90,
                                 help: open ? "Hide the \(title.lowercased())" : "Show the \(title.lowercased())") {
                    open.toggle()
                }
            }
            .padding(.leading, PanelTouch.contentLeading + headerLeading)
            .padding(.trailing, PanelTouch.panelTrailing + headerTrailing)
            .frame(height: Self.headerHeight)
            content()
                .scrollContentBackground(.hidden)
                // Folded, it may shrink to nothing: a button or a message in it keeps its height, and would hold the panel open, empty.
                .frame(minHeight: open ? nil : 0, maxHeight: .infinity, alignment: .top)
                .opacity(open ? 1 : 0)
                .allowsHitTesting(open)
                // Out of the Tab loop too, so the keyboard can't land in a folded panel.
                .disabled(!open)
                .accessibilityHidden(!open)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(shape)
        // The glass is a layer of its own behind the content: on the content itself it went with a row that was lifted
        // for its long-press menu, leaving the panel without a background while the menu was open.
        .background { Color.clear.panelMaterial(in: shape) }
    }
}

/// The parameters: a name and a value each, with the name editable in place.
struct ParametersList: View {
    @Bindable var model: DocumentModel
    /// The parameter whose name is being edited in place.
    @State private var renaming: String?
    @State private var selection: String?
    /// The parameter whose value field has the keyboard.
    @State private var focused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The folder being named in place, and the folders the user has closed.
    @State private var renamingFolder: String?
    @State private var closedFolders: Set<String> = []
    private static let folderTag = "folder:"
    /// What is typed in the search field; while it holds a word, the list is the matching parameters, without folders.
    @State private var query = ""

    /// The parameters a search finds: every word typed is in the name, the formula or the note, whatever the case.
    nonisolated static func matching(_ parameters: [Parameter], query: String) -> [Parameter] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return parameters }
        return parameters.filter { p in
            let text = "\(p.name) \(p.expression) \(p.comment)"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    private var searchField: some View {
        HStack(spacing: DS.Spacing.space3) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 12))
            TextField("Search parameters", text: $query)
                .textFieldStyle(.plain)
                .onExitCommand { query = "" }
                .accessibilityLabel("Search parameters")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .help("Clear the search")
                    .accessibilityLabel("Clear the search")
            }
        }
        .padding(.horizontal, DS.Spacing.space4)
        .frame(height: 28)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: DS.Radius.menuItem))
        .padding(.horizontal, DS.Spacing.space4)
        .padding(.bottom, DS.Spacing.space2)
    }

    private func folderID(_ tag: String) -> String? {
        tag.hasPrefix(Self.folderTag) ? String(tag.dropFirst(Self.folderTag.count)) : nil
    }

    /// `lit`: the parameters that shape what is picked.
    private func row(_ p: Parameter, _ lit: Set<String>) -> some View {
        ParameterRow(model: model, parameter: p, selected: false,
                         active: focused == p.name || renaming == p.name, renaming: renamingBinding(p.name),
                         valueFocused: focusBinding(p.name), tabbed: { moveFocus(from: p.name, backwards: $0) },
                         named: { name in DispatchQueue.main.async { focused = name } })  // once the renamed row is there
                // The ring stays well inside the row: the list clips its rows (a ring on the edge lost its corners), so the row has room
                // all round (padding) and the ring is drawn a little way in from the edge of that room (negative outset).
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .tutorialSpot("parameter-\(p.name)", cornerRadius: DS.Radius.lg, outset: -3)
                .environment(\.backgroundProminence, .standard)  // no accent row, so no white-on-accent text
                // A parameter row is not a selectable row: a click goes straight to the field, like any plain input, and
                // the list has no selection of its own to take the first click with.
                .selectionDisabled()
                .contextMenu {
                    Button("Rename") { renaming = p.name }
                    Toggle("Still to Measure", isOn: Binding(get: { p.toMeasure }, set: { model.setToMeasure(p.name, $0) }))
                    moveMenu([p.name])
                    Divider()
                    Button("Delete", role: .destructive) { model.askThenRemoveParameter(p.name) }
                }
                .listRowBackground(SelectedRowBackground(on: false, highlighted: lit.contains(p.name)))
    }

    var body: some View {
        let lit = model.pickedParameters
        VStack(spacing: 0) {
            if !model.document.parameters.isEmpty { searchField }
            ScrollViewReader { proxy in
                list(lit)
                    .onChange(of: lit) {
                        // Below the fold it would light up unseen. Not while one is being typed in: its row would move away.
                        guard focused == nil, renaming == nil, let first = model.document.parameters.first(where: { lit.contains($0.name) }) else { return }
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { proxy.scrollTo(first.id) }
                    }
            }
        }
        .onChange(of: focused ?? renaming) { model.focusedParameter = focused ?? renaming }
        .onDisappear { model.focusedParameter = nil }
    }

    private func list(_ lit: Set<String>) -> some View {
        List(selection: $selection) {
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                ForEach(model.document.parameterSubfolders(of: nil)) { folder in
                    ParameterFolderNode(model: model, folder: folder, closed: $closedFolders, renaming: $renamingFolder,
                                        selected: selection, lit: lit, row: { row($0, lit) }, drop: drop)
                }
                ForEach(model.document.parameters.filter { model.document.parameterFolder(of: $0.name) == nil }) { p in
                    row(p, lit).panelRowInsets()
                }
            } else {
                let found = Self.matching(model.document.parameters, query: query)
                ForEach(found) { p in row(p, lit).panelRowInsets() }
                if found.isEmpty {
                    Text("No parameter matches “\(query)”")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .listRowBackground(Color.clear)
                        .selectionDisabled()
                }
            }
        }
        .listStyle(.sidebar)
        .panelListTop()
        .browserDropDestination { drop($0, nil) }
        .background(NoSelectionHighlight())
        .background(OutsideClickMonitor {
            // A click anywhere else (the 3D view, a body in the browser) lets go of the row and its field.
            #if os(macOS)
            if focused != nil { NSApp.keyWindow?.makeFirstResponder(nil) }
            #endif
            focused = nil
            selection = nil
        })
        .onChange(of: model.pendingParameterFolderRename) {
            if let id = model.pendingParameterFolderRename { renamingFolder = id; model.pendingParameterFolderRename = nil }
        }
        .onChange(of: model.pendingParameterRename, initial: true) {  // initial: + also opens a closed panel
            guard let name = model.pendingParameterRename else { return }
            query = ""  // a search would hide it
            renaming = name
            model.pendingParameterRename = nil
        }
        .contextMenu(forSelectionType: String.self) { tags in
            if tags.isEmpty {
                Button("New Folder") { makeFolder() }
            } else if tags.count == 1, let tag = tags.first, let fid = folderID(tag), model.document.parameterFolder(fid) != nil {
                Button("New Folder Inside") { makeFolder(in: fid) }
                Button("Rename Folder") { renamingFolder = fid }
                if let f = model.document.parameterFolder(fid), f.parent != nil {
                    Button("Out of the Folder") { model.move(parameterFolder: fid, into: model.document.parameterFolder(f.parent ?? "")?.parent) }
                }
                Divider()
                Button("Delete Folder", role: .destructive) { model.deleteParameterFolder(fid) }
            }
        }
    }

    /// Parameters (or one folder) dropped on a folder; nil is the list itself, which takes them out of any folder.
    private func drop(_ drops: [BrowserDrag], _ folder: String?) -> Bool {
        var moved = false
        let known = Set(model.document.parameters.map(\.name))
        for d in drops {
            if let f = d.folder {
                if model.document.parameterFolder(f) != nil, f != folder { model.move(parameterFolder: f, into: folder); moved = true }
            } else {
                let names = d.items.filter(known.contains)
                if !names.isEmpty { model.move(parameters: names, toFolder: folder); moved = true }
            }
        }
        return moved
    }

    private func makeFolder(in parent: String? = nil, holding names: [String] = []) {
        let id = model.newParameterFolder(in: parent, holding: names)
        if let parent { closedFolders.remove(parent) }
        renamingFolder = id
    }

    private func folderList(under parent: String? = nil, depth: Int = 0) -> [(folder: BrowserFolder, depth: Int)] {
        model.document.parameterSubfolders(of: parent).flatMap { [($0, depth)] + folderList(under: $0.id, depth: depth + 1) }
    }

    @ViewBuilder private func moveMenu(_ names: [String]) -> some View {
        Menu("Move to Folder") {
            ForEach(folderList(), id: \.folder.id) { entry in
                Button(String(repeating: "    ", count: entry.depth) + entry.folder.name) {
                    model.move(parameters: names, toFolder: entry.folder.id)
                }
                .disabled(names.allSatisfy { model.document.parameterFolder(of: $0) == entry.folder.id })
            }
            if !model.document.parameterFolders.isEmpty { Divider() }
            Button("New Folder") { makeFolder(holding: names) }
            if names.contains(where: { model.document.parameterFolder(of: $0) != nil }) {
                Button("Out of the Folder") { model.move(parameters: names, toFolder: nil) }
            }
        }
    }

    private func renamingBinding(_ name: String) -> Binding<Bool> {
        Binding(get: { renaming == name }, set: { if !$0, renaming == name { renaming = nil } else if $0 { renaming = name } })
    }

    private func focusBinding(_ name: String) -> Binding<Bool> {
        Binding(get: { focused == name },
                set: { if $0 { focused = name } else if focused == name { focused = nil } })  // the list's selection is left alone: changing it re-rendered the row and lost the click
    }

    /// Tab goes to the next parameter's value, Shift-Tab to the previous one; past either end it wraps around.
    private func moveFocus(from name: String, backwards: Bool) {
        let names = model.document.parameters.map(\.name)
        guard let i = names.firstIndex(of: name), names.count > 1 else { return }
        focused = names[(i + (backwards ? names.count - 1 : 1)) % names.count]
    }
}

/// A folder in the Parameters list, with the folders and parameters inside it.
struct ParameterFolderNode<Row: View>: View {
    let model: DocumentModel
    let folder: BrowserFolder
    @Binding var closed: Set<String>
    @Binding var renaming: String?
    let selected: String?
    /// The parameters that shape what is picked: a closed folder lights up for the ones inside it.
    let lit: Set<String>
    let row: (Parameter) -> Row
    let drop: ([BrowserDrag], String?) -> Bool

    private var expanded: Binding<Bool> {
        Binding(get: { !closed.contains(folder.id) },
                set: { if $0 { closed.remove(folder.id) } else { closed.insert(folder.id) } })
    }

    var body: some View {
        DisclosureGroup(isExpanded: expanded) {
            ForEach(model.document.parameterSubfolders(of: folder.id)) { child in
                ParameterFolderNode(model: model, folder: child, closed: $closed, renaming: $renaming,
                                    selected: selected, lit: lit, row: row, drop: drop)
            }
            ForEach(model.document.parameters.filter { model.document.parameterFolder(of: $0.name) == folder.id }) { row($0) }
        } label: {
            HStack(spacing: PanelTouch.rowIconGap) {
                Image(systemName: "folder").frame(minWidth: 18)
                if renaming == folder.id {
                    InlineNameField(name: folder.name,
                                    commit: { model.renameParameterFolder(folder.id, to: $0); renaming = nil },
                                    cancel: { renaming = nil })
                } else {
                    Text(folder.name)
                }
                Spacer(minLength: 0)
            }
            .draggable(BrowserDrag(folder: folder.id))
            .browserDropDestination { drop($0, folder.id) }
            .listRowBackground(SelectedRowBackground(on: false, highlighted: closed.contains(folder.id)
                && !lit.isDisjoint(with: model.document.parameterNames(inTree: folder.id))))
        }
        .panelRowInsets()
        .tag("folder:" + folder.id)
    }
}

#if os(macOS)
/// Calls `onOutsideClick` when the mouse goes down in the window outside this view's frame.
struct OutsideClickMonitor: NSViewRepresentable {
    let onOutsideClick: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.onOutsideClick = onOutsideClick }

    final class MonitorView: NSView {
        var onOutsideClick: () -> Void = {}
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    if let self, let window = self.window, event.window === window,
                       !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                        self.onOutsideClick()
                    }
                }
                return event
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil, let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }
    }
}
#else
/// No outside-click listening on the iPad: the field gives up focus through its own keyboard handling.
struct OutsideClickMonitor: View {
    let onOutsideClick: () -> Void
    var body: some View { Color.clear.allowsHitTesting(false) }
}
#endif

/// What is dragged between rows of the browser: ids of bodies, or one folder.
struct BrowserDrag: Codable, Transferable {
    var items: [FeatureID] = []
    var folder: String?

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .dimensionsBrowserItem)
    }
}

extension UTType {
    static let dimensionsBrowserItem = UTType(exportedAs: "io.github.pneumothorax6125.dimensions.browser-item")
}

/// The browser's list: bodies, sketches, planes and canvases, in groups by kind and in folders of the user's own.
struct BrowserList: View {
    @Bindable var model: DocumentModel
    @State private var bodiesOpen = true
    @State private var sketchesOpen = true
    @State private var planesOpen = true
    @State private var imagesOpen = true
    /// Folders the user has closed (new ones start open).
    @State private var closedFolders: Set<String> = []
    /// The body, sketch or folder whose name is being edited in place.
    @State private var renaming: FeatureID?
    /// The folder selected in the list (the model has no such selection).
    @State private var selectedFolder: String?

    /// Body rows are tagged apart from features ("body:<id>"): a click selects the body, not the
    /// feature that made it (that one opens on double-click). Folder rows are "folder:<id>".
    private static let bodyTag = "body:"
    private static let folderTag = "folder:"
    private var listSelection: Binding<Set<FeatureID>> {
        Binding(get: { currentTags },
                set: { tags in
                    let current = currentTags
                    let added = tags.subtracting(current)
                    #if os(iOS)
                    // A tap only ever picks: the list may report a tap on the picked row as taking it away again, which would
                    // undo the selection (taking a selection away is done by tapping the empty view).
                    if added.isEmpty { return }
                    #endif
                    // Bodies can be selected together (⌘- or ⇧-click); anything else is selected alone, and the
                    // latest click decides which of the two it is.
                    if let tag = added.first(where: { !$0.hasPrefix(Self.bodyTag) }) {
                        if let fid = folderID(tag) {
                            selectedFolder = fid
                            model.clearSelection()
                            model.selectedFeature = nil
                        } else {
                            selectedFolder = nil
                            if model.selectedBodies.isEmpty == false { model.clearSelection() }
                            model.dismissedSketchBar = nil
                            #if os(iOS)
                            model.editFeature(featureID(tag))  // a tap is the only action there is: it opens the feature
                            #else
                            model.selectedFeature = tag
                            #endif
                        }
                        return
                    }
                    selectedFolder = nil
                    let bodies = model.bodies.map(\.id).filter { tags.contains(Self.bodyTag + $0) }
                    if bodies.isEmpty {
                        if model.pendingTool == nil, !model.selectedBodies.isEmpty { model.clearSelection() }
                        model.selectedFeature = nil
                    } else {
                        model.selectBodies(bodies, replacing: model.selectedBodies)
                    }
                })
    }
    /// The tags of the selected rows: the bodies selected whole, else the folder or feature selected.
    private var currentTags: Set<FeatureID> {
        let bodies = model.selectedBodies
        if !bodies.isEmpty { return Set(bodies.map { Self.bodyTag + $0 }) }
        if let f = selectedFolder, model.selectedFeature == nil { return [Self.folderTag + f] }
        return model.selectedFeature.map { [$0] } ?? []
    }
    private func featureID(_ tag: FeatureID) -> FeatureID {
        tag.hasPrefix(Self.bodyTag) ? String(tag.dropFirst(Self.bodyTag.count)) : tag
    }
    private func folderID(_ tag: FeatureID) -> String? {
        tag.hasPrefix(Self.folderTag) ? String(tag.dropFirst(Self.folderTag.count)) : nil
    }

    /// Bodies not in a folder of the user's: what the Bodies group lists directly.
    private var looseBodies: [FeatureID] {
        model.document.ordered(model.bodies.map(\.id)).filter { model.document.folder(of: $0) == nil }
    }

    var body: some View {
        ScrollViewReader { proxy in
        List(selection: listSelection) {
            DisclosureGroup(isExpanded: $bodiesOpen) {
                ForEach(model.document.subfolders(of: nil)) { folder in
                    BrowserFolderNode(model: model, folder: folder, closed: $closedFolders, renaming: $renaming,
                                      row: { row($0) }, menu: { menu(for: [$0]) }, drop: drop,
                                      itemIDs: model.document.ordered(model.bodies.map(\.id)),
                                      selection: currentTags)
                }
                ForEach(looseBodies, id: \.self) { row($0) }
            } label: {
                FolderRow(title: "Bodies", ids: model.bodies.map(\.id), model: model, lockable: true)
                    .browserDropDestination { drop($0, into: nil) }
            }
            .plainGroupRow()
            DisclosureGroup(isExpanded: $sketchesOpen) {
                ForEach(model.document.ordered(model.sketches.map(\.id)), id: \.self) { row($0) }
            } label: {
                FolderRow(title: "Sketches", ids: model.sketches.map(\.id), model: model, lockable: true)
            }
            .plainGroupRow()
            if !model.planeFeatures.isEmpty {
                DisclosureGroup(isExpanded: $planesOpen) {
                    ForEach(model.document.ordered(model.planeFeatures.map(\.id)), id: \.self) { row($0) }
                } label: {
                    FolderRow(title: "Planes", ids: model.planeFeatures.map(\.id), model: model)
                }
                .plainGroupRow()
            }
            if !model.imageFeatures.isEmpty {
                DisclosureGroup(isExpanded: $imagesOpen) {
                    ForEach(model.document.ordered(model.imageFeatures.map(\.id)), id: \.self) { row($0) }
                } label: {
                    FolderRow(title: "Canvases", ids: model.imageFeatures.map(\.id), model: model)
                }
                .plainGroupRow()
            }
        }
        .listStyle(.sidebar)
        .panelListTop()
        .onChange(of: model.pendingFolderRename) {
            if let id = model.pendingFolderRename { renaming = id; model.pendingFolderRename = nil }
        }
        #if os(iOS)
        // The menu belongs to each row (see `row`): one on the whole list lifts the entire panel when it opens.
        // A body or sketch picked in the viewport may be listed below the fold: bring its row into view.
        .onChange(of: model.browserHighlights) {
            if let id = model.document.features.map(\.id).first(where: model.browserHighlights.contains) {
                withAnimation { proxy.scrollTo(id) }
            }
        }
        #else
        .contextMenu(forSelectionType: FeatureID.self) { ids in
            menu(for: ids)
        } primaryAction: { ids in
            // Double-click to edit: a sketch opens in sketch mode, other features (and the one that
            // made a body) show their handle. A folder opens or closes.
            guard ids.count == 1, let id = ids.first else { return }
            if let f = folderID(id) {
                if closedFolders.remove(f) == nil { closedFolders.insert(f) }
            } else {
                model.editFeature(featureID(id))
            }
        }
        #endif
        }
    }

    /// The row of a body, sketch, plane or canvas, wherever it is listed.
    @ViewBuilder private func row(_ id: FeatureID) -> some View {
        #if os(iOS)
        rowContent(id).contextMenu { menu(for: [model.bodies.contains { $0.id == id } ? Self.bodyTag + id : id]) }
        #else
        rowContent(id)
        #endif
    }

    @ViewBuilder private func rowContent(_ id: FeatureID) -> some View {
        if let b = model.bodies.first(where: { $0.id == id }) {
            BrowserRow(name: b.name, hidden: model.isHidden(b.id), selected: currentTags.contains(Self.bodyTag + b.id),
                       toggle: { model.setHidden([b.id], !model.isHidden(b.id)) },
                       reference: model.isReference(b.id) && !model.document.isBoltPart(b.id),
                       locked: model.isLocked(b.id), toggleLock: { model.setLocked([b.id], !model.isLocked(b.id)) },
                       renaming: renamingBinding(b.id), rename: { model.renameBody(b.id, to: $0) }) {
                Image(systemName: "cylinder")
            }
            .tag(Self.bodyTag + b.id)
            .listRowBackground(SelectedRowBackground(on: currentTags.contains(Self.bodyTag + b.id), highlighted: model.browserHighlights.contains(b.id)))
            .draggable(BrowserDrag(items: [b.id]))
            .browserDropDestination { drops in reorder(drops, onto: b.id) }
        } else if let f = model.document.features.first(where: { $0.id == id }) {
            switch f.kind {
            case .sketch:
                BrowserRow(name: f.name, hidden: model.isHidden(f.id), selected: currentTags.contains(f.id),
                           toggle: { model.setHidden([f.id], !model.isHidden(f.id)) },
                           locked: model.isLocked(f.id), toggleLock: { model.setLocked([f.id], !model.isLocked(f.id)) },
                           renaming: renamingBinding(f.id), rename: { model.renameFeature(f.id, to: $0) }) {
                    SketchIcon(editing: model.sketchSession?.featureID == f.id,
                               locked: model.result?.sketches[f.id]?.solve.degreesOfFreedom == 0,
                               failed: model.result?.errors[f.id] != nil)
                }
                .tag(f.id)
                .listRowBackground(SelectedRowBackground(on: currentTags.contains(f.id), highlighted: model.browserHighlights.contains(f.id)))
                .draggable(BrowserDrag(items: [f.id]))
                .browserDropDestination { drops in reorder(drops, onto: f.id) }
            case .plane:
                BrowserRow(name: f.name, hidden: model.isHidden(f.id), selected: currentTags.contains(f.id),
                           toggle: { model.setHidden([f.id], !model.isHidden(f.id)) },
                           renaming: renamingBinding(f.id), rename: { model.renameFeature(f.id, to: $0) }) {
                    Icon("plane", size: 14)
                }
                .tag(f.id)
                .listRowBackground(SelectedRowBackground(on: currentTags.contains(f.id)))
                .draggable(BrowserDrag(items: [f.id]))
                .browserDropDestination { drops in reorder(drops, onto: f.id) }
            case .image:
                BrowserRow(name: f.name, hidden: model.isHidden(f.id), selected: currentTags.contains(f.id),
                           toggle: { model.setHidden([f.id], !model.isHidden(f.id)) },
                           renaming: renamingBinding(f.id), rename: { model.renameFeature(f.id, to: $0) }) {
                    Icon("image", size: 14)
                }
                .tag(f.id)
                .listRowBackground(SelectedRowBackground(on: currentTags.contains(f.id)))
                .draggable(BrowserDrag(items: [f.id]))
                .browserDropDestination { drops in reorder(drops, onto: f.id) }
            default:
                EmptyView()
            }
        }
    }

    /// Items or a folder dropped on a folder (nil: on a group at the top, which takes them out of any folder).
    private func drop(_ drops: [BrowserDrag], into folder: String?) -> Bool {
        var moved = false
        for d in drops {
            if let f = d.folder {
                if model.document.folder(f) != nil, f != folder { model.move(folder: f, into: folder); moved = true }
            } else {
                let bodies = d.items.filter { id in model.bodies.contains { $0.id == id } }
                if !bodies.isEmpty { model.move(items: bodies, toFolder: folder); moved = true }
            }
        }
        return moved
    }

    /// Bodies, sketches, planes or canvases dropped on another of their kind take its place in the list.
    private func reorder(_ drops: [BrowserDrag], onto target: FeatureID) -> Bool {
        let moved = drops.filter { $0.folder == nil }.flatMap(\.items)
        guard !moved.isEmpty else { return false }
        model.reorder(moved, onto: target)
        return true
    }

    /// Whether a row is being renamed; ending the edit clears it.
    private func renamingBinding(_ id: FeatureID) -> Binding<Bool> {
        Binding(get: { renaming == id }, set: { if !$0, renaming == id { renaming = nil } })
    }

    private func isSketch(_ id: FeatureID) -> Bool {
        if case .sketch? = model.document.features.first(where: { $0.id == id })?.kind { return true }
        return false
    }

    /// Makes a folder and starts naming it.
    private func makeFolder(in parent: String? = nil, holding items: [FeatureID] = []) {
        let id = model.newFolder(in: parent, holding: items)
        if let parent { closedFolders.remove(parent) }
        bodiesOpen = true
        renaming = id
    }

    /// "Move to Folder": every folder, indented by how deep it is, a new one, and out of the folder it is in.
    @ViewBuilder private func moveMenu(_ ids: [FeatureID]) -> some View {
        Menu("Move to Folder") {
            ForEach(folderList(), id: \.folder.id) { entry in
                Button(String(repeating: "    ", count: entry.depth) + entry.folder.name) {
                    model.move(items: ids, toFolder: entry.folder.id)
                }
                .disabled(ids.allSatisfy { model.document.folder(of: $0) == entry.folder.id })
            }
            if !model.document.folders.isEmpty { Divider() }
            Button("New Folder") { makeFolder(holding: ids) }
            if ids.contains(where: { model.document.folder(of: $0) != nil }) {
                Button("Out of the Folder") { model.move(items: ids, toFolder: nil) }
            }
        }
    }

    /// Folders in the order the browser shows them, with how deep each is.
    private func folderList(under parent: String? = nil, depth: Int = 0) -> [(folder: BrowserFolder, depth: Int)] {
        model.document.subfolders(of: parent).flatMap { [($0, depth)] + folderList(under: $0.id, depth: depth + 1) }
    }

    @ViewBuilder private func folderMenu(_ f: BrowserFolder) -> some View {
        let inside = model.items(inFolder: f.id)
        let allHidden = !inside.isEmpty && inside.allSatisfy { model.isHidden($0) }
        Button("New Folder Inside") { makeFolder(in: f.id) }
        Button("Rename Folder") { renaming = f.id }
        if !inside.isEmpty {
            Button(allHidden ? "Show All" : "Hide All") { model.setHidden(inside, !allHidden) }
        }
        Menu("Export Folder") {
            Button("STL…") { model.export(folder: f.id, format: .stl) }
            Button("3MF…") { model.export(folder: f.id, format: .threeMF) }
            Button("STEP…") { model.export(folder: f.id, format: .step) }
        }
        .disabled(model.bodies(inFolder: f.id).isEmpty)
        if f.parent != nil {
            Button("Out of the Folder") { model.move(folder: f.id, into: model.document.folder(f.parent ?? "")?.parent) }
        }
        Divider()
        Button("Delete Folder", role: .destructive) { model.deleteFolder(f.id) }
    }

    @ViewBuilder private func menu(for tags: Set<FeatureID>) -> some View {
        if tags.isEmpty {  // the Bodies group and the empty space: where folders are made
            Button("New Folder") { makeFolder() }
        } else if tags.count == 1, let tag = tags.first, let fid = folderID(tag), let folder = model.document.folder(fid) {
            folderMenu(folder)
        } else {
            itemMenu(for: tags)
        }
    }

    @ViewBuilder private func bodyButtons(_ id: FeatureID) -> some View {
        Button(model.isHidden(id) ? "Show Body" : "Hide Body") { model.setHidden([id], !model.isHidden(id)) }
        Button(model.isLocked(id) ? "Unlock Body" : "Lock Body") { model.setLocked([id], !model.isLocked(id)) }
        Button("Move or Rotate Body") { model.move(bodies: [id]) }.disabled(model.isLocked(id))
        Button("Scale Body") { model.scale(bodies: [id]) }.disabled(model.isLocked(id))
        Button("Rename Body") { renaming = id }
        Button(DesignTool.separateTitle) { model.splitIntoParts(bodies: [id]) }.disabled(model.isLocked(id) || !model.hasLooseParts(id))
        Button("Colour & Filament…") { model.openAppearance(for: id) }
        Toggle("For Reference Only", isOn: Binding(get: { model.isReference(id) }, set: { model.setReference([id], $0) }))
            .disabled(model.document.isBoltPart(id))
            .help(DocumentModel.referenceHelp(bolt: model.document.isBoltPart(id)))
        moveMenu([id])
        Menu("Export Body") {
            Button("STL…") { model.export(bodies: [id], format: .stl) }
            Button("3MF…") { model.export(bodies: [id], format: .threeMF) }
            Button("STEP…") { model.export(bodies: [id], format: .step) }
        }
    }

    @ViewBuilder private func itemMenu(for tags: Set<FeatureID>) -> some View {
        let ids = Set(tags.map(featureID))
        if ids.count == 1, let id = ids.first, let f = model.document.features.first(where: { $0.id == id }) {
            if isSketch(id) {
                Button(model.sketchSession?.featureID == id ? "Finish Sketch" : "Edit Sketch") {
                    if model.sketchSession?.featureID == id { model.finishSketch() } else { model.editSketch(id) }
                }
                Button(model.isHidden(id) ? "Show Sketch" : "Hide Sketch") { model.setHidden([id], !model.isHidden(id)) }
                Button("Project Sketch…") { model.projectSketch(id) }
                Button("Export as DXF…") { model.exportDXF(sketch: id) }
                Button(model.isLocked(id) ? "Unlock Sketch" : "Lock Sketch") { model.setLocked([id], !model.isLocked(id)) }
                Button(DocumentModel.otherFaceTitle) { model.putOnAnotherFace(id) }.disabled(!model.canPutOnAnotherFace(id))
                Button("Move or Rotate Sketch") { model.move(sketches: [id]) }.disabled(model.isLocked(id))
                Button("Scale Sketch") { model.scale(sketches: [id]) }.disabled(model.isLocked(id))
                Button("Rename Sketch") { renaming = id }
            } else if case .plane = f.kind {
                Button("New Sketch on Plane") { model.beginSketch(on: .plane(id)) }
                Button(model.isHidden(id) ? "Show Plane" : "Hide Plane") { model.setHidden([id], !model.isHidden(id)) }
                Button("Rename Plane") { renaming = id }
            } else if case .image = f.kind {
                Button("Replace Image…") { model.replaceImage(id) }
                Button(model.isHidden(id) ? "Show Canvas" : "Hide Canvas") { model.setHidden([id], !model.isHidden(id)) }
                Button("Rename Canvas") { renaming = id }
            } else if model.bodies.contains(where: { $0.id == id }) {
                bodyButtons(id)
            }
            if model.canRepeat(id) {
                Button("Repeat in a Circle…") { model.repeatFeature(id, .circular) }
                Button("Repeat in a Row…") { model.repeatFeature(id, .linear) }
            }
            Divider()
            Button(f.suppressed ? "Turn On" : "Turn Off") {  // as the timeline and the Inspector say it
                model.updateFeature(id, f.suppressed ? "Turn On" : "Turn Off") { $0.suppressed.toggle() }
            }
            .disabled(model.isLocked(id))
            Button("Delete \(f.name)", role: .destructive) { model.askThenDeleteFeature(id) }
                .disabled(model.isLocked(id))
        } else if ids.count == 1, let id = ids.first, model.bodies.contains(where: { $0.id == id }) {
            // A body no feature of the same id made (a piece of a split): the same body menu.
            bodyButtons(id)
        } else if ids.count > 1, ids.allSatisfy({ id in model.bodies.contains { $0.id == id } }) {
            // Several bodies: what works on them together.
            let list = model.bodies.map(\.id).filter(ids.contains)
            let free = list.filter { !model.isLocked($0) }
            Button("Move or Rotate Bodies") { model.move(bodies: free) }.disabled(free.isEmpty)
            Button("Scale Bodies") { model.scale(bodies: free) }.disabled(free.isEmpty)
            Button("Colour & Filament…") { model.openAppearance(for: free) }.disabled(free.isEmpty)
            Button(DesignTool.separateTitle) { model.splitIntoParts(bodies: free) }.disabled(!free.contains(where: model.hasLooseParts))
            Divider()
            Button("Hide Bodies") { model.setHidden(list, true) }
            Button("Show Bodies") { model.setHidden(list, false) }
            Button("Lock Bodies") { model.setLocked(list, true) }
            Button("Unlock Bodies") { model.setLocked(list, false) }
            Toggle("For Reference Only", isOn: Binding(get: { list.allSatisfy(model.isReference) }, set: { model.setReference(list, $0) }))
                .disabled(list.allSatisfy(model.document.isBoltPart))
                .help(DocumentModel.referenceHelp(bolt: list.allSatisfy(model.document.isBoltPart)))
            moveMenu(list)
            Menu("Export Bodies") {
                Button("STL…") { model.export(bodies: list, format: .stl) }
                Button("3MF…") { model.export(bodies: list, format: .threeMF) }
                Button("STEP…") { model.export(bodies: list, format: .step) }
            }
        } else if !ids.isEmpty {
            Button("Hide") { model.setHidden(Array(ids), true) }
            Button("Show") { model.setHidden(Array(ids), false) }
            Button("Lock") { model.setLocked(Array(ids), true) }
            Button("Unlock") { model.setLocked(Array(ids), false) }
        }
    }
}

/// A folder of the user's in the browser, with the folders and items inside it.
struct BrowserFolderNode<Row: View, RowMenu: View>: View {
    let model: DocumentModel
    let folder: BrowserFolder
    @Binding var closed: Set<String>
    @Binding var renaming: FeatureID?
    let row: (FeatureID) -> Row
    /// The folder's long-press menu (iOS: each row has its own, the list has none).
    let menu: (String) -> RowMenu
    let drop: ([BrowserDrag], String?) -> Bool
    /// Every item the browser lists, in its order (a folder's items follow it).
    let itemIDs: [FeatureID]
    /// The tags of the selected browser rows, which may include this folder's.
    let selection: Set<FeatureID>

    private var expanded: Binding<Bool> {
        Binding(get: { !closed.contains(folder.id) },
                set: { if $0 { closed.remove(folder.id) } else { closed.insert(folder.id) } })
    }

    var body: some View {
        DisclosureGroup(isExpanded: expanded) {
            ForEach(model.document.subfolders(of: folder.id)) { child in
                BrowserFolderNode(model: model, folder: child, closed: $closed, renaming: $renaming,
                                  row: row, menu: menu, drop: drop, itemIDs: itemIDs, selection: selection)
            }
            ForEach(itemIDs.filter { model.document.folder(of: $0) == folder.id }, id: \.self) { row($0) }
        } label: {
            let inside = model.items(inFolder: folder.id)
            let allHidden = !inside.isEmpty && inside.allSatisfy { model.isHidden($0) }
            HStack(spacing: PanelTouch.rowIconGap) {
                Image(systemName: "folder").frame(minWidth: 18)
                if renaming == folder.id {
                    InlineNameField(name: folder.name,
                                    commit: { model.renameFolder(folder.id, to: $0); renaming = nil },
                                    cancel: { renaming = nil })
                } else {
                    Text(folder.name)
                }
                Spacer(minLength: DS.Spacing.labelGap)
                let lockable = inside.filter(model.isLockable)
                let allLocked = !lockable.isEmpty && lockable.allSatisfy { model.isLocked($0) }
                RowEndButtons(locked: allLocked, lockEnabled: !lockable.isEmpty,
                              toggleLock: { model.setLocked(lockable, !allLocked) },
                              hidden: allHidden, eyeEnabled: !inside.isEmpty,
                              toggleHidden: { model.setHidden(inside, !allHidden) })
            }
            .rowInk(hidden: allHidden, selected: selection.contains("folder:" + folder.id))
            .draggable(BrowserDrag(folder: folder.id))
            .browserDropDestination { drop($0, folder.id) }
            #if os(iOS)
            .contextMenu { menu("folder:" + folder.id) }
            #endif
        }
        .tag("folder:" + folder.id)
        .listRowBackground(SelectedRowBackground(on: selection.contains("folder:" + folder.id)))
    }
}

/// A button of the toolbar's pills: its symbol in the contrast `ink` on the tinted sketch band, or in the primary colour, lit
/// softly under the pointer.
struct PanelToggle: View {
    let title: String
    let systemImage: String
    let ink: Color?
    let help: String
    let action: () -> Void
    @State var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let colour = ink ?? Color.primary
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(colour)
                .frame(width: DS.Chrome.item, height: DS.Chrome.item)
                .background(colour.opacity(hovering && isEnabled ? (ink == nil ? DS.opacityHover : 0.14) : 0), in: Circle())  // the group's pill is the fill
                .frame(width: 34)  // what can be clicked: a little wider than what lights up
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : DS.opacityDisabled)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(title)
    }
}

/// A small icon button in a sidebar section header (add, expand/collapse), with a hover highlight. Drawn here rather than the system's
/// accessory-bar style: that one adds padding of its own, which moved the buttons out of the columns the rows' eye and padlock share
/// with them (GridLayoutTests).
struct HeaderIconButton: View {
    let systemImage: String
    var rotation: Double = 0
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // The arrow turns with whatever animation its panel is opening or folding with: an animation of its own here
            // made it run ahead of the title.
            Image(systemName: systemImage)
                .font(.system(size: PanelTouch.headerIcon, weight: .semibold))
                .rotationEffect(.degrees(rotation))
                .frame(width: PanelTouch.headerButton, height: PanelTouch.headerButton)
                .foregroundStyle(hovering ? Color.primary : Color.secondary)
                .background(hovering ? Color.primary.opacity(0.1) : .clear, in: Circle())
                .animation(.easeOut(duration: 0.12), value: hovering)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A body or sketch in the browser: eye toggle, icon, name (edited in place while `renaming`).
struct BrowserRow<Icon: View>: View {
    let name: String
    let hidden: Bool
    /// On the accent colour (`SelectedRowBackground`).
    var selected = false
    let toggle: () -> Void
    /// A body marked For Reference Only, which the row says.
    var reference = false
    /// Whether it is locked, and the padlock's action; nil for what can't be locked (planes, canvases).
    var locked: Bool?
    var toggleLock: (() -> Void)?
    @Binding var renaming: Bool
    let rename: (String) -> Void
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: PanelTouch.rowIconGap) {
            icon().frame(minWidth: 18)
            if renaming {
                InlineNameField(name: name, commit: { rename($0); renaming = false }, cancel: { renaming = false })
            } else {
                Text(name)
            }
            Spacer(minLength: DS.Spacing.labelGap)
            if reference, !renaming {
                Text("Reference").font(.subheadline).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .help("For reference only: never printed or exported. Right-click to change it")
            }
            RowEndButtons(locked: locked,toggleLock: toggleLock, hidden: hidden, toggleHidden: toggle)
        }
        .rowInk(hidden: hidden, selected: selected)
    }
}

extension View {
    /// The ink of a browser row: grey while what it lists is hidden, and white on the accent colour of a selected row, hidden or not
    /// (the crossed-out eye still tells). Its padlock and eye, drawn in `.secondary`, follow.
    @ViewBuilder func rowInk(hidden: Bool, selected: Bool) -> some View {
        if selected { foregroundStyle(Color.white, Color.white.opacity(0.85)) } else { foregroundStyle(hidden ? .secondary : .primary) }
    }
}

/// Colours of a text field inside a list row, one set per state. Spelled out rather than inherited:
/// a selected row makes `.primary` white and the stock field draws its own light fill, which left
/// white text on white (typing looked broken). Each text colour is always chosen with its fill.
///
/// - Regular: the row isn't selected and the field isn't focused. Field fill, normal text.
/// - Selected: the row is on the accent colour. Darkened translucent fill, white text.
/// - Focused: being edited, whatever the row. Field fill, normal text, accent border and caret.
struct RowFieldStyle: ViewModifier {
    enum Mode { case regular, selected, focused }
    /// What a mode draws with. `darkFill` says whether the text must be light.
    struct Palette: Equatable {
        let text: NSColor
        let fill: NSColor
        let darkFill: Bool
    }

    static func mode(focused: Bool, rowSelected: Bool) -> Mode { focused ? .focused : rowSelected ? .selected : .regular }

    static func palette(_ mode: Mode) -> Palette {
        switch mode {
        case .selected: Palette(text: .white, fill: NSColor.black.withAlphaComponent(0.25), darkFill: true)
        case .regular, .focused: Palette(text: .textColor, fill: .textBackgroundColor, darkFill: false)
        }
    }

    @Environment(\.accent) private var accent
    @Environment(\.backgroundProminence) private var prominence
    let focused: Bool

    /// The accent a shade darker, for the focus border of a field on a row that is already the accent colour.
    private var darkerAccent: Color {
        Color(nsColor: NSColor(accent).blended(withFraction: 0.3, of: .black) ?? NSColor(accent))
    }

    func body(content: Content) -> some View {
        let mode = Self.mode(focused: focused, rowSelected: prominence == .increased)
        let palette = Self.palette(mode)
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        content
            .textFieldStyle(.plain)
            .foregroundStyle(Color(nsColor: palette.text))
            .tint(mode == .selected ? Color.white : accent)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(shape.fill(Color(nsColor: palette.fill)))
            .background(FieldEditorColors(active: focused, accent: NSColor(accent)))
            .focusEffectDisabled()  // the system's ring would add a second edge under ours
            .overlay(shape.strokeBorder(
                mode == .selected ? Color.white.opacity(0.4)
                    : mode == .focused ? accent : Color.secondary.opacity(0.4),
                lineWidth: mode == .focused ? 2 : 1))
    }
}

#if os(macOS)
/// The caret and the selection of the field being edited. The text view that edits the field draws them in
/// colours of its own, which inside a selected list row come out white on the white field (the caret and the
/// highlight vanish), so they are set explicitly on the window's shared field editor, ahead of the focus and again when it arrives.
private struct FieldEditorColors: NSViewRepresentable {
    let active: Bool
    let accent: NSColor

    final class Coordinator {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Sets the colours on the window's shared field editor the moment it has a window, before any field asks
    /// for the keyboard: set a beat after the focus moved, the selected text showed in its own black first.
    final class ColorView: NSView {
        var accent: NSColor = .controlAccentColor { didSet { apply() } }
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            // In a window that isn't the active one the selection is the quiet gray with dark text, as everywhere else.
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                })
            }
            apply()
        }

        func apply() {
            guard let window, let editor = window.fieldEditor(true, for: nil) as? NSTextView else { return }
            Self.style(editor, accent: accent, windowActive: window.isKeyWindow)
        }

        static func style(_ editor: NSTextView, accent: NSColor, windowActive: Bool) {
            editor.insertionPointColor = .textColor
            editor.selectedTextAttributes = windowActive
                ? [.backgroundColor: accent, .foregroundColor: NSColor.white]
                : [.backgroundColor: NSColor.unemphasizedSelectedTextBackgroundColor, .foregroundColor: NSColor.textColor]
        }
    }

    func makeNSView(context: Context) -> ColorView { ColorView(frame: .zero) }

    func updateNSView(_ view: ColorView, context: Context) {
        view.accent = accent
        guard active else { return }
        // The editor in use is installed a moment after the focus changes: once more, in case it is another one.
        for delay in [0.0, 0.05] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak view] in
                guard let editor = view?.window?.firstResponder as? NSTextView, editor.isFieldEditor else { return }
                ColorView.style(editor, accent: accent, windowActive: view?.window?.isKeyWindow ?? true)
            }
        }
    }
}
#else
private struct FieldEditorColors: View {
    let active: Bool
    let accent: NSColor
    var body: some View { Color.clear.frame(width: 0, height: 0) }
}
#endif

extension View {
    func rowFieldStyle(focused: Bool) -> some View { modifier(RowFieldStyle(focused: focused)) }

    /// The app's own field well with its accent focus rim, in a selectable row or not (the stock rounded bezel clashed with the
    /// glass panels). In a selected row the well darkens and the text turns white (`RowFieldStyle`).
    func fieldAppearance(inSelectableRow: Bool, focused: Bool) -> some View {
        rowFieldStyle(focused: focused)
    }
}

/// A name edited in place: focused and selected when it appears; Return or clicking away keeps
/// it, Esc puts the old name back.
struct InlineNameField: View {
    let name: String
    let commit: (String) -> Void
    let cancel: () -> Void
    /// Tab pressed, with the name typed, once it is kept; nil leaves Tab to the system.
    var tabbed: ((String) -> Void)?
    @State private var draft = ""
    @State private var done = false
    /// The field has had the keyboard; losing it before that (the row settling after a context menu closes) isn't a click away.
    @State private var hadFocus = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $draft)
            .labelsHidden()
            .rowFieldStyle(focused: focused)
            .focused($focused)
            .onAppear {
                draft = name
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit { finish(keep: true) }
            .onKeyPress(keys: [.tab], phases: [.down]) { _ in
                guard let tabbed else { return .ignored }
                finish(keep: true)
                tabbed(draft)
                return .handled
            }
            .platformExit { finish(keep: false) }
            .onChange(of: focused) { if focused { hadFocus = true } else if hadFocus { finish(keep: true) } }
    }

    private func finish(keep: Bool) {
        guard !done else { return }
        done = true
        if keep, draft != name { commit(draft) } else { cancel() }
    }
}

/// A list row's background in the app's accent colour: solid when the row is selected (a sidebar list draws its own
/// selection in the system's colour), or a soft tint when it is only `highlighted`, as for the browser row of a body
/// or sketch that owns something selected in the viewport.
/// A parameter's row: nothing while it is idle, a very soft tint of the text colour while it is the active one
/// (black at 5 % in a light window), the same while sketching. The list's own blue highlight is switched off
/// (`NoSelectionHighlight`), so the card is all there is.
struct ParameterRowBackground: View {
    let selected: Bool

    var body: some View {
        if selected {
            RoundedRectangle(cornerRadius: DS.Radius.sidebarItem, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        }
    }
}

#if os(macOS)
/// Turns off the highlight the system draws behind a selected row (and the white text that goes with it) in the
/// list this sits behind, for a list that shows its selection some other way.
struct NoSelectionHighlight: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) {
        // The hosting view holds every list of the window, so the table is the one under this view's middle.
        DispatchQueue.main.async { [weak view] in
            guard let view, let root = view.window?.contentView else { return }
            let middle = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            for table in Self.tables(in: root) where (table.enclosingScrollView ?? table).convert((table.enclosingScrollView ?? table).bounds, to: nil).contains(middle) {
                table.selectionHighlightStyle = .none
            }
        }
    }
    private static func tables(in view: NSView) -> [NSTableView] {
        (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap { tables(in: $0) }
    }
}
#else
struct NoSelectionHighlight: View { var body: some View { EmptyView() } }
#endif

struct SelectedRowBackground: View {
    @Environment(\.accent) private var accent
    let on: Bool
    var highlighted = false

    var body: some View {
        if on || highlighted {
            RoundedRectangle(cornerRadius: DS.Radius.sidebarItem, style: .continuous)
#if os(iOS)
                .fill(on ? accent : accent.opacity(0.3))  // a finger's tap leaves no hover to confirm it: show it plainly
#else
                .fill(on ? accent : accent.opacity(0.18))
#endif
                .padding(.horizontal, DS.Spacing.space2)
        }
    }
}

extension View {
    /// A browser group's header row on iPad: no row background of its own, like the rows below it. (The Mac's sidebar list draws none.)
    @ViewBuilder func plainGroupRow() -> some View {
#if os(iOS)
        listRowBackground(Color.clear).panelRowInsets()
#else
        self
#endif
    }

    /// The iPad's sidebar list leaves a wide empty band under the panel's header: the rows start right below it.
    @ViewBuilder func panelListTop() -> some View {
#if os(iOS)
        contentMargins(.top, 0, for: .scrollContent)
#else
        self
#endif
    }

    /// A top-level row on iPad starts where the panel's title does (the sidebar list's own inset is wider).
    @ViewBuilder func panelRowInsets() -> some View {
#if os(iOS)
        listRowInsets(EdgeInsets(top: 0, leading: 2, bottom: 0, trailing: DS.Spacing.space3))
#else
        self
#endif
    }
}

/// A browser folder ("Bodies", "Sketches"): its eye shows or hides everything in it.
struct FolderRow: View {
    let title: String
    let ids: [FeatureID]
    let model: DocumentModel
    /// Whether it holds bodies or sketches, which a padlock can lock (not planes or canvases).
    var lockable = false

    var body: some View {
        let allHidden = !ids.isEmpty && ids.allSatisfy { model.isHidden($0) }
        let lockIDs = ids.filter(model.isLockable)
        let allLocked = !lockIDs.isEmpty && lockIDs.allSatisfy { model.isLocked($0) }
        HStack(spacing: PanelTouch.rowIconGap) {
            Image(systemName: "folder").frame(minWidth: 18)
            Text(title)
            Spacer(minLength: DS.Spacing.labelGap)
            RowEndButtons(locked: lockable ? allLocked : nil, lockEnabled: !lockIDs.isEmpty,
                          toggleLock: { model.setLocked(lockIDs, !allLocked) },
                          hidden: allHidden, eyeEnabled: !ids.isEmpty,
                          toggleHidden: { model.setHidden(ids, !allHidden) })
        }
    }
}

/// The padlock and eye at the end of a Browser row (or just the eye when the row can't be locked). The one place
/// that lays them out: in the header's button columns (`PanelTouch.rowButtonWidth`, `buttonSpacing`).
struct RowEndButtons: View {
    /// nil: the row has no padlock.
    var locked: Bool?
    var lockEnabled = true
    var toggleLock: (() -> Void)?
    let hidden: Bool
    var eyeEnabled = true
    let toggleHidden: () -> Void

    var body: some View {
        HStack(spacing: PanelTouch.buttonSpacing) {
            if let locked, let toggleLock { LockButton(locked: locked, toggle: toggleLock).disabled(!lockEnabled) }
            EyeButton(hidden: hidden, toggle: toggleHidden).disabled(!eyeEnabled)
        }
        .padding(.trailing, -PanelTouch.rowTrailingBleed)
    }
}

struct EyeButton: View {
    let hidden: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: hidden ? "eye.slash" : "eye")
                .frame(width: PanelTouch.rowButtonWidth, height: PanelTouch.rowButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .hoverFill(in: Circle(), diameter: PanelTouch.headerButton)  // round the button: this style draws only its label's symbol
        .foregroundStyle(.secondary)
        .help(hidden ? "Show" : "Hide")
        .accessibilityLabel(hidden ? "Show" : "Hide")  // the eye symbol's own name is always "Show"
    }
}

/// The padlock next to a row's eye: locked bodies and sketches are drawn but can't be picked or edited.
struct LockButton: View {
    let locked: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Image(systemName: locked ? "lock.fill" : "lock.open")
                .frame(width: PanelTouch.rowButtonWidth, height: PanelTouch.rowButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .hoverFill(in: Circle(), diameter: PanelTouch.headerButton)
        .foregroundStyle(.secondary)
        .help(locked ? "Unlock" : "Lock")
        .accessibilityLabel(locked ? "Unlock" : "Lock")
    }
}

/// A sketch's browser icon: a pencil while it's being edited, a lock when fully constrained.
struct SketchIcon: View {
    let editing: Bool
    let locked: Bool
    let failed: Bool

    var body: some View {
        Image(systemName: "square.dashed")
            .overlay(alignment: .bottomTrailing) {
                if failed {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 8)).foregroundStyle(.red)
                } else if editing {
                    Image(systemName: "pencil").font(.system(size: 9, weight: .bold)).foregroundStyle(.orange)
                } else if locked {
                    // Green, like the lines of such a sketch while it is open: it is good news, not an error.
                    Image(systemName: "lock.fill").font(.system(size: 7)).foregroundStyle(.green)
                }
            }
            .help(failed ? "This sketch has an error" : editing ? "Being edited" : locked ? "Fully set" : "Sketch")
    }
}

struct ParameterRow: View {
    let model: DocumentModel
    let parameter: Parameter
    /// Whether the row is the selected one, on the accent colour.
    var selected = false
    /// Whether the row is the active one (its field has the keyboard, or it is the selected row): it gets the soft card.
    var active = false
    @Binding var renaming: Bool
    /// Whether the value field has the keyboard; setting it true moves the keyboard there.
    @Binding var valueFocused: Bool
    /// Tab or Shift-Tab pressed in the value field.
    let tabbed: (Bool) -> Void
    /// Tab pressed in the name field: the keyboard goes on to the value of the parameter with this name (the new one).
    let named: (String) -> Void
    @Environment(\.accent) private var accent
    /// Why the last rename was refused (a taken or invalid name).
    @State private var renameError: String?
    /// The drag on the name that is changing the value: nil when none is going on.
    @State private var scrub: Scrub?

    /// A value being dragged, in the units shown (mm, degrees, or a plain number).
    struct Scrub {
        var value: Double
        var unit: UnitKind
        /// What the value snaps to when shown, set by the modifier keys held at the last move.
        var grid = 1.0

        /// Units per point dragged, and the grid the value snaps to, for the modifier keys held:
        /// whole units to begin with, Shift is coarse (tens), Option is fine (tenths).
        static func step(unit: UnitKind, _ flags: NSEvent.ModifierFlags) -> Double {
            flags.contains(.shift) ? 10 : flags.contains(.option) ? 0.1 : 1
        }

        var expression: String {
            // Snapped, so a drag gives 12 mm and not 12.3456.
            let rounded = ((value / grid).rounded() * grid * 1e6).rounded() / 1e6
            return formatDimension(unit == .angle ? rounded * .pi / 180 : rounded, kind: unit)
        }
    }

    /// Whether the expression is just a number, in the unit this row shows, so its value would only repeat it.
    private var isPlainValue: Bool {
        guard var expr = try? Expressions.parse(parameter.expression) else { return false }
        if case .neg(let inner) = expr { expr = inner }
        switch expr {
        case .number: return true
        case .unit(.number, let unit): return unit == (parameter.unit == .length ? "mm" : parameter.unit == .angle ? "deg" : "")
        default: return false
        }
    }

    private func beginScrub() {
        let q = model.result?.parameters.values[parameter.name]?.value ?? 0
        scrub = Scrub(value: parameter.unit == .angle ? q * 180 / .pi : q, unit: parameter.unit)
        model.focusedParameter = parameter.name
    }

    private func moveScrub(by dx: CGFloat, _ flags: NSEvent.ModifierFlags) {
        guard var s = scrub else { return }
        let step = Scrub.step(unit: s.unit, flags)
        s.value += Double(dx) * step
        s.grid = step
        scrub = s
        model.previewParameter(parameter.name, expression: s.expression)
    }

    private func endScrub() {
        guard let s = scrub else { return }
        scrub = nil
        if !valueFocused { model.focusedParameter = nil }
        if s.expression == parameter.expression { model.cancelParameterPreview() }  // drop the preview
        else { model.setParameter(parameter.name, expression: s.expression) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if renaming {
                    InlineNameField(name: parameter.name, commit: { new in
                        renameError = model.renameParameter(parameter.name, to: new)
                        renaming = false
                    }, cancel: { renaming = false }, tabbed: { typed in
                        if model.document.parameters.contains(where: { $0.name == typed }) { named(typed) }  // not when it was refused
                    })
                    .font(.body.monospaced())
                } else {
                    // Drawn like a text field, so it reads as editable; the whole stretch up to the value is the handle.
                    Text(parameter.name).font(.body.monospaced())
                        .lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: RowFieldStyle.palette(.regular).fill), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                        .contentShape(Rectangle())
                        .overlay(ScrubHandle(
                            began: beginScrub,
                            moved: { dx, flags in moveScrub(by: dx, flags) },
                            ended: endScrub,
                            clicked: { renameError = nil; renaming = true }))
                        .platformColumnResizePointer()
                        .help("Click to rename, and every expression that uses it follows. Drag left or right to change the value (Shift: coarse, Option: fine)")
                        // To VoiceOver the name is a button that renames, as the click does.
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(parameter.name)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { renameError = nil; renaming = true }
                        .accessibilityAction(named: "Rename") { renameError = nil; renaming = true }
                }
                if renaming { Spacer() }
                if let error = model.result?.parameters.errors[parameter.name] {
                    Text(error).foregroundStyle(.red).font(.caption).lineLimit(3).fixedSize(horizontal: false, vertical: true).help(error)
                } else if let q = model.result?.parameters.values[parameter.name], !isPlainValue {
                    // Only a formula or another unit gets its result shown; a plain number is already in the field below.
                    Text(parameter.unit.format(q.value)).foregroundStyle(.secondary).font(.caption)
                }
                // Length, angle or plain number. The label is drawn here, and a nearly invisible menu over it takes
                // the click: a menu draws its own label in its tint, which is the row's colour when selected.
                HStack(spacing: 2) {
                    Text(parameter.unit == .length ? "mm" : parameter.unit == .angle ? "deg" : "#")
                        .font(.caption.monospaced())
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(selected ? Color.white : accent)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .contentShape(Rectangle())
                .overlay {
                    UnitMenuHandle(current: parameter.unit) { model.setParameterUnit(parameter.name, $0) }
                }
                .help("Length, angle or plain number")
            }
            if let renameError {
                Text(renameError).font(.caption).foregroundStyle(.red).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            ExpressionField(text: scrub?.expression ?? parameter.expression, excluding: parameter.name, nudges: true,
                            focusRequest: $valueFocused, tabbed: tabbed) { model.setParameter(parameter.name, expression: $0) }
                .printed(parameter.unit == .length ? .either : nil, whileTyping: true)
            if parameter.toMeasure {
                HStack(spacing: DS.Spacing.space2) {
                    Label("Still to measure", systemImage: "ruler").foregroundStyle(.orange)
                    Spacer()
                    Button("Measured") { model.setToMeasure(parameter.name, false) }
                        .buttonStyle(.borderless)
                        .help("The value is right now: take the mark off")
                }
                .font(.caption)
                .help("This size is a guess. You are told before you export or open the part in Bambu Studio")
            }
            let users = model.document.users(ofParameter: parameter.name)
            Text(users.isEmpty ? "Not used yet · type \(parameter.name) in any size field" : "Used by \(users.joined(separator: ", "))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                // Dragging the row to a folder starts here, not over a field or button, which a drag recognizer made hard to click.
                .draggable(BrowserDrag(items: [parameter.name]))
        }
        .padding(.vertical, DS.Spacing.space2)
        // The card is drawn here and not as the list row's background, so the row stays the same view when it turns active.
        .background { ParameterRowBackground(selected: active).padding(.horizontal, -10).padding(.vertical, -2) }
        .onChange(of: renaming) { if renaming { renameError = nil } }
    }
}

/// The Length / Angle / Number menu over the unit label. On the Mac it takes the mouse itself and pops the menu up
/// on the press, because a list row's own tracking swallowed clicks on a SwiftUI menu laid over it.
struct UnitMenuHandle: View {
    let current: UnitKind
    let choose: (UnitKind) -> Void
    static let choices: [(UnitKind, String)] = [(.length, "Length (mm)"), (.angle, "Angle (deg)"), (.none, "Number")]

    #if os(macOS)
    var body: some View { Representable(current: current, choose: choose) }

    struct Representable: NSViewRepresentable {
        let current: UnitKind
        let choose: (UnitKind) -> Void
        func makeNSView(context: Context) -> HandleView { HandleView() }
        func updateNSView(_ view: HandleView, context: Context) { view.current = current; view.choose = choose }

        final class HandleView: NSView {
            var current: UnitKind = .length
            var choose: (UnitKind) -> Void = { _ in }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func mouseDown(with event: NSEvent) { showMenu() }

            // The keyboard reaches it as it does a pop-up button: Tab to it (with keyboard navigation on), Space opens the menu,
            // and the focus ring traces the label while it has the keyboard.
            override var acceptsFirstResponder: Bool { true }
            override var focusRingType: NSFocusRingType { get { .exterior } set {} }
            override var focusRingMaskBounds: NSRect { bounds }
            override func drawFocusRingMask() {
                NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 5, yRadius: 5).fill()
            }
            override func keyDown(with event: NSEvent) {
                if event.charactersIgnoringModifiers == " " { showMenu() } else { super.keyDown(with: event) }
            }

            // To VoiceOver it is the pop-up button it looks like: it says the unit, and pressing it opens the same menu.
            override func isAccessibilityElement() -> Bool { true }
            override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
            override func accessibilityLabel() -> String? { "Unit" }
            override func accessibilityValue() -> Any? { UnitMenuHandle.choices.first { $0.0 == current }?.1 }
            override func accessibilityPerformPress() -> Bool { showMenu(); return true }

            private func showMenu() {
                let menu = NSMenu()
                for (i, choice) in UnitMenuHandle.choices.enumerated() {
                    let item = NSMenuItem(title: choice.1, action: #selector(picked(_:)), keyEquivalent: "")
                    item.target = self
                    item.tag = i
                    item.state = choice.0 == current ? .on : .off
                    menu.addItem(item)
                }
                menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
            }
            @objc private func picked(_ item: NSMenuItem) { choose(UnitMenuHandle.choices[item.tag].0) }
        }
    }
    #else
    var body: some View {
        Menu {
            ForEach(Self.choices, id: \.0) { unit, title in
                Button { choose(unit) } label: {
                    if current == unit { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: { Color.clear.contentShape(Rectangle()) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).opacity(0.011)
    }
    #endif
}

#if os(macOS)
/// Sits over a text field in a list row and hands it the clicks: the list itself only lets a click on the text through to the
/// field, so the empty part of the box, most of it with a short value, did nothing.
private struct FieldClickHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> HandleView { HandleView() }
    func updateNSView(_ view: HandleView, context: Context) {}

    final class HandleView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .iBeam) }

        override func mouseDown(with event: NSEvent) {
            guard let window, let field = field(at: event.locationInWindow) else { return super.mouseDown(with: event) }
            if field.currentEditor() == nil { window.makeFirstResponder(field) }
            field.currentEditor()?.mouseDown(with: event)  // puts the caret there, and selects on a drag or double-click
        }

        /// The text field under this view.
        private func field(at point: NSPoint) -> NSTextField? {
            func search(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable, field.convert(field.bounds, to: nil).insetBy(dx: -4, dy: -4).contains(point) { return field }
                return view.subviews.lazy.compactMap(search).first
            }
            var above = superview
            while let view = above {
                if let found = search(view) { return found }
                if view is NSTableRowView { return nil }
                above = view.superview
            }
            return nil
        }
    }
}

/// Sits over a title that can be dragged to change a value. It takes the mouse itself, because a
/// list row's own tracking swallows drags that start in SwiftUI content.
private struct ScrubHandle: NSViewRepresentable {
    let began: () -> Void
    /// Points moved since the last call, with the modifier keys held.
    let moved: (CGFloat, NSEvent.ModifierFlags) -> Void
    let ended: () -> Void
    /// A click that did not drag.
    let clicked: () -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.began = began; view.moved = moved; view.ended = ended; view.clicked = clicked
    }

    final class HandleView: NSView {
        var began: () -> Void = {}
        var moved: (CGFloat, NSEvent.ModifierFlags) -> Void = { _, _ in }
        var ended: () -> Void = {}
        var clicked: () -> Void = {}
        private var startX: CGFloat = 0
        private var lastX: CGFloat = 0
        private var dragging = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            startX = event.locationInWindow.x
            lastX = startX
            dragging = false
        }

        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            if !dragging {
                guard abs(x - startX) >= 3 else { return }  // a click, not a drag
                dragging = true
                lastX = startX
                began()
            }
            moved(x - lastX, event.modifierFlags)
            lastX = x
        }

        override func mouseUp(with event: NSEvent) {
            guard dragging else { clicked(); return }
            dragging = false
            ended()
        }
    }
}
#else
/// Sits over a title that can be dragged to change a value: a horizontal finger drag, and a double tap to rename.
private struct ScrubHandle: View {
    let began: () -> Void
    let moved: (CGFloat, NSEvent.ModifierFlags) -> Void
    let ended: () -> Void
    let clicked: () -> Void
    @State private var dragging = false
    @State private var lastX: CGFloat = 0

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 6)
                .onChanged { g in
                    if !dragging { dragging = true; lastX = g.startLocation.x; began() }
                    moved(g.location.x - lastX, [])
                    lastX = g.location.x
                }
                .onEnded { _ in dragging = false; ended() })
            .onTapGesture(count: 2, perform: clicked)
    }
}
#endif

extension View {
    /// ↑ ↓ move a plain number in the field by one (Shift: ten, Option: a tenth). The text only changes; Return commits it.
    func arrowNudges(_ text: Binding<String>) -> some View {
        onKeyPress(phases: [.down, .repeat]) { press in
            guard press.key == .upArrow || press.key == .downArrow else { return .ignored }
            let size = press.modifiers.contains(.shift) ? 10.0 : press.modifiers.contains(.option) ? 0.1 : 1.0
            guard let next = nudgedExpression(text.wrappedValue, by: press.key == .upArrow ? size : -size) else { return .ignored }
            text.wrappedValue = next
            return .handled
        }
    }
}

/// A text field that commits on Return / focus loss and follows external changes (undo).
struct ExpressionField: View {
    let text: String
    /// Called shortly after typing pauses, to preview the uncommitted value (no undo step).
    var preview: ((String) -> Void)? = nil
    let commit: (String) -> Void
    /// Expressions are monospaced; plain text (a name) isn't.
    var monospaced = true
    /// Whether typing a parameter's name is completed: for values, not for names and words.
    var completes = true
    /// A parameter's own name, which its expression can't use.
    var excluding: String?
    /// The field sits in a list row that can be selected (the Parameters list), so it takes
    /// `rowFieldStyle`'s explicit per-state colours instead of the stock bordered field's.
    var inSelectableRow = false
    /// ↑ ↓ move a plain number in the field by one (Shift: ten, Option: a tenth) and commit it.
    var nudges = true
    /// Lets the list around the field take the keyboard to this field, and learn when it has it.
    var focusRequest: Binding<Bool>?
    /// Tab (false) or Shift-Tab (true) pressed with no completion on offer: the list moves to its next field.
    var tabbed: ((_ backwards: Bool) -> Void)?
    @Environment(\.completionModel) private var completionModel
    @State private var draft = ""
    @State private var edited = false
    @FocusState private var focused: Bool

    init(text: String, monospaced: Bool = true, completes: Bool = true, excluding: String? = nil,
         inSelectableRow: Bool = false, nudges: Bool = true, focusRequest: Binding<Bool>? = nil,
         tabbed: ((Bool) -> Void)? = nil, preview: ((String) -> Void)? = nil, commit: @escaping (String) -> Void) {
        self.text = text
        self.monospaced = monospaced
        self.completes = completes
        self.excluding = excluding
        self.inSelectableRow = inSelectableRow
        self.nudges = nudges
        self.focusRequest = focusRequest
        self.tabbed = tabbed
        self.preview = preview
        self.commit = commit
    }

    /// Says under the field how the size prints (PrintStepsHint); `typing`: only while the field has the keyboard.
    private var prints: PrintedSize?
    private var printsWhileTyping = false

    func printed(_ kind: PrintedSize?, whileTyping: Bool = false) -> Self {
        var field = self
        field.prints = kind
        field.printsWhileTyping = whileTyping
        return field
    }

    var body: some View {
        if let prints, let completionModel {
            VStack(alignment: .leading, spacing: DS.Spacing.space1) {
                field
                if focused || !printsWhileTyping {
                    PrintStepsHint(model: completionModel, text: draft, kind: prints) { draft = $0; edited = false; commit($0) }
                }
            }
        } else {
            field
        }
    }

    private var field: some View {
        TextField("expression", text: $draft)
            .labelsHidden()  // in a Form row the label beside the field would read "expression"
            .font(monospaced ? .body.monospaced() : .body)
            .focused($focused)
            .fieldAppearance(inSelectableRow: inSelectableRow, focused: focused)
            #if os(macOS)
            .overlay { if focusRequest != nil { FieldClickHandle() } }  // a field in a list row
            #endif
            .numericEntry(if: completes)  // a size or an expression (not a name, nor the words of a text): the iPad's number pad
            .completesParameters(completes ? completionModel : nil, excluding: excluding, focused: focused)
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard nudges, press.key == .upArrow || press.key == .downArrow else { return .ignored }
                let size = press.modifiers.contains(.shift) ? 10.0 : press.modifiers.contains(.option) ? 0.1 : 1.0
                guard let next = nudgedExpression(draft, by: press.key == .upArrow ? size : -size) else { return .ignored }
                draft = next
                edited = false
                commit(next)
                return .handled
            }
            .onKeyPress(keys: [.tab], phases: [.down]) { press in
                guard let tabbed else { return .ignored }
                if draft != text { edited = false; commit(draft) }
                tabbed(press.modifiers.contains(.shift))
                return .handled
            }
            // Shift-Tab reaches the text editor as a command of its own, not as a key press.
            .platformBacktab {
                guard let tabbed else { return }
                if draft != text { edited = false; commit(draft) }
                tabbed(true)
            }
            .onSubmit {
                if ParameterCompleter.shared.complete(&draft) { focused = true; return }
                edited = false; commit(draft)
            }
            .onAppear { draft = text }
            .onChange(of: text) { draft = text; edited = false }
            .onChange(of: focused) {
                focusRequest?.wrappedValue = focused
                if !focused, draft != text { edited = false; commit(draft) }
            }
            .onChange(of: focusRequest?.wrappedValue ?? false) { if focusRequest?.wrappedValue == true { focused = true } }
            .onChange(of: draft) { if focused { edited = true } }
            .task(id: draft) {
                guard edited, let preview else { return }
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, edited else { return }
                preview(draft)
            }
    }
}

// MARK: - Sketch mode

/// A toolbar tool: its icon with a short title underneath, so the tools are easy to learn.
/// Highlighted while `active` (the current sketch tool, or a design tool waiting for picks).
struct ToolButton: View {
    @Environment(\.accent) private var accent
    let title: String
    let icon: String
    var active = false
    var help: String?
    /// The tool is one half of a control that draws the hover and active fill for both (a tool with its arrow).
    var bare = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.toolTitles) private var showsTitle
    @Environment(\.toolsOnTint) private var onTint
    @Environment(\.toolsInk) private var toolsInk
    @State private var hovering = false

    /// In a group of the window's toolbar: as high as the group's capsule lets it be, its highlight a capsule too.
    @Environment(\.toolGroupInline) private var inline
    private var chrome: Bool { inline && !showsTitle }

    private var ink: Color { onTint ? toolsInk : .primary }
    /// The hover and active fill and the focus ring, as round as the popovers and toolbar these sit in.
    private var shape: RoundedRectangle {
        chrome ? RoundedRectangle(cornerRadius: DS.Chrome.item / 2) : RoundedRectangle(cornerRadius: DS.Radius.xl3, style: .continuous)
    }
    private var background: Color {
        if active { return onTint ? toolsInk.opacity(0.24) : accent.opacity(0.16) }
        return hovering && isEnabled ? ink.opacity(onTint ? 0.14 : 0.07) : .clear
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: DS.Spacing.space1) {
                // With a title, only the icon is highlighted (the title stays as it is); without one, the whole button is.
                Icon(icon, size: 18, renderedStroke: Icon.toolStroke).frame(height: 20)
                    .padding(.horizontal, showsTitle ? DS.Spacing.space5 : 0)
                    .padding(.vertical, showsTitle ? DS.Spacing.space2 : 0)
                    .background(showsTitle ? background : .clear, in: shape)
                if showsTitle {
                    Text(title)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(minWidth: showsTitle ? 44 : ToolListMetrics.toolMinWidth,
                   minHeight: showsTitle ? 0 : chrome ? DS.Chrome.item : ToolListMetrics.toolMinHeight)
            .padding(.horizontal, showsTitle ? DS.Spacing.space2 : DS.Spacing.space1)
            .padding(.vertical, showsTitle ? ToolListMetrics.titledToolPadding : 0)
            .foregroundStyle(active && !onTint ? accent : ink)
            .background(showsTitle || bare ? .clear : background, in: shape)
            .contentShape(Rectangle())
            // The keyboard focus ring follows the same rounded shape as the hover and active fill,
            // drawn in the app's accent (the system's own ring would use the system colour).
            .platformFocusShape(shape)
            .modifier(AccentFocusRing(shape: shape))
            .opacity(isEnabled ? 1 : DS.opacityDisabled)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { hovering = $0 }
        .toolTip(help ?? title)
        .tutorialSpot(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Draws the keyboard focus ring in the accent colour; applied inside a button's label, where
/// `isFocused` reflects the button.
private struct AccentFocusRing<S: InsettableShape>: ViewModifier {
    @Environment(\.accent) private var accent
    @Environment(\.isFocused) private var focused
    let shape: S

    func body(content: Content) -> some View {
        content.overlay {
            if focused { shape.strokeBorder(accent.opacity(0.75), lineWidth: 3) }
        }
    }
}

extension EnvironmentValues {
    /// Whether toolbar tools show their title under the icon (tools in a group don't: the group's
    /// name is under them), and Finish Sketch its title (not when the window is narrow).
    @Entry var toolTitles = true
    /// Whether the tools sit on a tinted (accent-coloured) toolbar, as in Sketch mode, and so draw in `toolsInk`.
    @Entry var toolsOnTint = false
    /// The colour tools draw in on a tinted toolbar: white or black, whichever `ContrastColor` finds readable on the tint.
    @Entry var toolsInk = Color.white
}

/// Sketch mode's tools, next to the title, in groups: Select · draw · change curves ·
/// dimension and constrain · Finish. Each group shows the tools pinned to it; its name opens the rest.
struct SketchToolbar: View {
    let model: DocumentModel
    let session: SketchSession
    /// How much of the toolbar the window has room for.
    var layout = ToolbarLayout.full
    private var shortcuts = ShortcutStore.shared  // the tooltips and keys shown follow the user's changes
    @Environment(\.toolTitles) private var showsTitles
    @Environment(\.controlActiveState) private var activeState
    @AppStorage(Preferences.sketchPaper) private var sketchPaper = Preferences.SketchPaper.blue

    // No `@State` here: the window shows `sections`, not this view itself, so nothing would be remembered. It is kept in the session.

    var groups: [ToolGroupSpec] {
        let create = [drawing("Lines", SketchTool.lines), drawing("Point", SketchTool.points), drawing("Rectangles", SketchTool.rectangles),
                      drawing("Circles", SketchTool.circles), drawing("Arcs", SketchTool.arcs),
                      drawing("Other Geometry", SketchTool.otherGeometry), drawing("Text", SketchTool.texts),
                      menu("Patterns", [transform(.pattern), transform(.mirror)]),
                      menu("References", SketchTool.references.map(tool) + [cleanUpProjections, cleanUpStaleProjections, canvas]),
                      menu("Sketch Dimension", [tool(.dimension), tool(.distance)])]
        return [ToolGroupSpec(title: "Create", id: "sketch.create",
                              defaults: ["Lines", "Point", "Rectangles", "Circles", "Arcs", "Text", "Patterns", "Sketch Dimension"], tools: create),
                ToolGroupSpec(title: "Modify", id: "sketch.modify", defaults: ["Round Corner", "Trim", "Extend", "Offset"],
                              tools: SketchTool.modify.map(tool) + [offset]),
                ToolGroupSpec(title: "Transform", id: "sketch.transform", defaults: [SketchTransformTool.move.rawValue, SketchTransformTool.scale.rawValue],
                              tools: [transform(.move), transform(.scale)]),
                ToolGroupSpec(title: "Constraints", id: "sketch.constraints", defaults: ["Constrain", "Construction"],
                              tools: [constrain, construction])]
    }

    /// A button for a kind of shape: it draws the way used last, and its arrow and its row in the list offer the others.
    private func drawing(_ title: String, _ tools: [SketchTool]) -> GroupTool {
        menu(title, tools.map(tool), keys: tools[0].family[0] == tools[0] ? tools[0].keyLabel : nil)
    }

    /// Several tools under one name: the button runs the one used last.
    private func menu(_ title: String, _ items: [GroupTool], keys: String? = nil) -> GroupTool {
        let modes = items.map { item in
            GroupTool(id: item.id, title: item.title, icon: item.icon, help: item.help, shortcut: item.shortcut, active: item.active, enabled: item.enabled) {
                session.toolbarModes[title] = item.id
                item.action()
            }
        }
        let current = modes.first { $0.active } ?? modes.first { $0.id == session.toolbarModes[title] } ?? modes[0]
        guard modes.count > 1 else {
            return GroupTool(id: title, title: title, icon: current.icon, help: current.help, shortcut: keys, active: current.active,
                             enabled: current.enabled, action: current.action)
        }
        return GroupTool(id: title, title: title, icon: current.icon, help: current.help, shortcut: keys, active: modes.contains { $0.active },
                         enabled: current.enabled, modes: modes, modesAsMenu: true, action: current.action)
    }

    private var finish: GroupTool {
        // Return finishes; a key the user gives Finish Sketch in Settings ▸ Shortcuts is named too.
        GroupTool(id: "Finish Sketch", title: "Finish Sketch", icon: "check",
                  help: Shortcuts.label(.finishSketch).map { "Finish the sketch (Return or \($0))" } ?? "Finish the sketch (Return)") {
            model.finishSketch()
        }
    }

    private var finishButton: some View {
        Button { model.finishSketch() } label: {
            if showsTitles {
                Label("Finish Sketch", systemImage: "checkmark.circle.fill").labelStyle(.titleAndIcon)
            } else {
                Label("Finish Sketch", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly)
            }
        }
        .toolTip(finish.tooltip)
        .buttonStyle(.borderedProminent)
        .tutorialSpot("Finish Sketch", cornerRadius: 10, outset: 3)
    }

    var body: some View {
        let _ = shortcuts.watch()
        Group {
            switch layout {
            case .single:
                HStack(spacing: DS.Spacing.space3) {
                    ToolsMenu(solo: selectTool, groups: groups)
                    finishButton
                }
            case .trimmed(let trim, _), .named(let trim, _):
                HStack(spacing: DS.Spacing.space3) {
                    SoloTool(tool: selectTool)
                    ForEach(groups) { group in
                        RibbonDivider()
                        ToolGroup(group)
                    }
                    RibbonDivider()
                    finishButton
                }
                .environment(\.toolTrim, trim)
            }
        }
        // Sketch mode tints the tools' glass while the window is active.
        .environment(\.toolsOnTint, activeState != .inactive)
        .environment(\.toolsInk, ContrastColor.ink(on: sketchPaper.toolbarNSColor))
        .fixedSize()
    }

    /// The tools, one native toolbar group each: Select, the groups, then Finish Sketch. Narrow windows trim each group (or fold all
    /// into one menu) as the ribbon did.
    var sections: [ToolSection] {
        switch layout {
        case .single:
            return [ToolSection("all", systemBackground: true) { ToolsMenu(solo: selectTool, groups: groups) },
                    ToolSection("finish", systemBackground: true) { finishButton }]
        case .trimmed, .named:
            return [ToolSection("select") { SoloTool(tool: selectTool) }]
                + groups.sections(layout)
                + [ToolSection("finish", systemBackground: true) { finishButton }]
        }
    }

    /// A sketch tool's button. Each way of drawing a shape is a tool of its own, listed in its group (the tool's key
    /// goes through them one after the other).
    /// The Select button, with a menu for what it picks: everything, points only, or curves only.
    private var selectTool: GroupTool {
        let base = tool(.select)
        let modes = SketchSelectionFilter.allCases.map { filter in
            GroupTool(id: "Select \(filter.rawValue)", title: filter == .all ? "All" : filter.rawValue, icon: base.icon, help: filter.help,
                      active: session.tool == .select && session.selectionFilter == filter) {
                model.sketchCommand { $0.selectionFilter = filter; return nil }
                model.setSketchTool(.select)
            }
        }
        return GroupTool(id: base.id, title: session.selectionFilter.summary, icon: base.icon, help: base.help, shortcut: base.shortcut,
                         active: base.active, enabled: base.enabled, modes: modes, modesAsMenu: true, action: base.action)
    }

    private func tool(_ tool: SketchTool) -> GroupTool {
        GroupTool(id: tool.rawValue, title: tool.menuTitle, icon: tool.symbol, help: tool.help,
                  shortcut: tool.family[0] == tool ? tool.keyLabel : nil, badge: tool.isExperimental ? "Experimental" : nil,
                  active: session.tool == tool, enabled: tool != .projectAgain || session.canProjectAgain) { model.setSketchTool(tool) }
    }

    private func transform(_ tool: SketchTransformTool) -> GroupTool {
        // Move shows the manipulator to drag (or type into); Scale asks for a factor.
        GroupTool(id: tool.rawValue, title: tool.rawValue, icon: tool.symbol, help: tool.help,
                  active: session.manipulating == tool || (tool == .pattern && session.isPatterning) || (tool == .mirror && session.isMirroring),
                  enabled: tool == .pattern ? session.canPattern : tool == .mirror ? session.canMirror : session.canTransform,
                  popover: tool != .scale ? nil : ToolPopover(isPresented: Binding(get: { session.transformRequested == tool },
                                                            set: { if $0 { session.transformRequested = tool } else if session.transformRequested == tool { session.transformRequested = nil } }),
                                       content: AnyView(TransformPopover(model: model, session: session, tool: tool)))) {
            model.beginSketchTransform(tool)
        }
    }

    private var cleanUpProjections: GroupTool {
        GroupTool(id: "Clean Up Projections", title: "Clean Up Projections", icon: "trash-2",
                  help: "Remove the projected edges that nothing in the sketch uses", enabled: session.canCleanUpProjections) {
            model.sketchCommand { $0.cleanUpProjections() }
        }
    }

    private var cleanUpStaleProjections: GroupTool {
        GroupTool(id: "Clean Up Stale Projections", title: "Clean Up Stale Projections", icon: "circle-x",
                  help: "Remove the projected edges whose edge is gone from the model, with what is tied to them",
                  enabled: session.canCleanUpStaleProjections) {
            model.sketchCommand { $0.cleanUpStaleProjections() }
        }
    }

    private var canvas: GroupTool {
        GroupTool(id: "Canvas", title: "Canvas", icon: DesignTool.canvas.symbol,
                  help: "Canvas: place a reference image on the sketch's plane, to trace over") {
            model.insertImageInSketch()
        }
    }

    private var offset: GroupTool {
        GroupTool(id: "Offset", title: "Offset", icon: "offset",
                  help: "Offset the selected curves: drag the arrow, or type the distance",
                  active: session.isOffsetting, enabled: session.canOffset) {
            model.beginSketchOffset()
        }
    }

    private var constrain: GroupTool {
        GroupTool(id: "Constrain", title: "Constrain", icon: "constrain", help: "Constrain the selected sketch entities",
                  popover: ToolPopover(isPresented: Binding(get: { session.choosingConstraint }, set: { session.choosingConstraint = $0 }),
                                       content: AnyView(constrainChoices))) {
            session.choosingConstraint = true
        }
    }

    private var construction: GroupTool {
        GroupTool(id: "Construction", title: "Construction", icon: "square-dashed",
                  help: "Toggle construction geometry for the selected curves", enabled: session.canToggleConstruction) {
            model.sketchCommand { $0.toggleConstruction() }
        }
    }

    /// The constraints, enabled when they fit the selection.
    private var constrainChoices: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space1) {
            if !session.hasConstraintSelection {
                Text("Select lines or points first").font(.caption).foregroundStyle(.secondary)
                    .padding(.bottom, DS.Spacing.space2)
            }
            ForEach(ConstraintTool.allCases, id: \.self) { c in
                // One fade for the icon and the name alike (the system's own dimming of a disabled button
                // leaves the icon's accent parts at full strength), on top of `.disabled`, which takes it out of the
                // keyboard loop and tells VoiceOver it is dimmed.
                let available = session.canApply(c)
                Button {
                    model.sketchCommand { $0.apply(c) }
                    session.choosingConstraint = false
                } label: {
                    HStack(spacing: DS.Spacing.space3) {
                        Icon(c.icon, size: 16, renderedStroke: Icon.toolStroke)
                        Text(c.rawValue)
                    }
                    .opacity(available ? 1 : 0.4)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)  // a borderless button would draw in the accent, hard to read on the popover
                .disabled(!available)
                .toolTip(c.help)
                .tutorialSpot(c.rawValue)
            }
        }
        .padding(DS.Spacing.space5)
    }
}

/// Design mode's tools, next to the title, in groups: Sketch · shapes from sketches ·
/// primitives · tools that change a body · planes and copies. Each group shows the tools pinned to
/// it; its name opens the rest. A tool that is waiting for picks is highlighted.
struct DesignToolbar: View {
    let model: DocumentModel
    /// How much of the toolbar the window has room for.
    var layout = ToolbarLayout.full
    private var shortcuts = ShortcutStore.shared  // the tooltips and keys shown follow the user's changes

    private var solo: GroupTool {
        if model.isPickingSketchPlane {
            GroupTool(id: "Cancel", title: "Cancel", icon: "circle-x", help: "Stop choosing a sketch plane (Esc)",
                      active: true) { model.cancelSketchPlanePick() }
        } else {
            GroupTool(id: "Sketch", title: "Sketch", icon: "pen-tool",
                      help: "Draw a sketch: then click the floor, front or side plane, or a flat face",
                      shortcut: Shortcuts.label(.newSketch)) { model.startSketch() }
        }
    }

    var groups: [ToolGroupSpec] {
        let fittings = DesignTool.fittings, modify = DesignTool.modifiers.filter { !fittings.contains($0) }
        let inTheList: [DesignTool] = [.draft, .project, .scale, .split]  // for few parts: in Modify's list, not in the row
        return [group("Create", id: "design.create", DesignTool.shapes, defaults: [.extrude, .revolve, .sweep, .loft], more: [importFile]),
                group("Shapes", id: "design.shapes", DesignTool.primitives, defaults: [.box, .cylinder, .sphere]),
                group("Modify", id: "design.modify", modify, defaults: modify.filter { !inTheList.contains($0) }),
                group("Fittings", id: "design.fittings", fittings, defaults: fittings, more: [mounts, readyMadeParts], holdsOut: 4),
                group("Construct", id: "design.construct", DesignTool.construct, defaults: [.plane, .mirror, .pattern, .canvas]),
                group("Inspect", id: "design.inspect", DesignTool.inspect, defaults: DesignTool.inspect, more: [explodedView, compareSize])]
    }

    /// What holds the part to something else: a motor, a board, a wall system, or the part's other half.
    private var mounts: GroupTool {
        let modes = PrintShapeFeature.Style.mounts.map { style in
            GroupTool(id: style.rawValue, title: style.title, icon: style.symbol, help: style.help,
                      active: model.pendingTool == .printShape && model.printShapeStyle == style) { model.startPrintShape(style) }
        }
        return GroupTool(id: "mounts", title: "Mounts", icon: "mounts", help: "Hold the part to a motor, a fan, a board, a wall system or another part",
                         active: modes.contains { $0.active }, modes: modes, modesAsMenu: true, opensModes: true, arrowHelp: "Choose the mount") {}
    }

    /// File ▸ Import, as a button: a body from a file, or a drawing as a sketch.
    private var importFile: GroupTool {
        func kind(_ title: String, _ icon: String, _ help: String, _ action: @escaping () -> Void) -> GroupTool {
            GroupTool(id: "Import \(title)", title: title, icon: icon, help: help, enabled: !model.isImporting, action: action)
        }
        var modes = [kind("STEP…", "file-box", "A model from another CAD program, as a body") { model.importSTEP() },
                     kind("STL or 3MF…", "file-mesh", "A model made of triangles, as from Printables or MakerWorld, as a body you can cut holes and text into. Small holes in it are closed") { model.importSTL() },
                     kind("SVG as Sketch…", "file-curve", "A drawing's outlines, as a sketch") { model.importSVG() },
                     kind("DXF as Sketch…", "file-plan", "A flat CAD drawing, as a sketch") { model.importDXF() }]
        #if os(macOS)
        modes += [kind("Outline From Photo…", "camera", "A real object, photographed on a sheet of paper, as a sketch at its real size") { model.openPhotoOutline() },
                  kind("Linked Part…", "linked-part", "Another Dimensions part, as a copy that can follow it when it changes") { model.insertLinkedPart() }]
        #endif
        return GroupTool(id: "Import", title: "Import", icon: "download", help: "Bring in a file: STEP, STL or 3MF as a body, SVG, DXF or a photo as a sketch, another part as a linked copy",
                         enabled: !model.isImporting, modes: modes, modesAsMenu: true, opensModes: true, arrowHelp: "Choose the kind of file") {}
    }

    /// File ▸ New Ready-Made Part.
    private var readyMadeParts: GroupTool {
        let modes = ReadyMadePart.allCases.map { part in
            GroupTool(id: "Ready \(part.rawValue)", title: part.title, icon: part == .cornerBracket ? "corner-bracket" : part == .gridPlate ? "grid-plate" : "grid-bin",
                      help: part.help) { model.wantedPart = part }
        }
        return GroupTool(id: "Ready-Made Parts", title: "Ready-Made Parts", icon: "grid-bin", help: "Start a new part from a Gridfinity bin or baseplate, or a bracket for 2020 extrusion",
                         modes: modes, modesAsMenu: true, opensModes: true, arrowHelp: "Choose the part") {}
    }

    /// View ▸ Exploded View.
    private var explodedView: GroupTool {
        let on = model.explodeOn, can = model.canExplode || on
        return GroupTool(id: "Exploded View", title: "Exploded View", icon: "expand",
                         help: on ? "Put the bodies back together" : can ? "Pull the bodies apart to see how they fit together; the design stays as it is"
                             : "Pull the bodies apart: it takes at least two that are shown",
                         active: on, enabled: can) { model.setExplodedView(!on) }
    }

    /// View ▸ Compare Size With.
    private var compareSize: GroupTool {
        let modes = SizeObject.allCases.map { object in
            let on = model.showsSizeObject(object)
            return GroupTool(id: "Compare \(object.rawValue)", title: object.title, icon: object.icon,
                             help: on ? "Take it away again" : "Stand it beside the part at its real size; it is never printed", active: on) {
                model.setSizeObject(object, !on)
            }
        }
        return GroupTool(id: "Compare Size", title: "Compare Size", icon: "compare-size", help: "Stand a coin, a bank card, a battery or a can beside the part, to see how big it really is",
                         active: modes.contains { $0.active }, modes: modes, modesAsMenu: true, opensModes: true, arrowHelp: "Choose what to compare it with") {}
    }

    /// The holes for common hardware, for the arrow beside Hole.
    private var holePresets: some View {
        ForEach(HolePreset.groups, id: \.self) { group in
            Section(group) {
                ForEach(Preferences.holePresets.filter { $0.group == group }) { preset in
                    Button(preset.menuTitle) { model.startHole(preset) }
                }
            }
        }
    }

    var body: some View {
        let _ = shortcuts.watch()
        Group {
            switch layout {
            case .single:
                HStack(spacing: DS.Spacing.space3) {
                    SoloTool(tool: solo)
                    ToolsMenu(groups: groups)
                }
            case .trimmed(let trim, _), .named(let trim, _):
                HStack(spacing: DS.Spacing.space3) {
                    SoloTool(tool: solo)
                    ForEach(groups) { group in
                        RibbonDivider()
                        ToolGroup(group)
                    }
                }
                .environment(\.toolTrim, trim)
            }
        }
        .fixedSize()
    }

    /// `more`: buttons that are no tool of the design's own, after the tools and pinned like them.
    private func group(_ title: String, id: String, _ tools: [DesignTool], defaults: [DesignTool], more: [GroupTool] = [], holdsOut: Int = 0) -> ToolGroupSpec {
        ToolGroupSpec(title: title, id: id, defaults: defaults.map(\.id) + more.map(\.id), tools: tools.map { tool in
            // Chamfer and Extrude have three ways each: the button works the way chosen last, and the arrow beside it chooses.
            var modes: [GroupTool] = [], icon = tool.symbol, help = tool.help
            if tool == .chamfer {
                icon = model.chamferMode.symbol; help = model.chamferMode.help
                modes = ChamferMode.allCases.map { mode in
                    GroupTool(id: mode.rawValue, title: mode.shortTitle, icon: mode.symbol, help: mode.help,
                              active: model.chamferMode == mode) { model.chooseChamferMode(mode) }
                }
            } else if tool == .extrude {
                icon = model.extrudeMode.symbol; help = model.extrudeMode.help
                modes = ExtrudeMode.allCases.map { mode in
                    GroupTool(id: mode.rawValue, title: mode.shortTitle, icon: mode.symbol, help: mode.help,
                              active: model.extrudeMode == mode) { model.chooseExtrudeMode(mode) }
                }
            } else if tool == .printShape {  // a list by name: the shapes have nothing to do with each other
                modes = PrintShapeFeature.Style.shapes.map { style in
                    GroupTool(id: style.rawValue, title: style.title, icon: style.symbol, help: style.help,
                              active: model.pendingTool == .printShape && model.printShapeStyle == style) { model.startPrintShape(style) }
                }
                #if os(macOS)
                modes.append(GroupTool(id: "bedEdge", title: "Bed Edge Bevel", icon: "bed-edge",
                                       help: "Bevel the edge that stands on the bed, where the first layers are pressed wide", enabled: model.mayBevelBedEdge) { model.bevelBedEdge() })
                #endif
            }
            return GroupTool(id: tool.id, title: tool.rawValue, icon: icon, help: help, shortcut: Shortcuts.label(.tool(tool)),
                             active: model.pendingTool == tool && !(tool == .printShape && model.printShapeStyle.isMount), modes: modes, modesAsMenu: tool == .printShape, opensModes: tool == .printShape,
                             menu: tool == .hole ? AnyView(holePresets) : nil,
                             arrowHelp: tool == .hole ? "Ready-made holes for screws, heat-set inserts and magnets" : tool == .printShape ? "Choose the shape" : nil) { model.run(tool) }
        } + more, holdsOut: holdsOut)
    }

    /// The row split into its sections, one native toolbar group each: the Sketch button, then Create, Shapes, Modify, Construct,
    /// Inspect. Narrow windows trim each group (or fold all into one menu) as the ribbon did.
    var sections: [ToolSection] {
        switch layout {
        case .single:
            return [ToolSection("solo") { SoloTool(tool: solo) },
                    ToolSection("all", systemBackground: true) { ToolsMenu(groups: groups) }]
        case .trimmed, .named:
            return [ToolSection("solo") { SoloTool(tool: solo) }]
                + groups.sections(layout)
        }
    }
}

/// Opens the ready-made part the toolbar's button asked for, as a part of its own.
private struct ReadyMadeOpener: View {
    let model: DocumentModel
    @Environment(\.newDocument) private var newDocument

    var body: some View {
        Color.clear.onChange(of: model.wantedPart) { _, part in
            guard let part else { return }
            model.wantedPart = nil
            PartWindows.open { newDocument { CADFile(document: part.document) } }
        }
    }
}

/// One section of a workspace's tools, shown as its own group in the window's native toolbar.
struct ToolSection: Identifiable {
    let id: String
    let view: AnyView
    /// A control with a capsule of its own (the segmented quality picker): no toolbar glass behind it.
    var ownBackground = false
    /// A control the system dresses itself (a menu, a prominent button): it keeps the toolbar's own glass.
    var systemBackground = false
    /// A group of pinned tools, which gives some up in a narrow window.
    var isGroup = false
}

/// The window's native toolbar: each section of tools is its own item, so the system draws each as a group of its own (a glass
/// capsule on macOS 26). Fixed slots, because a toolbar builder takes `ForEach` only from macOS 27.
struct SectionedToolbar: ToolbarContent {
    let sections: [ToolSection]
    /// Whether Finish Sketch keeps its title (dropped on a narrow window).
    var titled = true

    var body: some ToolbarContent {
        // With no tools (Mold before a body is chosen) an empty middle keeps Undo at the right, where it always is.
        if sections.isEmpty {
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
            }
        }
        slot(0); gap(1); slot(1); gap(2); slot(2); gap(3); slot(3); gap(4); slot(4); gap(5); slot(5); gap(6); slot(6); gap(7); slot(7)
        gap(8); slot(8); gap(9); slot(9)  // Mold has up to nine groups
    }

    @ToolbarContentBuilder private func slot(_ i: Int) -> some ToolbarContent {
        if i < sections.count {
            if !sections[i].systemBackground, #available(macOS 26.0, *) {
                item(i).sharedBackgroundVisibility(.hidden)
            } else {
                item(i)
            }
        }
    }

    private func item(_ i: Int) -> some ToolbarContent {
        ToolbarItem(id: sections[i].id, placement: .principal) {
            Self.content(sections[i], titled: titled)
        }
    }

    /// What a section shows in the toolbar: on macOS 26 in a glass capsule of the app's own (`chromeGroup`), not the system's,
    /// whose padding differs from group to group and left the highlights touching an edge or off-centre.
    @MainActor @ViewBuilder static func content(_ section: ToolSection, titled: Bool = true) -> some View {
        let view = section.view
            .environment(\.toolGroupInline, true)  // no group names: each group is its own capsule
            .environment(\.toolTitles, titled)
        if section.ownBackground || section.systemBackground {
            view
        } else if #available(macOS 26.0, *) {
            view.chromeGroup()
        } else {
            view
        }
    }

    /// The room between two groups: on macOS 26 a fixed spacer, so each group is a glass capsule of its own.
    @ToolbarContentBuilder private func gap(_ i: Int) -> some ToolbarContent {
        if i < sections.count, #available(macOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .principal)
        }
    }
}

/// Editor for the dimension just created or clicked, shown in a popover on its label.
struct DimensionEditor: View {
    let model: DocumentModel
    let session: SketchSession
    let dimensionID: EntityID
    var onDone: () -> Void = {}
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.labelGap) {
            HStack(spacing: DS.Spacing.controlGap) {
                TextField("Value or expression", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .frame(width: 180)
                    .focused($focused)
                    .numericEntry()
                    .completesParameters(model, focused: focused)
                    .arrowNudges($draft)
                    .onSubmit { submit() }
                    .onChange(of: draft) { session.message = nil }  // an old complaint isn't about this text
                    .platformExit(onDone)
                Button("Set") { submit(unlessClicked: true) }
                    .keyboardShortcut(.defaultAction)
                Button { remove() } label: { Image(systemName: "trash") }
                    .help("Delete this dimension; the sketch keeps its size but can change again")
            }
            if let direction = session.distanceDirection(of: dimensionID) {
                SegmentedPicker(selection: Binding(get: { direction }, set: { d in
                    model.sketchCommand { $0.setDistanceDirection(dimensionID, d) }
                }), label: "Direction") { $0.rawValue }
                .help("Straight between the points, or only the horizontal or vertical part of it")
            }
            if let message = session.message {
                Text(message).font(.caption).foregroundStyle(.red)
            } else {
                Text("For example 25 mm, 1 in, 30 deg or width / 2").font(.caption).foregroundStyle(.secondary)
            }
            // A plain value can become a parameter in one click: the field then holds its name.
            if DocumentModel.parameterSeed(from: draft, fallback: draftUnit) != nil {
                Button { addAsParameter() } label: { Label("Add as parameter", systemImage: "plus.circle") }
                    .buttonStyle(.borderless)
                    .help("Make this value a parameter, named for you, and use it here. Rename it in the Parameters list.")
            }
        }
        .padding(DS.Spacing.space5)
        .onAppear(perform: load)
        .onChange(of: dimensionID) { load() }
    }

    private func load() {
        draft = session.sketch.dimensions.first { $0.id == dimensionID }?.expression ?? ""
        focused = true
    }

    /// Return or Set: completes a half-typed name first, otherwise sets the dimension.
    private func submit(unlessClicked: Bool = false) {
        if ParameterCompleter.shared.complete(&draft, unlessClicked: unlessClicked) { focused = true } else { commit() }
    }

    /// An angle's unit is deg, anything else mm, for a bare number.
    private var draftUnit: UnitKind {
        let current = session.sketch.dimensions.first { $0.id == dimensionID }?.expression ?? ""
        return current.contains("deg") || current.contains("°") || current.contains("rad") ? .angle : .length
    }

    private func addAsParameter() {
        guard let name = model.addParameter(from: draft, named: draftUnit == .angle ? "angle" : "size", fallback: draftUnit) else { return }
        draft = name
        commit()
    }

    private func remove() {
        let id = dimensionID
        model.sketchCommand { $0.deleteDimension(id) }
        onDone()
    }

    private func commit() {
        let id = dimensionID, text = draft
        model.sketchCommand { $0.setDimension(id, expression: text) }
        if session.editingDimension == nil { onDone() }
    }
}

/// Asks for the factor of Scale, and applies it to the selection (or the whole sketch). Move
/// has the manipulator in the viewport instead.
struct TransformPopover: View {
    let model: DocumentModel
    let session: SketchSession
    let tool: SketchTransformTool
    @State private var factor = "2"
    @State private var pivot = TransformPivot.selection
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.labelGap) {
            Text(tool.rawValue).font(.headline)
            field("Factor", $factor, focus: true)
            pivotPicker
            HStack {
                Text("Works on \(session.transformTargetDescription).").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(tool.rawValue) { submit(unlessClicked: true) }
                    .keyboardShortcut(.defaultAction)
            }
            if let message = session.message { Text(message).font(.caption).foregroundStyle(.red).frame(width: 240, alignment: .leading) }
        }
        .padding(DS.Spacing.space6)
        .onAppear { focused = true }
    }

    private func field(_ title: String, _ text: Binding<String>, focus: Bool = false) -> some View {
        LabeledContent(title) {
            let box = TextField(title, text: text)
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .frame(width: 140)
                .numericEntry()
                .completesParameters(model, focused: focus && focused)
                .arrowNudges(text)
                .onSubmit { submit() }
            if focus { box.focused($focused) } else { box }
        }
    }

    private var pivotPicker: some View {
        Picker("About", selection: $pivot) {
            ForEach(TransformPivot.allCases) { Text($0.rawValue).tag($0) }
        }
    }

    /// Return or the button: completes a half-typed name first, otherwise applies the factor.
    private func submit(unlessClicked: Bool = false) {
        if ParameterCompleter.shared.complete(&factor, unlessClicked: unlessClicked) { focused = true } else { commit() }
    }

    private func commit() {
        let (factor, pivot) = (factor, pivot)
        model.sketchCommand { $0.scaleSelection(factor: factor, about: pivot) }
    }
}


#if os(macOS)
/// The unlink prompt and the alert of a document window. Kept apart from the window's body, whose modifier
/// chain is too long for the compiler to type-check in one piece.
private struct DocumentDialogs: ViewModifier {
    let model: DocumentModel

    private var unlinkTitle: String {
        guard let p = model.unlinkPrompt else { return "" }
        return "Replace \(p.expression) with \(p.valueText)?"
    }

    /// Dismissing the unlink prompt keeps the expression.
    private var unlinkShown: Binding<Bool> {
        Binding(get: { model.unlinkPrompt != nil }, set: { if !$0 { model.resolveUnlink(useValue: false) } })
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(unlinkTitle, isPresented: unlinkShown, presenting: model.unlinkPrompt) { p in
                Button("Use \(p.valueText)") { model.resolveUnlink(useValue: true) }
                Button("Keep \(p.expression)", role: .cancel) { model.resolveUnlink(useValue: false) }
            } message: { p in
                Text("This size comes from the expression “\(p.expression)”. Using the dragged value replaces it with a fixed number, so it will no longer follow your parameters.")
            }
            .background { ReadyMadeOpener(model: model) }
            .sheet(isPresented: Binding(get: { model.showExportImage }, set: { model.showExportImage = $0 })) {
                ExportImageDialog(model: model)
            }
            .sheet(isPresented: Binding(get: { model.showDrawing }, set: { model.showDrawing = $0 })) {
                DrawingDialog(model: model)
            }
            .sheet(isPresented: Binding(get: { model.showPhotoOutline }, set: { model.showPhotoOutline = $0 })) {
                if let session = model.photoOutline { PhotoOutlineDialog(model: model, session: session) }
            }
            .okMessage(model.alert?.title ?? "", model.alert?.message) { model.alert = nil }
            .background { Color.clear.stepTroubleMessage(model) }  // on a view of its own: one view shows one message
    }
}
#endif

extension View {
    /// Shift-Tab in a text field reaches the Mac's text editor as a command of its own, not as a key press; the iPad delivers it as a key press.
    @ViewBuilder func platformBacktab(_ action: @escaping () -> Void) -> some View {
        #if os(macOS)
        onCommand(#selector(NSResponder.insertBacktab(_:)), perform: action)
        #else
        self
        #endif
    }
}

extension View {
    /// Escape (or Exit) in a field: the Mac's exit command; the iPad's Escape key.
    @ViewBuilder func platformExit(_ action: @escaping () -> Void) -> some View {
        #if os(macOS)
        onExitCommand(perform: action)
        #else
        onKeyPress(.escape) { action(); return .handled }
        #endif
    }

    /// The Mac's up-down resize pointer over a panel's edge while it can be resized.
    @ViewBuilder func platformRowResizePointer(_ resizable: Bool) -> some View {
        #if os(macOS)
        pointerStyle(resizable ? .rowResize : nil)
        #else
        self
        #endif
    }

    /// The Mac's left-right resize pointer over a scrub handle; the iPad has none.
    @ViewBuilder func platformColumnResizePointer() -> some View {
        #if os(macOS)
        pointerStyle(.columnResize)
        #else
        self
        #endif
    }
}

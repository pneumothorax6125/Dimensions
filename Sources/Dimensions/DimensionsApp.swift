// Dimensions — a small parametric CAD tool for macOS.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import SwiftUI

/// Lets AppKit code open SwiftUI windows once a view has captured the action.
@MainActor
enum AppWindows {
    static let settingsID = "settings"
    static var openWindow: OpenWindowAction?
}

@main
struct DimensionsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        SettingsMigration.run()  // once: the settings saved while Dimensions still had SimplMaker's bundle id
        ToolPins.adoptNewDefaults()  // once: toolbar groups still as they came get the buttons added since
        // Lets `swift run Dimensions` show a normal, focusable app without an .app bundle.
        // (Use scripts/bundle-app.sh or Xcode for the full document experience.)
        NSApplication.shared.setActivationPolicy(.regular)
        // A document app that starts with no window to restore shows the system's Open panel (with a New Document button) instead of an
        // empty part, on launch and when the Dock icon is clicked with no window open. The Start page is the way in, so an empty part opens.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
        _ = ParameterCompleter.shared  // starts listening to the number fields
    }

    var body: some Scene {
        // The first part of a launch (nothing else open) is the Start page's; a part made while others are open (⌘N, a new tab) is made on
        // purpose and opens in Design.
        DocumentGroup(newDocument: { CADFile(startsInDesign: OpenParts.any, importing: OpenedFiles.nextModel()) }) { configuration in
            ContentView(file: configuration.document, fileURL: configuration.fileURL)
                .frame(minWidth: 1080, minHeight: 560)  // room for the default toolbar row (every Modify tool pinned)
                .background(WindowSizeMemory())
        }
        .commands { DimensionsCommands() }

        // An ordinary window rather than a Settings scene, whose window SwiftUI keeps from being resized.
        // The "Settings…" item (⌘,) is in DimensionsCommands.
        Window("Settings", id: AppWindows.settingsID) {
            SettingsView().modifier(AccentScope())
        }
        .windowResizability(.contentSize)
        .commandsRemoved()  // Settings… (⌘,) opens it; no second entry in the Window menu
        .defaultPosition(.center)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])  // or SwiftUI opens this window too when a file is opened from Finder
    }
}

/// Launch behaviour of the app: what it does when it starts and when it quits.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.shared.start()
        RenameDocument.shared.start()
        SavedByHand.shared.start()
        Telemetry.start()
        PrinterLink.shared.startIfSetUp()  // only when the user has connected one in Print ▸ Prints & Spools
        if AIFeature.isAvailable { AIConnection.shared.startIfEnabled() }  // only when the user has turned it on in Settings ▸ AI
    }

    /// A rebuild still inside the geometry kernel when the process exits crashes it (the kernel's static
    /// destructors run under it), so the quit waits for the rebuild, up to a limit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        StartAfterLastClose.quitting = true
        guard KernelActivity.shared.beginQuit() else { return .terminateNow }
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(20)
            while KernelActivity.shared.isBusy, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if AIFeature.isAvailable { AIConnection.shared.stop() }  // closes the connections and marks the connection file as not running
    }

    /// Files from Finder or the Dock, STEP and STL among them (the system alone would only open parts).
    func application(_ application: NSApplication, open urls: [URL]) { OpenedFiles.open(urls) }

    /// File ▸ Open… (⌘O). The delegate is asked before the document controller, whose panel offers parts only.
    @objc func openDocument(_ sender: Any?) { OpenedFiles.choose() }

    /// An empty part at launch, which opens on the Start page.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { true }

    /// Clicking the Dock icon with no windows open makes an empty part, the same.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool { true }
}

/// Menu commands. They act on the frontmost document window through a focused value.
struct DimensionsCommands: Commands {
    @FocusedValue(\.documentModel) private var model
    @FocusedValue(\.tutorialGuide) private var guide
    @Environment(\.newDocument) private var newDocument
    @Environment(\.openWindow) private var openWindow
    private var updater = Updater.shared
    private var shortcuts = ShortcutStore.shared  // the menus show the user's shortcuts
    @AppStorage(Preferences.showConstraints) private var showConstraints = true
    @AppStorage(Preferences.snapToGrid) private var snapToGrid = true
    @AppStorage(Preferences.showGrid) private var showGrid = true
    @AppStorage(Preferences.showAxes) private var showAxes = true
    @AppStorage(Preferences.studioLook) private var studioLook = true

    var body: some Commands {
        let _ = shortcuts.watch()
        // File → New (⌘N) makes a part as a tab of the front window, like the other ways to open one.
        CommandGroup(replacing: .newItem) {
            Button("New") {
                // A part that is only a Start page is a launcher: the new part takes its place.
                if let model, model.workspace == .start, model.document.features.isEmpty {
                    model.setWorkspace(.design)
                } else {
                    PartWindows.open { NSDocumentController.shared.newDocument(nil) }
                }
            }
            .keyboardShortcut("n")
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: AppWindows.settingsID) }
                .keyboardShortcut(",")
        }
        CommandGroup(replacing: .appInfo) {
            Button("About Dimensions") { AboutPanel.show() }
            if updater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
            }
        }
        CommandGroup(replacing: .help) {
            Button(guide?.canResume == true ? "Resume Tutorial: Desk Organizer" : "Tutorial: Make a Desk Organizer") { startTutorial() }
            Divider()
            Button("SimplMaker Docs (the original app)") { NSWorkspace.shared.open(URL(string: "https://simplmaker.com/docs/")!) }
            Button("Video Tutorials on YouTube") { NSWorkspace.shared.open(HelpLinks.videos) }
            Divider()
            // Was a button in the title bar; the window has no title row now (the ribbon is its top band).
            Button(HelpLinks.supportTitle) { NSWorkspace.shared.open(SupportButton.url) }
        }
        CommandGroup(before: .saveItem) {
            Menu("Open Example Parts") {
                Button("Plate with Holes, Fillets and a Chamfer") { PartWindows.open { newDocument { CADFile(document: .demo()) } } }
                    .shortcut(.exampleParts)
                Button("Bracket Profile (try the sketch solver)") { PartWindows.open { newDocument { CADFile(document: .bracketProfileDemo()) } } }
                Button("Constraints Sampler (drag the points)") { PartWindows.open { newDocument { CADFile(document: .constraintsSamplerDemo()) } } }
                Button("Bracket with Ribs") { PartWindows.open { newDocument { CADFile(document: .ribDemo()) } } }
                Button("Flanged Pipe on a Manifold (advanced)") { PartWindows.open { newDocument { CADFile(document: .manifoldDemo()) } } }
            }
            Divider()
        }
        CommandGroup(after: .saveItem) {
            Button("Rename…") { RenameDocument.shared.rename() }
                .shortcut(.rename)
                .disabled(model?.fileURL == nil)  // there is no file to rename until it is saved
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { EditCommands.cut() }
                .keyboardShortcut("x")
            Button("Copy") { EditCommands.copy(model) }
                .keyboardShortcut("c")
            Button("Paste") { EditCommands.paste(model) }
                .keyboardShortcut("v")
            Button("Paste as Linked Part") { EditCommands.pasteLinked(model) }
                .disabled(model == nil || model?.sketchSession != nil)
            // Replacing the pasteboard group drops the system's Delete, so it is put back. A bare ⌫ is handed back to a text
            // field or the sketch (LetterShortcut), so typing and sketching keep their own ⌫.
            Button("Delete") { EditCommands.delete(model) }
                .keyboardShortcut(.delete, modifiers: [])
            Divider()
            Button("Select All") { EditCommands.send("selectAll:") }
                .keyboardShortcut("a")
        }
        CommandGroup(before: .windowList) {
            Button("Start") { model?.setWorkspace(.start) }
                .shortcut(.startPage)
                .disabled(model == nil)
            // The workspace button's column, with its keys (Sketch is in the Sketch menu, with ⌘2), then Split.
            ForEach(Workspace.inWindowMenu, id: \.self) { workspace in
                Button(workspace.rawValue) { model?.setWorkspace(workspace) }
                    .shortcut(.workspace(workspace))
                    .disabled(model == nil)
            }
            Divider()
        }
        CommandGroup(after: .importExport) {
            Menu("Import") {
                Button("STEP…") { model?.importSTEP() }
                    .shortcut(.importSTEP)
                Button("STL or 3MF…") { model?.importSTL() }
                Button("SVG as Sketch…") { model?.importSVG() }
                Button("DXF as Sketch…") { model?.importDXF() }
                Button("Outline From Photo…") { model?.openPhotoOutline() }
                Divider()
                Button("Linked Part…") { model?.insertLinkedPart() }
            }
            .disabled(model == nil)
            Button("Update Linked Parts") { if let model { Task { await model.updateLinkedParts() } } }
                .disabled(model?.changedOriginals.isEmpty ?? true)
            Divider()
            Button("Export…") { model?.exportWithDialog() }
                .shortcut(.export)
                .disabled(model == nil)
            Button("Open in Bambu Studio") { model?.openInSlicer() }.disabled(model == nil)
            Button("Open in OrcaSlicer") { model?.openInSlicer(.orca) }.disabled(model == nil)
            Menu("New Ready-Made Part") {
                ForEach(ReadyMadePart.allCases) { part in
                    Button(part.title) { PartWindows.open { newDocument { CADFile(document: part.document) } } }
                }
            }
            Button("New Fit Test") { PartWindows.open { newDocument { CADFile(document: .fitTest()) } } }
            Menu("New Bolt Fit Test") {
                ForEach(BoltSize.all) { size in
                    Button(size.name) { PartWindows.open { newDocument { CADFile(document: .boltFitTest(size)) } } }
                }
            }
            Button("Test Piece…") { model?.startFitPiece() }.disabled(model?.printBodies.isEmpty ?? true)
            Button("Export Picture…") { model?.exportImageWithDialog() }.disabled(model == nil)
            Button("Drawing With Sizes…") { model?.openDrawing() }.disabled(model == nil)
            Button("Assembly Page…") { model?.saveAssemblyPage() }.disabled(model?.printBodies.isEmpty ?? true)
        }
        CommandGroup(before: .toolbar) {
            Button("Command Palette…") { model?.showPalette.toggle() }
                .shortcut(.palette)
                .disabled(model == nil)
            Divider()
            Button("Fit All") { LetterShortcut.perform(model) { model?.fitView() } }
                .shortcut(.fitAll)
            Menu("Standard Views") {
                ForEach(StandardView.allCases) { v in
                    Button(v.title) { LetterShortcut.perform(model) { model?.show(v) } }.shortcut(.view(v))
                }
            }
            Toggle("Orthographic Projection", isOn: Binding(get: { model?.orthographic ?? false },
                                                            set: { model?.orthographic = $0 }))
                .shortcut(.orthographic)
            Picker("Visual Style", selection: Binding(get: { model?.visualStyle ?? .standard },
                                                      set: { model?.visualStyle = $0 })) {
                ForEach(VisualStyle.allCases) { style in
                    Text(style.title).tag(style)
                    if style == .shadedWithVisibleEdges { Divider() }  // shaded styles, then wireframe ones
                }
            }
            .disabled(model == nil)
            Toggle("Studio Light", isOn: $studioLook)
            Toggle("FDM 3D Print Preview", isOn: Binding(get: { model?.printPreview ?? false },
                                                         set: { model?.setPrintPreview($0) }))
                .disabled(model == nil || !(model?.visualStyle.isShaded ?? true))
            Toggle("Check for Printing", isOn: Binding(get: { model?.showPrintCheck ?? false },
                                                       set: { model?.showPrintCheck = $0 }))
                .disabled(model == nil)
            Toggle("Strength", isOn: Binding(get: { model?.strengthOpen ?? false },
                                             set: { on in on ? model?.openTest(.strength) : model?.setWorkspace(.design) }))
                .disabled(model == nil)
            Toggle("Motion", isOn: Binding(get: { model?.motionOpen ?? false },
                                           set: { on in on ? model?.openTest(.motion) : model?.setWorkspace(.design) }))
                .disabled(model == nil)
            Toggle("Render", isOn: Binding(get: { model?.renderView ?? false },
                                           set: { model?.setRenderView($0) }))
                .disabled(model == nil)
            Toggle("Render Options", isOn: Binding(get: { model?.showRenderOptions ?? false },
                                                   set: { model?.showRenderOptions = $0 }))
                .disabled(model == nil || !(model?.renderView ?? false))
            Toggle("Turntable", isOn: Binding(get: { model?.renderSpinning ?? false },
                                              set: { model?.renderSpinning = $0 }))
                .disabled(model == nil || !(model?.renderView ?? false))
            Toggle("Section Analysis", isOn: Binding(get: { model?.sectionActive ?? false },
                                                     set: { model?.setSectionAnalysis($0) }))
                .disabled(model == nil)
            Toggle("Exploded View", isOn: Binding(get: { model?.explodeOn ?? false },
                                                  set: { model?.setExplodedView($0) }))
                .disabled(model == nil)
            Divider()
            Toggle("Show Grid", isOn: Binding(
                get: { model?.hasOwnGridSetting == true ? (model?.workspaceShowsGrid ?? false) : showGrid },
                set: { if let model, model.hasOwnGridSetting { model.workspaceShowsGrid = $0 } else { showGrid = $0 } }))
                .shortcut(.showGrid)
            Toggle("Show Axes", isOn: $showAxes)
                .shortcut(.showAxes)
            Toggle("Show Constraints", isOn: $showConstraints)
                .shortcut(.showConstraints)
            Toggle("Snap to Grid", isOn: $snapToGrid)
                .shortcut(.snapToGrid)
            Divider()
            Button((model?.showSidebar ?? true) ? "Hide Browser" : "Show Browser") { LetterShortcut.perform(model) { model?.showSidebar.toggle() } }
                .shortcut(.browser)
            Button((model?.showTimeline ?? true) ? "Hide Timeline" : "Show Timeline") { LetterShortcut.perform(model) { model?.showTimeline.toggle() } }
                .shortcut(.timeline)
            Button((model?.showPrinterBed ?? false) ? "Hide Printer Bed" : "Show Printer Bed") { model?.togglePrinterBed() }
                .disabled(model == nil)
            Button((model?.showBedTop ?? true) ? "Hide Build Volume Top" : "Show Build Volume Top") { model?.showBedTop.toggle() }
                .disabled(!(model?.printerBedShown ?? false))
            Menu("Compare Size With") {
                ForEach(SizeObject.allCases) { object in
                    Toggle(object.title, isOn: Binding(get: { model?.showsSizeObject(object) ?? false }, set: { model?.setSizeObject(object, $0) }))
                }
            }
            .disabled(model == nil)
            Button((model?.showInspector ?? true) ? "Hide Inspector" : "Show Inspector") { LetterShortcut.perform(model) { model?.showInspector.toggle() } }
                .shortcut(.inspector)
            Button((model?.uiHidden ?? false) ? "Show UI" : "Hide UI") { model?.toggleUIHidden() }
                .shortcut(.hideUI)
                .disabled(model == nil)
            Button((model?.showAppearance ?? false) ? "Hide Colour & Filament" : "Show Colour & Filament") {
                LetterShortcut.perform(model) { model?.toggleAppearance() }
            }
            .shortcut(.appearance)
            .disabled(!(model?.canColour ?? false))  // sketching, the key belongs to the sketch tools (A draws an arc)
            Divider()
        }
        CommandMenu("Sketch") {
            Button("New Sketch…") {
                LetterShortcut.perform(model) {
                    guard let model else { return }
                    if model.workspace != .design { model.setWorkspace(.design) }  // a sketch is made in Design, from any workspace
                    if model.sketchSession == nil { model.startSketch() }
                }
            }
                .shortcut(.newSketch)
                .disabled(model == nil)
            Menu("New Sketch On") {
                ForEach(OriginPlane.allCases, id: \.rawValue) { plane in
                    Button(plane.label) { model?.beginSketch(on: plane.planeRef) }
                }
                Button("Selected Face") { if let p = model?.selectedFacePlane { model?.beginSketch(on: p) } }
                    .disabled(model?.selectedFacePlane == nil)
            }
            .disabled(model == nil)
            // The drawing tools only appear while a sketch is being edited.
            if model?.sketchSession != nil {
                Divider()
                ForEach(SketchTool.allCases) { tool in
                    Button(tool.menuTitle) { model?.setSketchTool(tool) }
                }
                Button("Offset Selection…") { model?.beginSketchOffset() }
                    .disabled(!(model?.sketchSession?.canOffset ?? false))
                ForEach(SketchTransformTool.allCases) { tool in
                    Button(tool == .scale ? "Scale Selection…" : tool == .pattern ? "Pattern Selection" : "\(tool.rawValue) Selection") { model?.beginSketchTransform(tool) }
                        .disabled(!((tool == .pattern ? model?.sketchSession?.canPattern : tool == .mirror ? model?.sketchSession?.canMirror : model?.sketchSession?.canTransform) ?? false))
                }
                Divider()
                Toggle("Slice View", isOn: Binding(get: { model?.sketchSlice ?? false }, set: { model?.sketchSlice = $0 }))
                Button("Finish Sketch") { LetterShortcut.perform(model) { model?.finishSketch() } }
                    .shortcut(.finishSketch)
            }
        }
        CommandMenu("Create") {
            ForEach(DesignTool.shapes) { tool in toolItem(tool) }
            Divider()
            ForEach(DesignTool.primitives) { tool in toolItem(tool) }
            Divider()
            toolItem(.plane, title: "Construction Plane")
            toolItem(.planeAtAngle, title: "Construction Plane at Angle")
            toolItem(.planeAlongPath, title: "Construction Plane Along Path")
            toolItem(.canvas, title: DesignTool.canvasMenuTitle)
            Divider()
            Button("Rebuild") { LetterShortcut.perform(model) { model?.regenerate() } }
                .shortcut(.rebuild)
                .disabled(model == nil)
        }
        CommandMenu("Modify") {
            ForEach(DesignTool.modifiers) { tool in toolItem(tool) }
            Divider()
            toolItem(.mirror)
            toolItem(.pattern)
        }
        CommandMenu("Inspect") {
            ForEach(DesignTool.inspect) { tool in toolItem(tool) }
        }
    }

    /// Help ▸ Tutorial: brings back one that was closed, starts in the empty part in front, or opens a new part for it.
    private func startTutorial() {
        if let guide, let model {
            if guide.isActive { return }
            if guide.canResume || (model.document.features.isEmpty && model.document.parameters.isEmpty) {
                guide.start()
                return
            }
        }
        PartWindows.open { newDocument { CADFile(tutorial: true) } }
    }

    /// A Create or Modify tool, with its shortcut (by default a single letter: E for Extrude, F for Fillet...).
    private func toolItem(_ tool: DesignTool, title: String? = nil) -> some View {
        Button(title ?? tool.rawValue) { LetterShortcut.perform(model) { model?.run(tool) } }
            .shortcut(.tool(tool))
            .disabled(model == nil)
    }
}

extension EditCommands {
    /// Edit ▸ Delete. A bare ⌫ goes back to the text field being typed in, or to the sketch, which have their own ⌫. Chosen
    /// from the menu it is `delete:` down the responder chain (the viewport takes it while sketching, as ⌫); with nobody to
    /// take it, what is selected in an open sketch or the selected step still goes.
    @MainActor static func delete(_ model: DocumentModel?) {
        LetterShortcut.perform(model) {
            if NSApp.sendAction(#selector(NSText.delete(_:)), to: nil, from: nil) { return }
            if model?.deleteSelected() != true { NSSound.beep() }
        }
    }
}

/// Menu items whose shortcut is a plain key, the way CAD tools work (E extrude, A appearance); the
/// user can give any command one. A menu shortcut sees the key before the view with focus does, so
/// the key is handed back where it belongs instead: to a text field being typed in, to a sheet or
/// alert, and while sketching to the sketch, whose tools use the same letters (A arc, E extend,
/// F round corner). Shortcuts with ⌘, ⌃ or ⌥ always run the command.
@MainActor
enum LetterShortcut {
    /// True while a key is being handed back to the view that had it. If nobody there wants it (a letter the sketch
    /// has no tool for, or a list that ignores it), it climbs to the window, which offers it to the menu again,
    /// which hands it back again: for ever. So a key that comes round a second time is dropped.
    static var handingBack = false

    static func perform(_ model: DocumentModel?, _ action: () -> Void) {
        if handingBack { return }
        if let event = NSApp.currentEvent, event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           let window = NSApp.keyWindow, let responder = window.firstResponder,
           responder is NSText || model?.sketchSession != nil || window.sheetParent != nil || window.attachedSheet != nil {
            handingBack = true
            defer { handingBack = false }
            responder.keyDown(with: event)
            return
        }
        action()
    }
}

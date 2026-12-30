// The command palette (⌘K): type a few letters of anything the menus and toolbar can do, or of a feature in the
// part, and press Return. The commands are the ones the menus run; this is only another way to reach them.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI

/// One thing the palette can do.
struct PaletteItem: Identifiable {
    let id: String
    let title: String
    /// Where it lives in the menus ("Create", "View"), shown after the title and searched too.
    let group: String
    /// Words that find it besides its title ("fillet" for "Round Corner").
    var keywords = ""
    /// Its shortcut as the menus show it, or its state ("On").
    var detail: String?
    let perform: @MainActor () -> Void
}

enum PaletteSearch {
    /// The items that match every word of the query, best first. An empty query lists everything in its given order.
    /// A word scores most when the title starts with it, then when a word of the title does, then when it is inside the
    /// title; letters in order (`xtr` for Extrude) score least. The group and keywords count for less than the title.
    static func rank(_ query: String, _ items: [PaletteItem]) -> [PaletteItem] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return items }
        var scored: [(item: PaletteItem, score: Int, order: Int)] = []
        for (order, item) in items.enumerated() {
            let title = item.title.lowercased()
            var total = 0
            var matchedAll = true
            for word in words {
                let s = score(word, title: title, other: (item.group + " " + item.keywords).lowercased())
                if s == 0 { matchedAll = false; break }
                total += s
            }
            if matchedAll { scored.append((item, total - title.count / 4, order)) }
        }
        return scored.sorted { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }.map(\.item)
    }

    private static func score(_ word: String, title: String, other: String) -> Int {
        if title.hasPrefix(word) { return 100 }
        let titleWords = title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if titleWords.contains(where: { $0.hasPrefix(word) }) { return 80 }
        if title.contains(word) { return 50 }
        let otherWords = other.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        if otherWords.contains(where: { $0.hasPrefix(word) }) { return 30 }
        if other.contains(word) { return 15 }
        if word.count >= 2, isSubsequence(word, of: title) { return 10 }
        return 0
    }

    private static func isSubsequence(_ word: String, of text: String) -> Bool {
        var rest = word[...]
        for ch in text where ch == rest.first { rest = rest.dropFirst(); if rest.isEmpty { return true } }
        return rest.isEmpty
    }
}

extension DocumentModel {
    /// Everything the palette offers for this part right now: the tools that fit what the user is doing, the view and file
    /// commands, and "Edit" for each feature. `open` opens a ready-made part, which only a view can do; without it those are left out.
    func paletteItems(open: (@MainActor (CADDocument) -> Void)? = nil) -> [PaletteItem] {
        var items: [PaletteItem] = []
        func add(_ title: String, _ group: String, keywords: String = "", shortcut: ShortcutCommand? = nil, detail: String? = nil,
                 _ perform: @escaping @MainActor () -> Void) {
            items.append(PaletteItem(id: "\(group).\(title)", title: title, group: group, keywords: keywords,
                                     detail: detail ?? shortcut.flatMap { Shortcuts.label($0) }, perform: perform))
        }
        let defaults = UserDefaults.standard
        func flag(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
        func flip(_ key: String) { defaults.set(!flag(key), forKey: key) }
        func state(_ on: Bool) -> String { on ? "On" : "Off" }

        if sketchSession != nil {
            for tool in SketchTool.allCases {
                add(tool.menuTitle, "Sketch", keywords: Self.paletteKeywords[tool.rawValue] ?? "",
                    shortcut: tool.family[0] == tool ? .sketch(tool) : nil) { self.setSketchTool(tool) }
            }
            for tool in SketchTransformTool.allCases {
                add(tool.rawValue, "Sketch", keywords: tool == .pattern ? "repeat copies row circle" : tool == .move ? "rotate turn" : "") { self.beginSketchTransform(tool) }
            }
            add("Offset", "Sketch", keywords: "parallel copy inset outline") { self.beginSketchOffset() }
            for constraint in ConstraintTool.allCases {
                add(constraint.rawValue, "Constrain", keywords: "constraint lock") {
                    guard let session = self.sketchSession else { return }
                    // Chosen by name with the wrong things selected: say what it takes.
                    if session.canApply(constraint) { self.sketchCommand { $0.apply(constraint) } } else { session.message = constraint.help; self.overlayRevision += 1 }
                }
            }
            add("Finish Sketch", "Sketch", keywords: "done exit close") { self.finishSketch() }
        } else {
            let groups: [(String, [DesignTool])] = [("Create", DesignTool.shapes + DesignTool.primitives + [.plane, .planeAtAngle, .planeAlongPath, .canvas]),
                                                    ("Modify", DesignTool.modifiers + [.mirror, .pattern]),
                                                    ("Inspect", DesignTool.inspect)]
            for (group, tools) in groups {
                for tool in tools {
                    add(tool.rawValue, group, keywords: Self.paletteKeywords[tool.rawValue] ?? "", shortcut: .tool(tool)) { self.run(tool) }
                }
            }
            for style in PrintShapeFeature.Style.allCases {
                add(style.title, style.isMount ? "Mounts" : "Print Shape", keywords: Self.paletteKeywords[style.title] ?? "") { self.startPrintShape(style) }
            }
            #if os(macOS)
            if mayBevelBedEdge { add("Bed Edge Bevel", "Print Shape", keywords: "elephant foot chamfer first layer") { self.bevelBedEdge() } }
            #endif
            add("New Sketch…", "Sketch", keywords: "draw") { self.startSketch() }
            for plane in OriginPlane.allCases {
                add("New Sketch on \(plane.label)", "Sketch", keywords: "draw plane " + ["xy top", "xz front", "yz right side"][plane.rawValue]) {
                    self.beginSketch(on: plane.planeRef)
                }
            }
        }

        for v in StandardView.allCases { add("\(v.title) View", "View", shortcut: .view(v)) { self.show(v) } }
        add("Fit All", "View", keywords: "zoom", shortcut: .fitAll) { self.fitView() }
        add("Orthographic Projection", "View", keywords: "perspective camera", shortcut: .orthographic, detail: state(orthographic)) { self.orthographic.toggle() }
        for object in SizeObject.allCases {
            add("Compare Size With \(object.title)", "View", keywords: "real life scale how big reference coin card battery can", detail: state(showsSizeObject(object))) {
                self.setSizeObject(object, !self.showsSizeObject(object))
            }
        }
        for style in VisualStyle.allCases { add("\(style.title) Style", "View", keywords: "visual wireframe shaded edges") { self.visualStyle = style } }
        let studio = UserDefaults.standard.object(forKey: Preferences.studioLook) as? Bool ?? true
        add(studio ? "Turn Off Studio Light" : "Turn On Studio Light", "View", keywords: "shine metal steel reflection shadow plain look") {
            UserDefaults.standard.set(!studio, forKey: Preferences.studioLook)
        }
        if visualStyle.isShaded {
            add("FDM 3D Print Preview", "View", keywords: "layers slicer", detail: state(printPreview)) { self.setPrintPreview(!self.printPreview) }
        }
        for w in Workspace.inWindowMenu {
            add("\(w.rawValue) Workspace", "Window", detail: state(workspace == w)) { self.setWorkspace(w) }
        }
        add("Show or Hide UI", "View", keywords: "panels toolbar clean", shortcut: .hideUI, detail: state(uiHidden)) { self.toggleUIHidden() }
        add("Render", "View", keywords: "shadows reflection picture", detail: state(renderView)) { self.setRenderView(!self.renderView) }
        #if os(macOS)
        if workspace == .print, !printBodies.isEmpty {
            add("This Side Down", "Print", keywords: "lay on bed orientation flip rotate face") { self.toggleSideDownPick() }
            add("Paint Faces", "Print", keywords: "colour color fuzzy skin rough iron smooth support blocker enforcer multicolour ams") { self.togglePaint(true) }
            add("Arrange the Plate", "Print", keywords: "move drag bed layout copies") { self.toggleArrangingPlate() }
        }
        if inlaySketch != nil {
            add("Colour Inlay", "Model", keywords: "two colours text label multicolour ams flat lettering") { self.makeInlay() }
        }
        if !printBodies.isEmpty {
            add("Test Piece", "Print", keywords: "fit spot tight loose clearance gap cut out small print try") { self.startFitPiece() }
        }
        #endif
        let picked = pickedBodies.filter { !document.isBoltPart($0) }
        if !picked.isEmpty {
            let on = picked.allSatisfy(isReference)
            add("For Reference Only", "Model", keywords: "mark real thing not printed ignore leave out", detail: state(on)) { self.setReference(picked, !on) }
        }
        add("Split to Print…", "View", keywords: "cut pieces printer build volume too big large connectors dowel pin dovetail magnet") { self.startSplit() }
        add("Make a Mold…", "View", keywords: "cast silicone resin two part halves") { self.startMold() }
        add("Section Analysis", "View", keywords: "cut slice", detail: state(sectionActive)) { self.setSectionAnalysis(!self.sectionActive) }
        add("Exploded View", "View", keywords: "assembly separate", detail: state(explodeOn)) { self.setExplodedView(!self.explodeOn) }
        add("Show Grid", "View", shortcut: .showGrid, detail: state(hasOwnGridSetting ? workspaceShowsGrid : flag(Preferences.showGrid))) {
            if self.hasOwnGridSetting { self.workspaceShowsGrid.toggle() } else { flip(Preferences.showGrid) }
        }
        add("Show Axes", "View", shortcut: .showAxes, detail: state(flag(Preferences.showAxes))) { flip(Preferences.showAxes) }
        add("Show Constraints", "View", detail: state(flag(Preferences.showConstraints))) { flip(Preferences.showConstraints) }
        add("Snap to Grid", "View", shortcut: .snapToGrid, detail: state(flag(Preferences.snapToGrid))) { flip(Preferences.snapToGrid) }
        add("Browser", "View", keywords: "sidebar show hide", shortcut: .browser, detail: state(showSidebar)) { self.showSidebar.toggle() }
        add("Timeline", "View", keywords: "history show hide", shortcut: .timeline, detail: state(showTimeline)) { self.showTimeline.toggle() }
        add("Printer Bed", "View", keywords: "show hide fit fits build volume plate printer size too big", detail: state(showPrinterBed)) {
            self.togglePrinterBed()
        }
        add("Build Volume Top", "View", keywords: "printer bed top layer ceiling height show hide", detail: state(showBedTop)) {
            self.showBedTop.toggle()
        }
        add("Inspector", "View", keywords: "properties show hide", shortcut: .inspector, detail: state(showInspector)) { self.showInspector.toggle() }

        add("Export…", "File", keywords: "save stl step 3mf print") { self.exportWithDialog() }
#if os(macOS)
        add("Open in Bambu Studio", "File", keywords: "print slicer 3mf send bambu lab") { self.openInSlicer() }
        add("Open in OrcaSlicer", "File", keywords: "print slicer 3mf send orca") { self.openInSlicer(.orca) }
        add("Check for Printing", "View", keywords: "print overhang support thin wall bed fits printer check", detail: state(showPrintCheck)) {
            self.showPrintCheck.toggle()
        }
        add("Strength", "View", keywords: "stress test load weight force break bend simulate fea heat map margin",
            detail: state(strengthOpen)) {
            self.openTest(.strength)
        }
        add("Motion", "View", keywords: "test move clash collision interference gap clearance latch cam track pin groove moving",
            detail: state(motionOpen)) {
            self.openTest(.motion)
        }
        if !bodies.isEmpty {
            add("Make It Move", "Test", keywords: "motion slide press button travel piece moving animate") { self.openTest(.motion); self.startMakingMove() }
        }
#endif
        if let open {
            for part in ReadyMadePart.allCases {
                add("New \(part.title)", "File", keywords: "ready made template storage drawer box grid extrusion profile corner") { open(part.document) }
            }
            add("New Fit Test", "File", keywords: "clearance gap peg slide tolerance print") { open(.fitTest()) }
            for size in BoltSize.all {
                add("New Bolt Fit Test \(size.name)", "File", keywords: "screw nut insert hole size press slip tolerance print") { open(.boltFitTest(size)) }
            }
        }
        add("Export Picture…", "File", keywords: "save image render screenshot png jpeg transparent") { self.exportImageWithDialog() }
        #if os(macOS)
        add("Drawing With Sizes…", "File", keywords: "pdf page paper print views front top side dimensions plan sheet technical blueprint") { self.openDrawing() }
        add("Assembly Page…", "File", keywords: "pdf hardware shopping list buy screws bolts nuts exploded instructions bom") { self.saveAssemblyPage() }
        #endif
        add("Import STEP…", "File", keywords: "open", shortcut: .importSTEP) { self.importSTEP() }
        add("Import STL or 3MF…", "File", keywords: "open mesh printables makerworld remix repair") { self.importSTL() }
        add("Import SVG as Sketch…", "File", keywords: "open drawing vector") { self.importSVG() }
        add("Import DXF as Sketch…", "File", keywords: "open drawing cad laser") { self.importDXF() }
        #if os(macOS)
        add("Import Outline From Photo…", "File", keywords: "picture image trace scan real object tool tray holder paper a4 sheet camera sketch") { self.openPhotoOutline() }
        add("Import Linked Part…", "File", keywords: "insert dimensions file reference assembly follow original derive") { self.insertLinkedPart() }
        if sketchSession == nil, Self.pasteboardHasBodies() {
            add("Paste as Linked Part", "Edit", keywords: "copy follow original reference") { Task { await self.pasteLinked() } }  // not by way of the menu, which gives way to the palette's own text field
        }
        if !changedOriginals.isEmpty {
            add("Update Linked Parts", "File", keywords: "original changed refresh new version") { Task { await self.updateLinkedParts() } }
        }
        #endif
        add("Rebuild", "Model", keywords: "regenerate refresh", shortcut: .rebuild) { self.regenerate() }
        #if os(macOS)
        if fileURL != nil { add("Rename…", "File", keywords: "name") { RenameDocument.shared.rename() } }
        #endif
        if let id = selectedFeature, let feature = document.features.first(where: { $0.id == id }), case .sketch = feature.kind {
            add("Export \(feature.name) as DXF…", "File", keywords: "laser cnc drawing") { self.exportDXF(sketch: id) }
            if canPutOnAnotherFace(id) {
                add("Put \(feature.name) on Another Face…", "Step", keywords: "sketch plane move") { self.putOnAnotherFace(id) }
            }
        }

        for feature in document.features {
            add("Edit \(feature.name)", "Step", keywords: "change open select") { self.editFeature(feature.id) }
        }
        return items
    }

    /// Other names people know a tool by.
    private static let paletteKeywords: [String: String] = [
        "Extrude": "pad boss push pull cut", "Revolve": "lathe spin", "Sweep": "rail path", "Loft": "blend",
        "Fillet": "round edge", "Chamfer": "bevel edge", "Hole": "drill bore countersink", "Shell": "hollow",
        "Thread": "screw bolt", "Add Bolt": "screw nut washer insert fastener",
        "Snap Lid": "box cover cap top click fit closure", "Hinge": "print in place joint pin fold door flap", "Screw Post": "standoff boss pillar m3 pilot hole mount board",
        "Teardrop Hole": "sideways horizontal", "Bridge Layer": "sacrificial counterbore", "Grip Grooves": "knurl texture knob", "Honeycomb": "lighten hexagon",
        "Lattice": "lighten triangle grid", "Living Hinge": "bend fold thin", "Buried Nut": "captive pocket trapped",
        "Snap Clip": "latch hook click catch", "Dovetail Rail": "slide joint tongue", "Dovetail Slot": "slide joint groove", "Keyhole Hanger": "hang wall screw picture",
        "NEMA 17 Motor": "stepper holes", "Fan": "cooling 30 40 60 80 120 mm vent", "VESA Holes": "monitor tv screen arm 75 100", "Tripod Nut": "camera 1/4 inch",
        "Action Camera Mount": "gopro prongs", "USB-C Opening": "port cutout plug socket charging", "Raspberry Pi Posts": "standoff board zero pico electronics",
        "ESP32 Holder": "board devkit supermini electronics", "Skådis Hooks": "ikea skadis pegboard wall", "Honeycomb Wall Plug": "hsw storage wall insert",
        "openGrid Snap": "wall grid",
        "Move": "translate rotate turn", "Scale": "resize", "Combine": "join union cut subtract merge",
        "Cut Body Apart": "split cut divide", "Lay on Floor": "flat orient print", "Mirror": "reflect symmetry", "Pattern": "array copies",
        "Measure": "distance ruler", "Canvas": "image picture reference", "Round Corner": "fillet", "Spline": "curve bezier",
        "Trim": "cut", "Extend": "lengthen", "Dimension": "size constraint", "Gear": "cog teeth",
    ]
}

/// The palette itself: a search field over a list, floating near the top of the window.
struct CommandPaletteView: View {
    @Bindable var model: DocumentModel
    @State private var items: [PaletteItem] = []
    @State private var query = ""
    @State private var selected = 0
    @FocusState private var focused: Bool
    @Environment(\.accent) private var accent
    #if os(macOS)
    @Environment(\.newDocument) private var newDocument
    #endif

    private var results: [PaletteItem] { PaletteSearch.rank(query, items) }

    var body: some View {
        let shown = results
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .onTapGesture { close() }
            VStack(spacing: 0) {
                HStack(spacing: DS.Spacing.space4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search tools and commands", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 15))
                        .focused($focused)
                        .onSubmit { run(shown, selected) }
                        .accessibilityLabel("Search tools and commands")
                }
                .padding(.horizontal, DS.Spacing.space5)
                .frame(height: 40)
                Divider()
                if shown.isEmpty {
                    Text("Nothing matches “\(query)”")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 56)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                                    row(item, highlighted: index == selected)
                                        .id(item.id)
                                        .contentShape(Rectangle())
                                        .onTapGesture { run(shown, index) }
                                        .accessibilityElement(children: .combine)
                                        .accessibilityAddTraits(index == selected ? [.isButton, .isSelected] : .isButton)
                                        .accessibilityAction { run(shown, index) }
                                }
                            }
                            .padding(DS.Spacing.space2)
                        }
                        .frame(maxHeight: 340)
                        .onChange(of: selected) { _, new in
                            guard shown.indices.contains(new) else { return }
                            proxy.scrollTo(shown[new].id)
                            announce(shown[new])
                        }
                    }
                }
            }
            .frame(width: 520)
            .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
            .padding(.top, 90)
            .onKeyPress(.downArrow) { move(1, in: shown.count); return .handled }
            .onKeyPress(.upArrow) { move(-1, in: shown.count); return .handled }
            .onKeyPress(.escape) { close(); return .handled }
        }
        .onAppear {
            #if os(macOS)
            items = model.paletteItems { document in PartWindows.open { newDocument { CADFile(document: document) } } }
            #else
            items = model.paletteItems()
            #endif
            // Not in the same step: opened with its shortcut, the keystroke is still being handled, and the field didn't get the keyboard.
            DispatchQueue.main.async { focused = true }
        }
        .onChange(of: query) {
            selected = 0
            if let first = results.first { announce(first) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command palette")
    }

    private func row(_ item: PaletteItem, highlighted: Bool) -> some View {
        HStack(spacing: DS.Spacing.space4) {
            Text(item.title).lineLimit(1)
            Text(item.group).font(.caption).foregroundStyle(highlighted ? .primary : .secondary)
            Spacer(minLength: DS.Spacing.space4)
            if let detail = item.detail {
                Text(detail).font(.system(size: 12, design: .rounded)).foregroundStyle(highlighted ? .primary : .secondary)
            }
        }
        .padding(.horizontal, DS.Spacing.space4)
        .frame(height: 28)
        .background(highlighted ? accent.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: DS.Radius.menuItem))
    }

    /// The highlighted row is drawn, not focused, so VoiceOver is told which command Return would run.
    private func announce(_ item: PaletteItem) {
        AccessibilityNotification.Announcement("\(item.title), \(item.group)").post()
    }

    private func move(_ step: Int, in count: Int) {
        guard count > 0 else { return }
        selected = min(max(selected + step, 0), count - 1)
    }

    private func close() { model.showPalette = false }

    /// Closes the palette first, so the window has its focus back when the command runs (a file dialog, a tool's panel).
    private func run(_ shown: [PaletteItem], _ index: Int) {
        guard shown.indices.contains(index) else { return }
        let action = shown[index].perform
        close()
        DispatchQueue.main.async { action() }
    }
}

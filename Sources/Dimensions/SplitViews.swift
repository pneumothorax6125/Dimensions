// The Split workspace's screens: the tool row in the ribbon, the list of splits and bodies on the left, the split's settings and what it
// comes to on the right, and the export of the pieces. The model is SplitStudio.swift; the geometry is PrintSplitBuilder.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if canImport(AppKit)
import AppKit
#endif
import CADCore
import CADKernel
import SwiftUI

// MARK: - Ribbon

/// The printer in the ribbon: its name, and a menu of the popular printers and a custom volume.
private struct PrinterMenu: View {
    @Bindable var model: DocumentModel
    let split: PrintSplit
    @Environment(\.toolsOnTint) private var onTint
    @Environment(\.toolsInk) private var toolsInk

    var body: some View {
        let ink = onTint ? toolsInk : Color.primary
        let preset = PrinterPreset.preset(split.printer)
        Menu {
            Picker("Printer", selection: Binding(get: { split.printer }, set: { id in
                model.updateSplit(split.id, "Change Printer") { $0.printer = id }
            })) {
                ForEach(PrinterPreset.makers, id: \.self) { maker in
                    Section {
                        ForEach(PrinterPreset.catalog.filter { $0.maker == maker }) { p in
                            Text("\(p.title)   \(p.sizeText)").tag(p.id)
                        }
                    }
                }
                Section { Text("Custom volume").tag(PrinterPreset.customID) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            PrinterMenuLabel(title: model.splitPrinterTitle(split), size: preset?.sizeText ?? split.customVolume.joined(separator: " × "))
                .foregroundStyle(ink)
        }
        .ribbonMenuStyle()
        .fixedSize()
        .hoverFill(in: Capsule(), ink: onTint ? toolsInk : .primary)
        .toolTip("The printer the pieces have to fit: its build volume less the margin")
    }
}

/// The Split workspace's tool row: Printer · Connector · View, live sections that work on the split chosen on the left (not a wizard: any
/// of them can be changed at any time). How many pieces and how tight they fit are in the panel, in words, and so is Export.
struct SplitToolbar: View {
    @Bindable var model: DocumentModel

    var body: some View {
        SectionRow(sections: sections)
            .workspaceRowHeight()
            .fixedSize()
    }

    /// The tools, one native toolbar group each (with a divider between each two in the ribbon), and Done, back to Print.
    var sections: [ToolSection] { tools + [done] }

    /// Split is entered from Print: Done goes back there, as Finish Sketch does to Design.
    private var done: ToolSection {
        ToolSection("done") {
            AxisButton(label: "Done", active: false, help: "Back to Print") { model.leaveSplit() }
        }
    }

    private var tools: [ToolSection] {
        guard let split = model.activeSplit, !model.choosingWorkspaceBody else {
            return []  // the panel says what to do first
        }
        let built = model.activeSplitResult?.isBuilt == true
        return [
            ToolSection("printer", systemBackground: true) { MoldGroup(title: "Printer") { PrinterMenu(model: model, split: split) } },
            ToolSection("connector") {
                MoldGroup(title: "Connector") {
                    ForEach(ConnectorKind.allCases, id: \.self) { kind in
                        ToolButton(title: kind.title, icon: kind.symbol, active: split.connector == kind, help: "\(kind.title): \(kind.help)") {
                            model.updateSplit(split.id, "Change Connector") { $0.choose(kind) }
                        }
                    }
                    ToolButton(title: "Separate", icon: "unlink", active: split.separate && split.connector.canBeSeparate,
                               help: "Make the pin or key a part of its own: a socket in each piece, and the pin printed apart (or cut from a rod)") {
                        model.updateSplit(split.id, split.separate ? "Pins on the Pieces" : "Separate Pins") { $0.separate.toggle() }
                    }
                    .disabled(!split.connector.canBeSeparate)
                }
            },
            ToolSection("view") {
                MoldGroup(title: "View") {
                    ToolButton(title: "Pull Apart", icon: "expand", active: model.splitOpenAmount > 0, help: "Draw the pieces apart") {
                        model.splitOpenAmount = model.splitOpenAmount > 0 ? 0 : 0.7
                        model.sceneRevision += 1
                    }
                    .disabled(!built || (model.activeSplitResult?.pieces.count ?? 0) < 2)
                }
            },
        ]
    }
}

// MARK: - Left: splits and bodies

/// The splits of the part, and the bodies a split can be made of.
struct SplitSidebar: View {
    @Bindable var model: DocumentModel
    @State private var listOpen = true
    @State private var bodiesOpen = true

    var body: some View {
        VStack(spacing: Panel.inset) {
            SidebarPanel(title: "Splits", open: $listOpen, headerLeading: max(0, PanelTouch.panelToggleRoom - 8), accessory: { EmptyView() }) {
                SplitList(model: model)
            }
            .frame(maxHeight: listOpen ? .infinity : PanelTouch.headerHeight)
            SidebarPanel(title: "Bodies", open: $bodiesOpen, accessory: {
                HeaderIconButton(systemImage: "cursorarrow.click", help: "Pick the body in the 3D view") { model.startChoosingWorkspaceBody() }
            }) {
                SplitBodyList(model: model)
            }
            .frame(maxHeight: bodiesOpen ? .infinity : PanelTouch.headerHeight)
        }
        .frame(width: Panel.sidebarWidth)
        .frame(maxHeight: .infinity)
    }
}

private struct SplitList: View {
    @Bindable var model: DocumentModel

    var body: some View {
        if model.document.printSplits.isEmpty {
            PanelEmpty(title: "No split yet", text: model.bodies.isEmpty ? "Make a body first." : "Choose a body below.")
        } else {
            List(selection: Binding(get: { model.activeSplit?.id }, set: { if let id = $0 { model.selectSplit(id) } })) {
                ForEach(model.document.printSplits) { split in
                    SplitRow(model: model, split: split)
                        .tag(split.id)
                        .contextMenu {
                            Button("Delete Split", role: .destructive) { model.deleteSplit(split.id) }
                        }
                }
            }
            .listStyle(.sidebar)
        }
    }
}

private struct SplitRow: View {
    let model: DocumentModel
    let split: PrintSplit

    var body: some View {
        let result = model.splitResults[split.id]
        let bodyName = model.bodies.first { $0.id == split.body }?.name ?? "missing body"
        HStack(spacing: DS.Spacing.space3) {
            Icon("split-part", size: 14)
            VStack(alignment: .leading, spacing: 0) {
                Text(split.name).lineLimit(1)
                Text(result.map { $0.isBuilt ? "\(bodyName) · \($0.pieces.count) \($0.pieces.count == 1 ? "piece" : "pieces")" : bodyName } ?? bodyName)
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.splitBuilding, model.activeSplit?.id == split.id {
                ProgressView().controlSize(.small)
            } else if let result, result.error != nil {
                Icon("triangle-alert", size: 13).foregroundStyle(.red).help(result.error ?? "")
                    // (the glyph itself is hidden from VoiceOver: this stands in for it)
                    .accessibilityRepresentation { Text("Error: \(result.error ?? "")") }
            } else if let result, !result.warnings.isEmpty {
                Icon("triangle-alert", size: 13).foregroundStyle(.orange).help(result.warnings.joined(separator: "\n"))
                    .accessibilityRepresentation { Text("Warning: \(result.warnings.joined(separator: ". "))") }
            }
        }
    }
}

private struct SplitBodyList: View {
    let model: DocumentModel

    var body: some View {
        let bodies = model.makeableBodies
        if bodies.isEmpty {
            PanelEmpty(title: model.bodies.isEmpty ? "No bodies yet" : "Nothing to split",
                       text: model.bodies.isEmpty ? "Draw a sketch and extrude it, or add a box." : DocumentModel.onlyReferencesToMake)
        } else {
            List {
                ForEach(bodies) { body in
                    HStack(spacing: DS.Spacing.space3) {
                        Icon("cuboid", size: 14)
                        Text(body.name).lineLimit(1)
                        Spacer(minLength: 0)
                        Button("Split") { model.makeSplit(of: body.id) }
                            .rowTextButton()
                            .help("Cut \(body.name) into pieces that fit the printer")
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }
}

// MARK: - Right: settings and result

struct SplitInspectorColumn: View {
    @Bindable var model: DocumentModel
    @State private var open = true

    var body: some View {
        SidebarPanel(title: "Split", open: $open, headerTrailing: PanelTouch.panelToggleRoom, accessory: { EmptyView() }) {
            VStack(spacing: 0) { PrintSplitInspector(model: model) }
        }
        .frame(width: Panel.inspectorWidth)
        .frame(maxHeight: open ? .infinity : PanelTouch.headerHeight, alignment: .top)
    }
}

private struct PrintSplitInspector: View {
    @Bindable var model: DocumentModel

    var body: some View {
        if let split = model.activeSplit, !model.choosingWorkspaceBody {
            let result = model.splitResults[split.id]
            Form {
                Section { SplitResultRows(model: model, split: split, result: result) }
                if let result, result.isBuilt, result.pieces.count > 1 || !result.allFit {
                    Section("Pieces") { SplitPieceRows(result: result) }
                }
                Section("Printer") {
                    Picker("Printer", selection: Binding(get: { split.printer }, set: { id in model.updateSplit(split.id, "Change Printer") { $0.printer = id } })) {
                        ForEach(PrinterPreset.makers, id: \.self) { maker in
                            Section {
                                ForEach(PrinterPreset.catalog.filter { $0.maker == maker }) { Text($0.title).tag($0.id) }
                            }
                        }
                        // Bambu Studio's printer is kept as its size, and still goes by its name here.
                        Section { Text(split.printer == PrinterPreset.customID ? model.splitPrinterTitle(split) : "Custom volume").tag(PrinterPreset.customID) }
                    }
                    .labelsHidden()  // the section says it, and a name like "Bambu Lab X1C · P1S · P2S · A1" needs the row
                    if let preset = PrinterPreset.preset(split.printer) {
                        LabeledContent("Build volume", value: preset.sizeText)
                    } else {
                        ForEach(0..<3, id: \.self) { i in
                            LabeledContent(["Width (X)", "Depth (Y)", "Height (Z)"][i]) {
                                ExpressionField(text: split.customVolume[i], commit: { v in
                                    model.updateSplit(split.id, "Change Build Volume") { $0.customVolume[i] = v }
                                })
                            }
                        }
                    }
                    size("Margin", split.margin, split, "Change Margin", help: "Kept free all round the build volume: the skirt, the brim and the edge of the bed") { $0.margin = $1 }
                    if let usable = result?.usableVolume, usable != .zero {
                        LabeledContent("Usable", value: String(format: "%.0f × %.0f × %.0f mm", usable.x, usable.y, usable.z))
                    }
                    Toggle("Turn pieces to fit", isOn: Binding(get: { split.turn }, set: { v in model.updateSplit(split.id, "Change Turning") { $0.turn = v } }))
                        .help("A piece may stand on the bed any way up, so a long piece can lie down or stand up. The export lays each piece that way")
                    #if os(macOS)
                    // Last, so that it doesn't push the size fields down while they are typed in.
                    if model.splitPrinterDiffers(split) {
                        PanelMessage("Print is set to \(Preferences.printerTitle).", tone: .plain) {
                            Button("Use the Same Here") { model.useAppPrinter(for: split.id) }
                        }
                    }
                    #endif
                }
                Section("Cuts · how many pieces") {
                    SegmentedPicker(selection: Binding(get: { split.cuts != nil }, set: { model.setSplitCutsByHand(split.id, $0) }),
                                    options: [false, true]) { $0 ? "By hand" : "Automatic" }
                        .accessibilityLabel("Cuts")
                    if split.cuts == nil {
                        ForEach(MoldAxis.allCases, id: \.self) { axis in
                            Picker(axis.piecesWords.prefix(1).uppercased() + axis.piecesWords.dropFirst(), selection: Binding(get: { split.counts[axis.index] }, set: { n in
                                model.updateSplit(split.id, "Change Cuts") { $0.counts[axis.index] = n }
                            })) {
                                Text("Automatic").tag(0)
                                ForEach(1...8, id: \.self) { Text("\($0)").tag($0) }
                            }
                        }
                        Text("Automatic uses the fewest pieces that fit, cut evenly.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        SplitCutRows(model: model, split: split)
                    }
                }
                Section("Connectors") {
                    Picker("Type", selection: Binding(get: { split.connector }, set: { kind in model.updateSplit(split.id, "Change Connector") { $0.choose(kind) } })) {
                        ForEach(ConnectorKind.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    Text(split.connector.help).font(.caption).foregroundStyle(.secondary)
                    if split.connector.canBeSeparate {
                        Toggle("Separate part", isOn: Binding(get: { split.separate }, set: { v in
                            model.updateSplit(split.id, v ? "Separate Pins" : "Pins on the Pieces") { $0.separate = v }
                        }))
                        .help("The \(split.looseName) is not printed on a piece: both pieces get a socket, and the \(split.looseName) is exported as a part of its own")
                    }
                    if split.connector != .none {
                        size(split.connector.sizeLabel, split.connectorSize, split, "Change Connector Size") { $0.connectorSize = $1 }
                        size(split.separate && split.connector.canBeSeparate ? "Depth in each piece" : split.connector.lengthLabel, split.connectorLength, split, "Change Connector Length") { $0.connectorLength = $1 }
                        size("Spacing", split.spacing, split, "Change Connector Spacing", help: "About how far apart the connectors are on a wide cut") { $0.spacing = $1 }
                        Picker("Fit", selection: Binding(get: { split.fit }, set: { f in model.updateSplit(split.id, "Change Fit") { $0.fit = f } })) {
                            ForEach(SplitFit.allCases, id: \.self) { f in
                                Text(f.clearance.map { "\(f.title) · \(String(format: "%.1f", $0)) mm" } ?? f.title).tag(f)
                            }
                        }
                        .help(split.fit.help)
                        if split.fit == .custom {
                            size("Clearance", split.customClearance, split, "Change Clearance", help: "The gap all round a connector in its socket") { $0.customClearance = $1 }
                        }
                        Text(split.fit.help).font(.caption).foregroundStyle(.secondary)
                        #if os(macOS)
                        Menu("Print a Test Joint") {
                            Button("Open in \(DocumentModel.usualSlicer.name)") { model.openTestJointInBambuStudio() }
                            Button("Export…") { model.exportTestJoint() }
                        }
                        .help("Two small pieces with this connector and this fit, to try before you print the real ones")
                        #endif
                    }
                }
                Section("View") {
                    LabeledContent("Pull apart") {
                        Slider(value: $model.splitOpenAmount, in: 0...1)
                            .disabled(result?.isBuilt != true)
                    }
                }
                Section("This Split") {
                    LabeledContent("Name") {
                        ExpressionField(text: split.name, monospaced: false, completes: false) { v in
                            model.updateSplit(split.id, "Rename Split") { $0.name = v.isEmpty ? $0.name : v }
                        }
                    }
                    LabeledContent("Body", value: model.bodies.first { $0.id == split.body }?.name ?? "missing")
                }
            }
            .formStyle(.grouped)
            ExportFooter(model: model, title: "Export Pieces…", help: "Save the pieces, laid out for printing, as STL, 3MF or STEP",
                         missing: model.splitExportMissing) {
                model.exportSplitPieces()
            }
        } else if model.bodies.isEmpty {
            PanelEmpty(title: "Nothing to split yet", text: "Make a body first, then cut it to fit your printer.", button: "Go to Design") { model.setWorkspace(.design) }
        } else {
            PanelEmpty(title: "Choose what to split", text: "Click a body in the view, or Split beside its name at the left. It is cut into pieces that fit your printer.")
        }
    }

    /// A size field: the text is an expression like any other size, so a parameter can be used.
    private func size(_ label: String, _ text: String, _ split: PrintSplit, _ action: String, help: String? = nil,
                      _ set: @escaping (inout PrintSplit, String) -> Void) -> some View {
        LabeledContent(label) {
            ExpressionField(text: text) { v in model.updateSplit(split.id, action) { set(&$0, v) } }
        }
        .help(help ?? "")
    }
}

/// The cuts by hand: each an axis and a place along it, and a button for one more.
private struct SplitCutRows: View {
    @Bindable var model: DocumentModel
    let split: PrintSplit

    var body: some View {
        let cuts = split.cuts ?? []
        if cuts.isEmpty {
            Text("No cuts: the body stays in one piece.").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(Array(cuts.enumerated()), id: \.offset) { i, cut in
            HStack(spacing: DS.Spacing.space3) {
                Picker("Axis", selection: Binding(get: { cut.axis }, set: { a in model.updateSplit(split.id, "Change Cut") { $0.cuts?[i].axis = a } })) {
                    ForEach(MoldAxis.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                ExpressionField(text: cut.position) { v in model.updateSplit(split.id, "Move Cut") { $0.cuts?[i].position = v } }
                Button { model.updateSplit(split.id, "Remove Cut") { $0.cuts?.remove(at: i) } } label: { Icon("x", size: 12) }
                    .buttonStyle(.borderless)
                    .help("Remove this cut")
                    .accessibilityLabel("Remove Cut")
            }
        }
        Button("Add Cut") {
            // A new cut goes through the middle of the body, across the axis it is longest in.
            let bounds = model.result?.body(split.body)?.exactBounds
            let ext = bounds.map { $0.max - $0.min } ?? SIMD3(1, 1, 1)
            let axis: MoldAxis = ext.x >= ext.y && ext.x >= ext.z ? .x : ext.y >= ext.z ? .y : .z
            let middle = bounds.map { ($0.min[axis.index] + $0.max[axis.index]) / 2 } ?? 0
            model.updateSplit(split.id, "Add Cut") { $0.cuts?.append(PrintSplitCut(axis: axis, position: PrintSplitBuilder.text(middle))) }
        }
        .controlSize(.small)
        Text("A cut goes straight across the part. Its place is measured from where the three axes meet.").font(.caption).foregroundStyle(.secondary)
    }
}

/// The pieces, each with its size and whether it fits.
private struct SplitPieceRows: View {
    let result: PrintSplitResult

    var body: some View {
        ForEach(result.pieces) { piece in
            HStack(spacing: DS.Spacing.space3) {
                Text(piece.name.components(separatedBy: " part ").last.map { "Piece \($0)" } ?? piece.name).lineLimit(1)
                Spacer(minLength: 0)
                Text(String(format: "%.0f × %.0f × %.0f mm", piece.size.x, piece.size.y, piece.size.z))
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                Icon(piece.fits ? "check" : "triangle-alert", size: 12)
                    .foregroundStyle(piece.fits ? Color.green : Color.red)
                    .help(piece.fits ? "Fits the printer" : "Too big for the printer")
                    // (the glyph itself is hidden from VoiceOver: this stands in for it)
                    .accessibilityRepresentation { Text(piece.fits ? "Fits" : "Too big for the printer") }
            }
        }
    }
}

/// What the split comes to: an error in words, the numbers worth having (pieces, plates, connectors) and the warnings.
private struct SplitResultRows: View {
    let model: DocumentModel
    let split: PrintSplit
    let result: PrintSplitResult?

    var body: some View {
        if model.splitBuilding, result == nil {
            HStack { ProgressView().controlSize(.small); Text("Cutting…") }
        } else if let result {
            let answer = DocumentModel.splitAnswer(result, printer: model.splitPrinterName(split))
            PanelVerdict(words: answer.words, tone: answer.tone, line: answer.line).textSelection(.enabled)
            ForEach(result.warnings, id: \.self) { PanelMessage($0) }
            if result.isBuilt {
                if result.connectorCount > 0 { LabeledContent("Connectors", value: "\(result.connectorCount)") }
                if !result.dowels.isEmpty {
                    LabeledContent("\(split.looseName.capitalized)s to print", value: "\(result.dowels.count)")
                        .help("Each one joins two pieces: they are exported with the pieces")
                }
                LabeledContent("Plates", value: "\(result.plates)")
                    .help("How many times you print: the pieces packed in rows on the bed")
                if result.connectorCount > 0 {
                    Text("Fits is about size only. Print two small pieces first to try how the connectors go together.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.splitBuilding {
                HStack { ProgressView().controlSize(.small); Text("Updating…").foregroundStyle(.secondary) }
            }
        }
    }
}

// MARK: - Export

#if os(macOS)
extension DocumentModel {
    /// Writes the pieces of the active split (and the loose dowels), laid out for printing (see `PrintSplitBuilder.printLayout`): as one
    /// file or one each.
    func exportSplitPieces() {
        guard let split = activeSplit, let built = splitResults[split.id], built.isBuilt else {
            alert = AlertInfo(title: "There is nothing to export", message: "The split has not been built. Fix what the Split panel says first.")
            return
        }
        exportPieces(PrintSplitBuilder.printLayout(built).bodies, name: split.name, noun: "pieces")
    }

    /// The pieces of the split or the mold being worked on, laid out for printing, with their file's name; nil when it isn't built.
    var laidOutPieces: (bodies: [BodyResult], name: String)? {
        if workspace == .split, let split = activeSplit, let built = splitResults[split.id], built.isBuilt {
            return (PrintSplitBuilder.printLayout(built).bodies, split.name)
        }
        if workspace == .mold, let mold = activeMold, let built = moldResults[mold.id], built.isBuilt {
            let placed = MoldBuilder.printLayout(built)
            return placed.count == built.pieces.count ? (placed, mold.name) : nil
        }
        return nil
    }

    func openPiecesInBambuStudio() {
        guard let pieces = laidOutPieces else { return }
        openInSlicer(Self.usualSlicer, pieces.bodies, name: pieces.name, layOut: false)
    }

    /// Two small blocks joined by the connector and fit of the split being worked on, laid out for printing. Nil, with the reason in
    /// an alert, when they can't be made.
    func testJoint() -> [BodyResult]? {
        guard let split = activeSplit, let result else { return nil }
        let cuts = splitResults[split.id]?.cutPositions ?? []
        let axis = MoldAxis.allCases.first { cuts.indices.contains($0.index) && !cuts[$0.index].isEmpty } ?? .x
        let joint = PrintSplitBuilder.testJoint(split, axis: axis, in: result)
        guard joint.isBuilt else {
            alert = AlertInfo(title: "The test joint can't be made", message: joint.error ?? "Change the connector's size and try again.")
            return nil
        }
        return PrintSplitBuilder.printLayout(joint).bodies
    }

    func exportTestJoint() {
        if let joint = testJoint() { exportPieces(joint, name: "Test Joint", noun: "pieces") }
    }

    func openTestJointInBambuStudio() {
        if let joint = testJoint() { openInSlicer(Self.usualSlicer, joint, name: "Test Joint", layOut: false) }
    }
}
#endif

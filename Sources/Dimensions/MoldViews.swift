// The Mold workspace's screens: the tool row in the ribbon, the list of molds and bodies on the left, the mold's settings and what
// it comes to on the right, and the export of the halves. The model is MoldStudio.swift; the plan is docs/MOLD-PLAN.md.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if canImport(AppKit)
import AppKit
#endif
import CADCore
import CADKernel
import SwiftUI
import simd

// MARK: - Ribbon

/// One group of the Mold ribbon: its tools as buttons and the group's name under them, as in Design.
struct MoldGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.toolsOnTint) private var onTint
    @Environment(\.toolsInk) private var toolsInk

    /// In the window's native toolbar: the group is its own glass capsule, with no name under it.
    @Environment(\.toolGroupInline) private var inline

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Spacing.space1) { content }
                .environment(\.toolTitles, false)
            if !inline { label }
        }
        // VoiceOver reads the buttons as one named group ("Parting: X, Y, Z").
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private var label: some View {
        Text(title)
            .font(.system(size: 11))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle((onTint ? toolsInk : Color.primary).opacity(0.8))
            .padding(.horizontal, ToolListMetrics.labelPadding)
            .frame(minHeight: ToolListMetrics.labelMinHeight)
    }
}

extension ToolSection {
    /// A section made of any view: one native toolbar group.
    init<V: View>(_ id: String, ownBackground: Bool = false, systemBackground: Bool = false, @ViewBuilder _ view: () -> V) {
        self.init(id: id, view: AnyView(view()), ownBackground: ownBackground, systemBackground: systemBackground)
    }
}

/// A workspace's tools in the ribbon: its sections in a row, a divider between each two.
struct SectionRow: View {
    let sections: [ToolSection]

    var body: some View {
        HStack(spacing: DS.Spacing.space3) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                if index > 0 { RibbonDivider() }
                section.view
            }
        }
    }
}

/// A one-letter choice in the ribbon (the axis the mold is parted across), drawn like a tool button.
struct AxisButton: View {
    let label: String
    let active: Bool
    let help: String
    let action: () -> Void
    @Environment(\.accent) private var accent
    @Environment(\.toolsOnTint) private var onTint
    @Environment(\.toolsInk) private var toolsInk
    @Environment(\.toolGroupInline) private var inline
    @State private var hovering = false

    var body: some View {
        let ink = onTint ? toolsInk : Color.primary
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, inline ? DS.Spacing.space4 : 0)
                .frame(minWidth: ToolListMetrics.toolMinWidth, minHeight: inline ? DS.Chrome.item : ToolListMetrics.toolMinHeight)
                .foregroundStyle(active && !onTint ? accent : ink)
                .background(active ? (onTint ? toolsInk.opacity(0.24) : accent.opacity(0.16)) : (hovering ? ink.opacity(onTint ? 0.14 : 0.07) : .clear),
                            in: inline ? RoundedRectangle(cornerRadius: DS.Chrome.item / 2) : RoundedRectangle(cornerRadius: DS.Radius.xl3, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .toolTip(help)
        .accessibilityLabel(label)
        .accessibilityHint(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// The Mold workspace's tool row: Type · Seam · Pour Hole & Vents · Keys · Check · View, live sections that work on the mold chosen on
/// the left (not a wizard: any of them can be changed at any time). Export is at the bottom of the panel, as in Print.
struct MoldToolbar: View {
    @Bindable var model: DocumentModel

    var body: some View {
        SectionRow(sections: sections)
            .workspaceRowHeight()
            .fixedSize()
    }

    /// The tools, one native toolbar group each (with a divider between each two in the ribbon).
    var sections: [ToolSection] {
        guard let mold = model.activeMold, !model.choosingWorkspaceBody else {
            return []  // the panel says what to do first
        }
        let built = model.activeMoldResult?.isBuilt == true
        let plaster = mold.kind == .plaster
        var sections = [
            ToolSection("type") {
                MoldGroup(title: "Type") {
                    AxisButton(label: "Printed", active: !plaster, help: "A printed mold: pour silicone or resin straight into it") {
                        model.setMoldKind(mold.id, .printed)
                    }
                    AxisButton(label: "Plaster", active: plaster,
                               help: "A plaster mold for slip casting: print the formwork, pour plaster into it, then pour slip into the plaster") {
                        model.setMoldKind(mold.id, .plaster)
                    }
                }
            },
            ToolSection("parting") {
                MoldGroup(title: "Seam") {
                    ForEach(MoldAxis.allCases, id: \.self) { axis in
                        AxisButton(label: axis.rawValue.uppercased(), active: mold.parting == .middle(axis),
                                   help: "Open the mold into \(axis.halvesWords), where the least of the body catches") {
                            model.setMoldSeam(mold.id, .middle(axis))
                        }
                    }
                }
            },
        ]
        if plaster {
            sections.append(ToolSection("pour") {
                    MoldGroup(title: "Pour Hole") {
                        ToolButton(title: "Pour Hole", icon: "cone", active: model.moldPicking == .gate,
                                   help: model.moldPicking == .gate ? "Click on the body where the slip goes in (Esc cancels)"
                                       : "The hole you pour the slip in through. Place it by clicking on the body; it starts at the highest point.") { model.toggleMoldPick(.gate) }
                    }
            })
        } else {
            sections.append(ToolSection("pieces") {
                    MoldGroup(title: "Pieces") {
                        AxisButton(label: "2", active: mold.pieces == 2, help: "Two halves: the simplest mold, and the quickest to print") {
                            model.updateMold(mold.id, "Two Pieces") { $0.pieces = 2 }
                        }
                        AxisButton(label: "4", active: mold.pieces == 4,
                                   help: "Four pieces: each half is cut again, so each piece is pulled out sideways as well as away. Lets go of more shapes.") {
                            model.updateMold(mold.id, "Four Pieces") { $0.pieces = 4 }
                        }
                    }
            })
            sections.append(ToolSection("vents") {
                    MoldGroup(title: "Pour Hole & Vents") {
                        ToolButton(title: "Pour Hole", icon: "cone", active: model.moldPicking == .gate,
                                   help: model.moldPicking == .gate ? "Click on the body where the \(mold.casting.pourWord) goes in (Esc cancels)"
                                       : "The hole you pour the \(mold.casting.pourWord) in through. Place it by clicking on the body; it starts at the highest point.") { model.toggleMoldPick(.gate) }
                        ToolButton(title: "Vent", icon: "vent", active: model.moldPicking == .vent,
                                   help: model.moldPicking == .vent ? "Click on the body to add a vent; Esc when done"
                                       : "A vent is a small hole that lets air out while you pour. Add one by clicking on the body, at the top of a pocket that air would be trapped in") { model.toggleMoldPick(.vent) }
                        ToolButton(title: "Auto Vents", icon: "auto-vents",
                                   help: "Add a vent at the top of every lobe of the body that the pour hole does not reach: where air would be trapped") { model.addAutomaticVents() }
                            .disabled(!built)
                        ToolButton(title: "Clear Vents", icon: "circle-x", help: "Take away every vent") {
                            model.updateMold(mold.id, "Clear Vents") { $0.vents = [] }
                        }
                        .disabled(mold.vents.isEmpty)
                    }
            })
        }
        sections.append(ToolSection("keys") {
                MoldGroup(title: "Keys") {
                    ToolButton(title: "Keys", icon: "pyramid", active: mold.keys,
                               help: plaster ? "Half balls on the seam (natches, to a potter) that line the plaster halves up"
                                   : "Cone keys on the seams make the pieces go together one way only") {
                        model.updateMold(mold.id, mold.keys ? "Remove Keys" : "Add Keys") { $0.keys.toggle() }
                    }
                }
        })
        sections.append(ToolSection("check") {
                MoldGroup(title: "Check") {
                    ToolButton(title: "Where It Catches", icon: "scan", active: model.moldCheckView,
                               help: "Colour the body by whether the pieces can let go of it when they are pulled apart: red catches") { model.toggleMoldCheck() }
                        .disabled(model.activeMoldResult?.analysis == nil)
                }
        })
        sections.append(ToolSection("view") {
                MoldGroup(title: "View") {
                    if plaster {
                        AxisButton(label: "Pour 1", active: model.moldPlasterView == .pour1, help: "The formwork for the first pour: one tray and the walls") { model.showMoldPlaster(.pour1) }
                        AxisButton(label: "Pour 2", active: model.moldPlasterView == .pour2, help: "The formwork for the second pour: the other tray in the same walls") { model.showMoldPlaster(.pour2) }
                        AxisButton(label: "Mold", active: model.moldPlasterView == .plaster, help: "The plaster mold the two pours make, around the body") { model.showMoldPlaster(.plaster) }
                    }
                    ToolButton(title: "Pull Apart", icon: "expand", active: model.moldOpenAmount > 0,
                               help: plaster ? "Draw the walls, or the plaster halves, apart" : "Draw the pieces apart to see the cavity") {
                        model.moldOpenAmount = model.moldOpenAmount > 0 ? 0 : 0.7
                        model.sceneRevision += 0  // the offsets are read from the amount on the next update
                    }
                    .disabled(!built)
                }
        })
        return sections
    }
}

// MARK: - Left: molds and bodies

/// The molds of the part, and the bodies a mold can be made of.
struct MoldSidebar: View {
    @Bindable var model: DocumentModel
    @State private var listOpen = true
    @State private var bodiesOpen = true

    var body: some View {
        VStack(spacing: Panel.inset) {
            SidebarPanel(title: "Molds", open: $listOpen, headerLeading: max(0, PanelTouch.panelToggleRoom - 8), accessory: { EmptyView() }) {
                MoldList(model: model)
            }
            .frame(maxHeight: listOpen ? .infinity : PanelTouch.headerHeight)
            SidebarPanel(title: "Bodies", open: $bodiesOpen, accessory: {
                HeaderIconButton(systemImage: "cursorarrow.click", help: "Pick the body in the 3D view") { model.startChoosingWorkspaceBody() }
            }) {
                MoldBodyList(model: model)
            }
            .frame(maxHeight: bodiesOpen ? .infinity : PanelTouch.headerHeight)
        }
        .frame(width: Panel.sidebarWidth)
        .frame(maxHeight: .infinity)
    }
}

private struct MoldList: View {
    @Bindable var model: DocumentModel

    var body: some View {
        if model.document.molds.isEmpty {
            PanelEmpty(title: "No mold yet", text: model.bodies.isEmpty ? "Make a body first." : "Choose a body below.")
        } else {
            List(selection: Binding(get: { model.activeMold?.id }, set: { if let id = $0 { model.selectMold(id) } })) {
                ForEach(model.document.molds) { mold in
                    MoldRow(model: model, mold: mold)
                        .tag(mold.id)
                        .contextMenu {
                            Button("Delete Mold", role: .destructive) { model.deleteMold(mold.id) }
                        }
                }
            }
            .listStyle(.sidebar)
        }
    }
}

private struct MoldRow: View {
    let model: DocumentModel
    let mold: MoldSetup

    var body: some View {
        let result = model.moldResults[mold.id]
        let bodyName = model.bodies.first { $0.id == mold.body }?.name ?? "missing body"
        HStack(spacing: DS.Spacing.space3) {
            Icon("mold", size: 14)
            VStack(alignment: .leading, spacing: 0) {
                Text(mold.name).lineLimit(1)
                Text(bodyName).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if model.moldBuilding, model.activeMold?.id == mold.id {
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

private struct MoldBodyList: View {
    let model: DocumentModel

    var body: some View {
        let bodies = model.makeableBodies
        if bodies.isEmpty {
            PanelEmpty(title: model.bodies.isEmpty ? "No bodies yet" : "Nothing to mold",
                       text: model.bodies.isEmpty ? "Draw a sketch and extrude it, or add a box." : DocumentModel.onlyReferencesToMake)
        } else {
            List {
                ForEach(bodies) { body in
                    HStack(spacing: DS.Spacing.space3) {
                        Icon("cuboid", size: 14)
                        Text(body.name).lineLimit(1)
                        Spacer(minLength: 0)
                        Button("Make Mold") { model.makeMold(of: body.id) }
                            .rowTextButton()
                            .help("Make a mold around \(body.name)")
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }
}

// MARK: - Right: settings and result

struct MoldInspectorColumn: View {
    @Bindable var model: DocumentModel
    @State private var open = true

    var body: some View {
        SidebarPanel(title: "Mold", open: $open, headerTrailing: PanelTouch.panelToggleRoom, accessory: { EmptyView() }) {
            VStack(spacing: 0) { MoldInspector(model: model) }
        }
        .frame(width: Panel.inspectorWidth)
        .frame(maxHeight: open ? .infinity : PanelTouch.headerHeight, alignment: .top)
    }
}

private struct MoldInspector: View {
    @Bindable var model: DocumentModel

    var body: some View {
        if let mold = model.activeMold, !model.choosingWorkspaceBody {
            let result = model.moldResults[mold.id]
            let plaster = mold.kind == .plaster
            Form {
                Section { MoldResultRows(model: model, mold: mold, result: result) }
                if let analysis = result?.analysis { Section("Does It Let Go?") { MoldCheckRows(model: model, analysis: analysis) } }
                Section("Mold") {
                    Picker("Type", selection: Binding(get: { mold.kind }, set: { model.setMoldKind(mold.id, $0) })) {
                        Text("Printed mold").tag(MoldKind.printed)
                        Text("Plaster mold").tag(MoldKind.plaster)
                    }
                    .help("Printed: pour silicone or resin straight into it. Plaster: print the formwork for a plaster slip-casting mold.")
                    if !plaster { Picker("Casting", selection: Binding(get: { mold.casting }, set: { c in model.updateMold(mold.id, "Change Casting") { $0.casting = c } })) {
                        Text("Silicone").tag(MoldCasting.silicone)
                        Text("Rigid resin").tag(MoldCasting.resin)
                    }
                    .help("Silicone bends, so it can be peeled off a spot that catches. Rigid resin would be stuck, so such a mold isn't made") }
                    size(plaster ? "Plaster thickness" : "Wall thickness", mold.wall, mold, "Change Wall") { $0.wall = $1 }
                }
                Section("Seam · where the mold opens") {
                    Picker("Opens", selection: Binding(get: { partingTag(mold.parting) }, set: { tag in
                        if let choice = model.moldPartingChoices.first(where: { partingTag($0.parting) == tag }) {
                            model.setMoldSeam(mold.id, choice.parting)
                        }
                    })) {
                        ForEach(model.moldPartingChoices, id: \.title) { Text($0.title).tag(partingTag($0.parting)) }
                    }
                    size("Move it by", mold.partingOffset, mold, "Move Seam") { $0.partingOffset = $1 }
                    if !plaster { Picker("Pieces", selection: Binding(get: { mold.pieces }, set: { n in model.updateMold(mold.id, "Change Pieces") { $0.pieces = n } })) {
                        Text("Two halves").tag(2)
                        Text("Four pieces").tag(4)
                    }
                    .help("Four pieces cut each half again across a second plane: each piece is pulled out sideways as well as away, so more shapes let go")
                    }
                    if mold.pieces == 4 {
                        // The second plane is square to an axis other than the parting plane's.
                        let partingAxis: MoldAxis? = result.flatMap { r in MoldAxis.allCases.first { abs(simd_dot(r.partingNormal, $0.vector)) > 0.5 } }
                        Picker("Second cut", selection: Binding(get: { mold.cross }, set: { c in model.updateMold(mold.id, "Change Second Cut") { $0.cross = c } })) {
                            Text("Automatic").tag(MoldAxis?.none)
                            ForEach(MoldAxis.allCases.filter { $0 != partingAxis }, id: \.self) { Text($0.sidesWords).tag(MoldAxis?.some($0)) }
                        }
                        .help("The second plane, through the middle of the body. Automatic picks one that holds the pour direction, so the pour hole and vents are cut lengthways")
                    }
                }
                if plaster {
                    Section("Formwork") {
                        LabeledContent("Shrinkage %") {
                            ExpressionField(text: mold.shrinkage) { v in model.updateMold(mold.id, "Change Shrinkage") { $0.shrinkage = v.isEmpty ? "0" : v } }
                        }
                        .help("How much your clay shrinks from wet to fired: the body is made that much bigger. Slip is often 10 to 14 %.")
                        size("Printed walls", mold.shell, mold, "Change Printed Walls") { $0.shell = $1 }
                        size("Fit clearance", mold.keyClearance, mold, "Change Clearance") { $0.keyClearance = $1 }
                    }
                }
                Section(plaster ? "Pour hole · where the slip goes in" : "Pour hole · where you pour") {
                    Picker("Side", selection: Binding(get: { mold.up }, set: { d in model.updateMold(mold.id, "Change Pour Direction") { $0.up = d } })) {
                        ForEach(MoldDirection.allCases, id: \.self) { Text($0.sideWords).tag($0) }
                    }
                    .help(plaster ? "The side that is up while the slip is poured: the pour hole starts at the body's highest point there"
                          : "The side that is up while the \(mold.casting.pourWord) is poured: the pour hole goes in at the body's highest point there")
                    size("Diameter", mold.gateDiameter, mold, "Change Pour Hole") { $0.gateDiameter = $1 }
                    LabeledContent("Position") {
                        HStack(spacing: DS.Spacing.space3) {
                            Text(mold.gatePoint == nil ? "Highest point" : "By hand").foregroundStyle(.secondary)
                            if mold.gatePoint != nil {
                                Button("Reset") { model.updateMold(mold.id, "Reset Pour Hole") { $0.gatePoint = nil } }.controlSize(.small)
                            }
                        }
                    }
                }
                if !plaster { Section("Vents · where air escapes") {
                    size("Diameter", mold.ventDiameter, mold, "Change Vents") { $0.ventDiameter = $1 }
                    if mold.vents.isEmpty {
                        Text("None. Add one at the top of a pocket where air would be trapped.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(mold.vents.enumerated()), id: \.offset) { i, v in
                        LabeledContent("Vent \(i + 1)") {
                            HStack(spacing: DS.Spacing.space3) {
                                Text(String(format: "%.0f, %.0f, %.0f", v.x, v.y, v.z)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Button { model.updateMold(mold.id, "Remove Vent") { $0.vents.remove(at: i) } } label: { Icon("x", size: 12) }
                                    .buttonStyle(.borderless)
                                    .help("Remove this vent")
                                    .accessibilityLabel("Remove Vent \(i + 1)")
                            }
                        }
                    }
                } }
                Section("Keys · bumps that line the pieces up") {
                    Toggle("Keys on the seam", isOn: Binding(get: { mold.keys }, set: { v in model.updateMold(mold.id, v ? "Add Keys" : "Remove Keys") { $0.keys = v } }))
                    if mold.keys {
                        size("Size", mold.keyDiameter, mold, "Change Keys") { $0.keyDiameter = $1 }
                        if !plaster { size("Clearance", mold.keyClearance, mold, "Change Key Clearance") { $0.keyClearance = $1 } }
                    }
                }
                Section("View") {
                    if plaster {
                        Picker("Show", selection: Binding(get: { model.moldPlasterView }, set: { model.showMoldPlaster($0) })) {
                            Text("First pour").tag(MoldPlasterView.pour1)
                            Text("Second pour").tag(MoldPlasterView.pour2)
                            Text("Plaster mold").tag(MoldPlasterView.plaster)
                        }
                    }
                    LabeledContent("Pull apart") {
                        Slider(value: $model.moldOpenAmount, in: 0...1)
                            .disabled(result?.isBuilt != true)
                    }
                }
                Section("This Mold") {
                    LabeledContent("Name") {
                        ExpressionField(text: mold.name, monospaced: false, completes: false) { v in
                            model.updateMold(mold.id, "Rename Mold") { $0.name = v.isEmpty ? $0.name : v }
                        }
                    }
                    LabeledContent("Body", value: model.bodies.first { $0.id == mold.body }?.name ?? "missing")
                }
            }
            .formStyle(.grouped)
            ExportFooter(model: model, title: "Export Mold…", help: "Save the pieces, laid out for printing, as STL, 3MF or STEP",
                         missing: model.moldExportMissing) {
                model.exportMoldHalves()
            }
        } else if model.bodies.isEmpty {
            PanelEmpty(title: "Nothing to make a mold of yet", text: "Make a body first.", button: "Go to Design") { model.setWorkspace(.design) }
        } else {
            PanelEmpty(title: "Choose what to cast",
                       text: "Click a body in the view, or Make Mold beside its name at the left. You get a mold to print, for silicone, resin or plaster. Molds are experimental.")
        }
    }

    /// A size field: the text is an expression like any other size, so a parameter can be used.
    private func size(_ label: String, _ text: String, _ mold: MoldSetup, _ action: String, _ set: @escaping (inout MoldSetup, String) -> Void) -> some View {
        LabeledContent(label) {
            ExpressionField(text: text) { v in model.updateMold(mold.id, action) { set(&$0, v) } }
        }
    }

    private func partingTag(_ p: MoldParting) -> String {
        switch p {
        case .middle(let axis): "middle-\(axis.rawValue)"
        case .plane(.xy): "plane-xy"
        case .plane(.xz): "plane-xz"
        case .plane(.yz): "plane-yz"
        case .plane(.plane(let id)): "plane-\(id)"
        case .plane(.face(let ref)): "face-\(ref.body)-\(ref.face)"
        }
    }
}

extension MoldDirection {
    /// The side of the part in words, with its axis for who works by them.
    var sideWords: String {
        switch self {
        case .plusX: "Right (+X)"
        case .minusX: "Left (-X)"
        case .plusY: "Back (+Y)"
        case .minusY: "Front (-Y)"
        case .plusZ: "Top (+Z)"
        case .minusZ: "Bottom (-Z)"
        }
    }
}

/// Whether the halves can let go of the body: how much of it catches or runs straight, and what the colours on the body mean.
private struct MoldCheckRows: View {
    let model: DocumentModel
    let analysis: MoldAnalysis

    var body: some View {
        LabeledContent("Catches") {
            Text(analysis.hasUndercuts ? String(format: "%d face%@, %.0f%%", analysis.undercutFaces.count, analysis.undercutFaces.count == 1 ? "" : "s", analysis.undercutShare * 100) : "None")
                .foregroundStyle(analysis.hasUndercuts ? Color.red : Color.secondary)
        }
        .help("Faces that lean back and hold on to the mold (undercuts). Silicone can be peeled off a mild one, a rigid cast can't")
        LabeledContent("Straight sides", value: String(format: "%.0f%% of the surface", analysis.noDraftShare * 100))
            .help("Faces that run straight along the pull (no draft). Silicone doesn't mind, a rigid cast can stick. Lean them 1° to 2° with Draft in Design")
        if model.moldCheckView {
            HStack(spacing: DS.Spacing.space5) {
                legend("Lets go", MoldAnalysis.Release.free)
                legend("Straight", .noDraft)
                legend("Catches", .undercut)
            }
            .font(.callout)
        }
        Button(model.moldCheckView ? "Back to the Mold" : "Show Where It Catches") { model.toggleMoldCheck() }
            .controlSize(.small)
    }

    private func legend(_ title: String, _ release: MoldAnalysis.Release) -> some View {
        let c = DocumentModel.releaseColor(release)
        return HStack(spacing: DS.Spacing.space1) {
            Circle().fill(Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))).frame(width: 9, height: 9)
            Text(title).foregroundStyle(.secondary)
        }
    }
}

extension MoldCasting {
    /// What is poured in, in the middle of a sentence.
    var pourWord: String { self == .resin ? "resin" : "silicone" }
}

/// What the mold comes to: an error in words, the warnings, and the numbers worth having (the silicone to mix, the size of the block).
private struct MoldResultRows: View {
    let model: DocumentModel
    let mold: MoldSetup
    let result: MoldResult?

    var body: some View {
        if model.moldBuilding, result == nil {
            HStack { ProgressView().controlSize(.small); Text("Making the mold…") }
        } else if let result {
            let answer = DocumentModel.moldAnswer(result)
            PanelVerdict(words: answer.words, tone: answer.tone, line: answer.line).textSelection(.enabled)
            ForEach(result.warnings, id: \.self) { PanelMessage($0) }
            if result.error != nil {
                EmptyView()
            } else if let plaster = result.plaster {
                ForEach(Array(zip(plaster.plasterGrams, plaster.waterGrams).enumerated()), id: \.offset) { i, mix in
                    LabeledContent("Pour \(i + 1)", value: String(format: "%.0f g plaster, %.0f g water", mix.0, mix.1))
                        .help("Pottery plaster at 70 parts water to 100 plaster by weight. Mix about a tenth more, and follow the bag.")
                }
                LabeledContent("Slip", value: Self.millilitres(result.cavityVolume))
                    .help("What the plaster mold holds: the body and the pour hole. You keep topping up while the plaster drinks.")
                LabeledContent("Mold size", value:String(format: "%.0f × %.0f × %.0f mm", result.blockSize.x, result.blockSize.y, result.blockSize.z))
                LabeledContent("To print", value: "2 trays, 2 walls")
                if mold.shrinkage == "0" {
                    PanelMessage("Clay shrinks as it dries and fires, and this mold makes no room for that. Set Shrinkage under Formwork.")
                }
            } else {
                // The cavity holds the body, the gate and the vents: this is the silicone (or resin) to mix, plus a little to spare.
                LabeledContent(mold.casting == .resin ? "Resin to mix" : "Silicone to mix", value: "About \(Self.millilitres(result.cavityVolume))")
                    .help("What the mold holds: the body, the pour hole and the vents. Mix a little more than this.")
                LabeledContent("Mold size", value: String(format: "%.0f × %.0f × %.0f mm", result.blockSize.x, result.blockSize.y, result.blockSize.z))
            }
            PanelMessage("Experimental. Look the pieces over before you print them, and try a small cast first.", tone: .plain)
            if model.moldBuilding {
                HStack { ProgressView().controlSize(.small); Text("Updating…").foregroundStyle(.secondary) }
            }
        }
    }

    static func millilitres(_ mm3: Double) -> String {
        let ml = mm3 / 1000
        return ml < 10 ? String(format: "%.1f mL", ml) : String(format: "%.0f mL", ml)
    }
}

// MARK: - Export

#if os(macOS)
extension DocumentModel {
    /// Writes the pieces of the active mold, laid out for printing (see `MoldBuilder.printLayout`): as one file or one each.
    func exportMoldHalves() {
        guard let mold = activeMold, let built = moldResults[mold.id], built.isBuilt else {
            alert = AlertInfo(title: "There is nothing to export", message: "The mold has not been built. Fix what the Mold panel says first.")
            return
        }
        let placed = MoldBuilder.printLayout(built)
        let noun = mold.kind == .plaster || mold.pieces == 4 ? "pieces" : "halves"
        guard placed.count == built.pieces.count else { return }
        exportPieces(placed, name: mold.name, noun: noun)
    }
}
#endif

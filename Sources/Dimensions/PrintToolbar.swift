// The Print workspace's tools: everything about getting the part printed, in one row. The printer (Settings ▸ Printing's),
// the filament, the print check, the layers, Lay on Floor, Split for a part too big for the bed, and the hand-off to Bambu Studio.
// While Print is open the bed is drawn round the part and the print check is open (see setWorkspace).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI

struct PrintToolbar: View {
    @Bindable var model: DocumentModel

    var body: some View {
        SectionRow(sections: sections)
            .workspaceRowHeight()
            .fixedSize()
    }

    var sections: [ToolSection] {
        [ToolSection("printer", systemBackground: true) { MoldGroup(title: "Printer") { AppPrinterMenu(model: model) } },
         ToolSection("filament") {
             MoldGroup(title: "Colour & Filament") {
                 ToolButton(title: "Colour & Filament", icon: "palette", active: model.showInspector && model.showAppearance,
                            help: "The filament each body is printed in: its colour, and how strong and heavy it is") { model.toggleAppearanceColumn() }
             }
         },
         ToolSection("check") {
             MoldGroup(title: "Check") {
                 ToolButton(title: "Check", icon: "list-checks", active: model.showPrintCheck,
                            help: "What is likely to go wrong when printed") { model.showPrintCheck.toggle() }
             }
         },
         ToolSection("preview") {
             MoldGroup(title: "Preview") {
                 ToolButton(title: "Layers", icon: "layers", active: model.printPreview,
                            help: "Show the part as printed, layer by layer") { model.setPrintPreview(!model.printPreview) }
                     .disabled(!model.visualStyle.isShaded)
             }
         },
         ToolSection("arrange") {
             MoldGroup(title: "Arrange") {
                 ToolButton(title: DesignTool.layOnFloor.rawValue, icon: DesignTool.layOnFloor.symbol,
                            active: model.pendingTool == .layOnFloor, help: DesignTool.layOnFloor.help) { model.run(.layOnFloor) }
                 TurnOnBedButton(model: model)
             }
         },
         ToolSection("split") {
             MoldGroup(title: "Split") {
                 ToolButton(title: "Split", icon: "puzzle", help: "Cut a part that is too big for the bed into pieces") {
                     model.setWorkspace(.split)
                 }
             }
         },
         ToolSection("send") {
             MoldGroup(title: "Send") {
                 ToolButton(title: "Bambu Studio", icon: "send", help: "Open the part in Bambu Studio to slice and print") {
                     model.openInBambuStudio()
                 }
                 ToolButton(title: "Export", icon: "download", help: "Save the part as STL, 3MF or STEP") { model.exportWithDialog() }
             }
         }]
    }

    /// The status bar's words in Print: what the shown bodies weigh, and cost, in their filament.
    static func statusText(_ model: DocumentModel) -> String {
        guard let grams = model.filamentGrams() else { return "Nothing to print yet" }
        return "About \(PrintCheckPanel.gramsText(grams)) of \(model.filamentLabel)"
            + (PrintCheckPanel.costText(grams).map { ", \($0)" } ?? "")
    }
}

/// Arrange ▸ Turn on bed: turns the part about the vertical on the bed, by a slider or a typed angle, and Fit diagonally finds the
/// turn that fits. Print placement only: the model and its timeline stay as they are.
private struct TurnOnBedButton: View {
    @Bindable var model: DocumentModel
    @State private var open = false
    @State private var note: String?

    var body: some View {
        ToolButton(title: "Turn on Bed", icon: "rotate-ccw", active: open || model.document.printTurn != 0,
                   help: "Turn the part on the printer's bed, to see whether it fits. Only for printing: the design is not changed") {
            note = nil
            open.toggle()
        }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: DS.Spacing.space4) {
                Text("Turn on Bed").font(.headline)
                HStack {
                    Slider(value: Binding(get: { model.document.printTurn }, set: { model.setPrintTurn(($0 * 2).rounded() / 2) }),
                           in: -180...180)
                    TextField("Angle", value: Binding(get: { model.document.printTurn }, set: { model.setPrintTurn($0) }),
                              format: .number.precision(.fractionLength(0...1)))
                        .frame(width: 56)
                        .multilineTextAlignment(.trailing)
                    Text("°")
                }
                HStack {
                    Button("Fit Diagonally") { note = DocumentModel.fitDiagonallyNote(model.fitDiagonally()) }
                    Button("Reset") { note = nil; model.setPrintTurn(0) }
                        .disabled(model.document.printTurn == 0)
                }
                if let note {
                    Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Text("Only where it sits on the bed: the design is not changed. The check, the layers and the export follow the turn.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(DS.Spacing.space5)
            .frame(width: 300)
        }
    }
}

/// The printer the part is checked against, as Settings ▸ Printing chooses it: Bambu Studio's, one from the list, or a typed volume.
private struct AppPrinterMenu: View {
    @Bindable var model: DocumentModel
    @AppStorage(Preferences.printer) private var printerID = Preferences.defaultPrinterID
    @Environment(\.toolsOnTint) private var onTint
    @Environment(\.toolsInk) private var toolsInk

    var body: some View {
        let ink = onTint ? toolsInk : Color.primary
        let v = Preferences.printerVolume
        Menu {
            Picker("Printer", selection: Binding(get: { Preferences.printerID }, set: { id in
                printerID = id
                model.printLayoutChanged(fit: true)  // the bed is another size, and the part may lie another way on it
            })) {
                Section { Text("As in Bambu Studio").tag(Preferences.bambuStudioPrinterID) }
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
            HStack(spacing: DS.Spacing.space3) {
                Icon("printer", size: 16, renderedStroke: Icon.toolStroke)
                VStack(alignment: .leading, spacing: 0) {
                    Text(Preferences.printerTitle).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if Preferences.printerIsFallback {
                        // Bambu Studio couldn't be read: the size is a stand-in, said in orange so it isn't taken for the real printer.
                        Text("\(Int(v.x)) × \(Int(v.y)) × \(Int(v.z)) mm?").font(.system(size: 10)).foregroundStyle(.orange).lineLimit(1)
                    } else {
                        Text("\(Int(v.x)) × \(Int(v.y)) × \(Int(v.z)) mm").font(.system(size: 10)).opacity(0.7).lineLimit(1)
                    }
                }
                Icon("chevron-down", size: 8, weight: .medium).opacity(0.7)
            }
            .foregroundStyle(ink)
            .frame(maxWidth: 190, minHeight: ToolListMetrics.toolMinHeight)
            .padding(.horizontal, DS.Spacing.space3)
            .id(printerID)  // its name and size follow a change made in Settings too
        }
        .ribbonMenuStyle()
        .fixedSize()
        .toolTip("The printer the part has to fit, the same as in Settings ▸ Printing")
    }
}

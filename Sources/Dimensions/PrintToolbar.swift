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
                model.overlayRevision += 1  // the bed is drawn again at its new size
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

// The Print workspace's tools: the printer (Settings ▸ Printing's), the filament, the layers, Split for a part too big for the bed, the
// side that lies on the bed (SideDown.swift), the Fit and Order Summary panels (PrintTools.swift), Test Piece (FitSpotTool.swift),
// Bolt Fit (BoltFitPanel.swift) and Drawing (DrawingTool.swift). The check, the turn on the bed and the export are in the panel at the
// right (PrintViews.swift).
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
        #if os(macOS)
        return shared + own
        #else
        return shared
        #endif
    }

    #if os(macOS)
    private var own: [ToolSection] {
        let nothing = model.printBodies.isEmpty
        return [
            ToolSection("side") {
                MoldGroup(title: "This Side Down") {
                    ToolButton(title: "This Side Down", icon: "side-down", active: model.pickingSideDown && !model.pickingGoodFace,
                               help: nothing ? "Show a body first: there is nothing to put on the bed"
                                   : "Click the flat face that should lie on the bed. The design doesn't change") { model.toggleSideDownPick() }
                        .disabled(nothing)
                    PopoverToolButton(title: "Compare Sides", icon: "compare-sides",
                                      help: nothing ? "Show a body first: there is nothing to put on the bed"
                                          : "What each side down costs: supports, strength, and how the face you care about comes out",
                                      shown: $model.showSideCompare, marked: model.pickingGoodFace) {
                        SideComparePanel(model: model, close: $0)
                    }
                    .disabled(nothing)
                    ToolButton(title: "Arrange", icon: "arrange", active: model.arrangingPlate,
                               help: nothing ? "Show a body first: there is nothing on the plate"
                                   : "Drag the bodies to where you want them on the plate, or onto the next one. It is kept with the part") { model.toggleArrangingPlate() }
                        .disabled(nothing)
                }
            },
            ToolSection("paint") {
                MoldGroup(title: "Paint") {
                    PopoverToolButton(title: "Paint", icon: "paint",
                                      help: nothing ? "Show a body first: there is nothing to paint"
                                          : "Print single faces in another colour, rough, ironed, or without supports",
                                      shown: Binding(get: { model.showPaint }, set: { model.togglePaint($0) }), marked: model.paintBrush != nil) {
                        PaintPanel(model: model, close: $0)
                    }
                    .disabled(nothing)
                }
            },
            ToolSection("fit") {
                MoldGroup(title: "Fit") {
                    PopoverToolButton(title: "Fit", icon: "fit", help: "How much room your printer needs between parts that slide together") {
                        FitPanel(close: $0)
                    }
                    PopoverToolButton(title: "Test Piece", icon: "test-piece",
                                      help: nothing ? "Show a body first: there is nothing to print"
                                          : "Print only the spot that has to fit, and correct its size before you print the whole part",
                                      shown: Binding(get: { model.showFitPiece }, set: { model.toggleFitPiece($0) }),
                                      marked: model.pickingFitSpot) {
                        FitPiecePanel(model: model, close: $0)
                    }
                    .disabled(nothing)
                    PopoverToolButton(title: "Bolt Fit", icon: "bolt", help: "How wide holes and nut pockets have to be for real bolts, on your printer") {
                        BoltFitPanel(close: $0)
                    }
                }
            },
            ToolSection("order") {
                MoldGroup(title: "Order Summary") {
                    PopoverToolButton(title: "Order Summary", icon: "file-text",
                                      help: nothing ? "Show a body first: there is nothing to order"
                                          : "Material, colour, settings and weight, to send to a print service") { _ in OrderPanel(model: model) }
                        .disabled(nothing)
                    PopoverToolButton(title: "To Buy", icon: "to-buy",
                                      help: "The screws, nuts, inserts, magnets and bearings this part needs, and a page that shows how it goes together") { _ in
                        HardwarePanel(model: model)
                    }
                    PopoverToolButton(title: "Prints & Spools", icon: "print-log",
                                      help: "What you printed and how it went, and how much is left on each spool") { PrintLogPanel(model: model, close: $0) }
                }
            },
            ToolSection("drawing") {
                MoldGroup(title: "Drawing") {
                    ToolButton(title: "Drawing", icon: "drawing",
                               help: nothing ? "Show a body first: there is nothing to draw"
                                   : "One page with the front, top and side of the part and its sizes, as a PDF or on paper") { model.openDrawing() }
                        .disabled(nothing)
                }
            },
        ]
    }
    #endif

    private var shared: [ToolSection] {
        [ToolSection("printer", systemBackground: true) { MoldGroup(title: "Printer") { AppPrinterMenu(model: model) } },
         ToolSection("filament") {
             MoldGroup(title: "Colour & Filament") {
                 ToolButton(title: "Colour & Filament", icon: "palette", active: model.showInspector && model.showAppearance,
                            help: "The filament each body is printed in: its colour, and how strong and heavy it is") { model.toggleAppearanceColumn() }
             }
         },
         ToolSection("preview") {
             MoldGroup(title: "Preview") {
                 ToolButton(title: "Layers", icon: "layers", active: model.printPreview,
                            help: model.visualStyle.isShaded ? "Show the part as printed, layer by layer"
                                : "Layers need a shaded view: choose one under View ▸ Visual Style") { model.setPrintPreview(!model.printPreview) }
                     .disabled(!model.visualStyle.isShaded)
             }
         },
         ToolSection("split") {
             MoldGroup(title: "Split") {
                 ToolButton(title: "Split", icon: "split-part", help: "Cut a part that is too big for the bed into pieces") {
                     model.setWorkspace(.split)
                 }
             }
         }]
    }

    /// The status bar's words, in every workspace: what printing the shown bodies takes, and costs, in their filament. Sliced as they are
    /// now, it is the slicer's weight, as in Print's panel. Else it is the bodies alone, and says so: with supports and filament changes a
    /// print can take many times that.
    static func statusText(_ model: DocumentModel, estimate: PrintEstimator.Status? = nil) -> String {
        guard let words = statusWords(model, estimate: estimate) else { return "Nothing to print yet" }
        return words.weight + words.rest
    }

    /// The same words in two parts, for the pill that shows them: the grams and the filament, which it says large, and what comes after
    /// (the cost, "parts only"). Nil with nothing to print.
    static func statusWords(_ model: DocumentModel, estimate: PrintEstimator.Status? = nil) -> (weight: String, rest: String)? {
        guard let own = model.filamentGrams() else { return nil }
        func words(_ grams: Double, _ filament: String) -> (weight: String, rest: String) {
            ("About \(PrintCheckPanel.gramsText(grams)) of \(filament)", PrintCheckPanel.costText(grams).map { ", \($0)" } ?? "")
        }
        switch estimate ?? model.estimateStatus {
        case .ready(let e): return words(e.grams, model.weighedFilament)
        case .working: return ("Slicing…", "")
        case .idle, .failed:
            let parts = words(own, model.filamentLabel)
            return (parts.weight, parts.rest + ", parts only")
        }
    }

    static func statusHelp(_ model: DocumentModel) -> String {
        switch model.estimateStatus {
        case .ready: "All the filament the print takes, supports and colour changes included, as Bambu Studio sliced it"
        case .working: "Bambu Studio is slicing the part to say how long it takes and what it weighs"
        case .idle, .failed: "A rough weight of the parts alone, with \(PrintCheckPanel.settingsText(of: model)). Supports and what is thrown away for colour changes come on top. "
            + "Print has Bambu Studio work out the whole"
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
            PrinterMenuLabel(title: Preferences.printerTitle, size: "\(Int(v.x)) × \(Int(v.y)) × \(Int(v.z)) mm", isGuess: Preferences.printerIsFallback)
                .foregroundStyle(ink)
                .id(printerID)  // its name and size follow a change made in Settings too
        }
        .ribbonMenuStyle()
        .fixedSize()
        .hoverFill(in: Capsule())
        .toolTip("The printer the part has to fit, the same as in Settings ▸ Printing")
    }
}

/// The printer's button in Print and in Split: its name without the maker's, and the bed's size under it.
struct PrinterMenuLabel: View {
    let title: String
    let size: String
    /// Bambu Studio couldn't be read: the size is a stand-in, said in orange so it isn't taken for the real printer.
    var isGuess = false

    static func shortName(_ title: String) -> String {
        guard let maker = PrinterPreset.makers.first(where: { title.hasPrefix($0 + " ") }) else {
            return title.prefix(1).uppercased() + title.dropFirst()  // "your printer", which is written for the middle of a sentence
        }
        return String(title.dropFirst(maker.count + 1))
    }

    var body: some View {
        HStack(spacing: DS.Spacing.space3) {
            Icon("printer", size: 16, renderedStroke: Icon.toolStroke)
            VStack(alignment: .leading, spacing: 0) {
                Text(Self.shortName(title)).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if isGuess {
                    Text(size + "?").font(.system(size: 10)).foregroundStyle(.orange).lineLimit(1)
                } else {
                    Text(size).font(.system(size: 10)).opacity(0.7).lineLimit(1)
                }
            }
            Icon("chevron-down", size: 8, weight: .medium).opacity(0.7)
        }
        .frame(maxWidth: 260, minHeight: ToolListMetrics.toolMinHeight)  // no printer's name is this long; a typed one could be
        .padding(.horizontal, DS.Spacing.space5)
        .contentShape(.rect)  // the gaps between the words open it too
    }
}

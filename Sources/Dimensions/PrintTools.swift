// Print's tools that open a small panel under their button: Fit (print a test once, say which hole the peg fits) and Order Summary
// (what a print service needs to know, ready to copy). Mac only, like Print's panels.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import CADKernel
import SwiftUI

/// A toolbar button that opens a panel under it.
struct PopoverToolButton<Content: View>: View {
    let title: String
    let icon: String
    let help: String
    /// Whether it is open, for a panel that something else opens too; without it the button keeps that itself.
    var shown: Binding<Bool>? = nil
    /// Marked although its panel is closed: what it started is waiting for a click.
    var marked = false
    @ViewBuilder let content: (_ close: @escaping () -> Void) -> Content
    @State private var open = false

    var body: some View {
        let open = shown ?? $open
        ToolButton(title: title, icon: icon, active: open.wrappedValue || marked, help: help) { open.wrappedValue.toggle() }
            .popover(isPresented: open, arrowEdge: ToolListMetrics.arrowEdge) {
                content { open.wrappedValue = false }
                    .environment(\.toolsOnTint, false)
                    .padding(DS.Spacing.space6)
                    .frame(width: 320)
            }
    }
}

/// How much room printed parts need to slide together, found with one small print. Settings ▸ Printing keeps the same number.
struct FitPanel: View {
    let close: () -> Void
    @AppStorage(Preferences.fitClearance) private var fit = 0.2
    @AppStorage(Preferences.filamentFits) private var filaments = FilamentFits()
    @Environment(\.newDocument) private var newDocument

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            Text("Fit").font(.headline)
            Text("How much room your printer needs between two parts that slide together. Find it once with a small print.")
                .foregroundStyle(.secondary)
            Text("1. Print the test: a plate with five holes and a peg.")
            Button("Open Fit Test") {
                close()
                PartWindows.open { newDocument { CADFile(document: .fitTest()) } }
            }
            Text("2. Which hole does the peg slide into snugly?")
            Picker("Hole", selection: $fit) {
                ForEach(Array(CADDocument.fitTestClearances.enumerated()), id: \.element) { i, c in
                    Text(Self.holeWords(dots: i + 1, clearance: c)).tag(c)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text("Magnet holes, threads and Split's joints made from now on use it. What is already in the part stays as it is.")
                .font(.caption).foregroundStyle(.secondary)
            if !filaments.isEmpty {
                Divider()
                Text("Found with test pieces").font(.subheadline.weight(.semibold))
                FilamentFitList()
                Text("Parts in these filaments use their own number instead.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    static func holeWords(dots: Int, clearance: Double) -> String {
        "\(dots) dot\(dots == 1 ? "" : "s"): \(String(format: "%g", clearance)) mm each side"
    }
}

/// What someone else needs to know to print the part: a print service, or a friend with a printer.
struct OrderSummary: Equatable {
    struct Piece: Equatable {
        var name: String
        /// As it lies on the bed, mm.
        var size: SIMD3<Double>
        var filament: String
        var color: String?
        /// Those of painted faces and of changes at a height: more filaments to load.
        var moreColors: [String] = []
        /// How many of it are in the file.
        var count = 1

        var title: String { name + (count > 1 ? " × \(count)" : "") }
    }

    var part: String
    var pieces: [Piece]
    var layer: Double
    var walls: Int
    /// 0 to 1.
    var infill: Double
    /// The layers, walls and infill come from Bambu Studio, rather than being the usual ones.
    var settingsKnown: Bool
    /// Of one set, in grams.
    var grams: Double
    /// The weight is Bambu Studio's, from slicing the part, rather than the app's own.
    var sliced = false
    var quantity = 1

    var settings: String {
        "\(String(format: "%g", (layer * 100).rounded() / 100)) mm layers, \(walls) wall\(walls == 1 ? "" : "s"), \(Int((infill * 100).rounded())) % infill"
    }

    var weight: String {
        "about \(PrintCheckPanel.gramsText(grams * Double(quantity)))"
            + (quantity > 1 ? " (\(PrintCheckPanel.gramsText(grams)) each)" : "")
    }

    static func sizeText(_ v: SIMD3<Double>) -> String {
        [v.x, v.y, v.z].map { String(format: "%g", ($0 * 10).rounded() / 10) }.joined(separator: " × ") + " mm"
    }

    static func material(_ piece: Piece) -> String {
        guard !piece.moreColors.isEmpty else { return piece.filament + (piece.color.map { ", \($0)" } ?? "") }
        let all = [piece.color ?? "any colour"] + piece.moreColors
        return "\(piece.filament), \(all.dropLast().joined(separator: ", ")) and \(all.last!)"
    }

    /// As one message to paste.
    var text: String {
        var lines = ["Part: \(part)", "Quantity: \(quantity)"]
        if pieces.count == 1, let only = pieces.first {
            lines += ["Size: \(Self.sizeText(only.size))", "Material: \(Self.material(only))"]
        } else {
            lines.append("Pieces in the file: \(pieces.reduce(0) { $0 + $1.count })")
            lines += pieces.map { "- \($0.title):\(Self.sizeText($0.size)), \(Self.material($0))" }
        }
        lines += ["Print settings: \(settings)", "Weight: \(weight)"]
        return lines.joined(separator: "\n")
    }
}

extension DocumentModel {
    /// The shown bodies as an order; nil with nothing to print.
    /// `quantity`: nil is as many as Print makes of a single body, else one set of everything on the plates.
    func orderSummary(quantity: Int? = nil, estimate: PrintEstimator.Status? = nil) -> OrderSummary? {
        guard let scene = printScene, var grams = filamentGrams() else { return nil }
        // Sliced, it is the slicer's weight, as Print's panel says it.
        var sliced = false
        if case .ready(let e) = estimate ?? estimateStatus { grams = e.grams; sliced = true }
        let single = printBodies.count == 1, count = printBodies.first.map { document.printPlan.count(of: $0.id) } ?? 1
        let quantity = quantity ?? (single ? count : 1)
        if single { grams /= Double(count) }
        let process = printProcess
        let pieces = zip(printBodies, scene.flat).map { body, laid in
            let line = filamentLine(of: body.id), own = displayColor(of: body.id)
            let more = Set(faceColors(of: body.id).values).union(document.printChoices.colorChanges(of: body.id).compactMap(\.color))
            return OrderSummary.Piece(name: body.name, size: laid.size, filament: line ?? "PLA",
                                      color: own.map { Self.colorName($0, line: line) },
                                      moreColors: more.filter { $0 != own }.map { Self.colorName($0, line: line) }.sorted(),
                                      count: single ? 1 : document.printPlan.count(of: body.id))
        }
        return OrderSummary(part: partName, pieces: pieces, layer: printLayerHeight,
                            walls: process?.wallLoops ?? FilamentEstimate.walls, infill: process?.infill ?? FilamentEstimate.infill,
                            settingsKnown: process != nil, grams: grams, sliced: sliced, quantity: max(1, quantity))
    }

    /// The filament's own name for a colour ("Mistletoe Green"), else its code.
    private static func colorName(_ color: BodyColor, line: String?) -> String {
        AppearancePanel.filamentLines.first { $0.name == line }?.colors.first { $0.color == color }?.name ?? color.hex
    }
}

struct OrderPanel: View {
    let model: DocumentModel
    /// Nil until it is changed here.
    @State private var quantity: Int?
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            Text("Order Summary").font(.headline)
            if let order = model.orderSummary(quantity: quantity) {
                Text("What a print service needs to know. Send it with the exported file.").foregroundStyle(.secondary)
                Stepper("Quantity: \(order.quantity)", value: Binding(get: { order.quantity }, set: { quantity = $0 }), in: 1...999)
                if order.pieces.count == 1, let only = order.pieces.first {
                    fact("Size", OrderSummary.sizeText(only.size))
                    fact("Material", OrderSummary.material(only))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
                            ForEach(Array(order.pieces.enumerated()), id: \.offset) { _, p in
                                fact(p.title, OrderSummary.sizeText(p.size) + "\n" + OrderSummary.material(p))
                            }
                        }
                    }
                    .frame(maxHeight: 160)
                }
                fact("Print settings", order.settings)
                fact("Weight", order.weight)
                Text((!model.document.printChoices.isEmpty ? "The settings are the ones chosen for this part." : order.settingsKnown ? "The settings are Bambu Studio's." : "Bambu Studio couldn't be read, so these are the usual settings.")
                    + (order.sliced ? " The weight is from slicing it, supports included." : " The weight is a rough one of the parts alone: supports and what is thrown away for colour changes come on top."))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(copied ? "Copied" : "Copy as Text") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(order.text, forType: .string)
                    }
                    Spacer()
                    Button("Export…") { model.exportWithDialog() }.help("Save the file that goes with it")
                }
                .onChange(of: order) { copied = false }
            } else {
                Text("Show a body first: hidden ones aren't printed.").foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name)
            Spacer(minLength: DS.Spacing.space5)
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)  // else "(4.8 g each)" is cut off instead of going on a second line
        }
    }
}

extension DocumentModel {
    /// Goes to the faces a finding is about, in Design where they can be changed: selected, and looked at aslant, so that a thin wall
    /// shows its thickness and an underside what is above it.
    func showInDesign(_ finding: DesignFinding) {
        guard sketchSession == nil else { return }
        setWorkspace(.design)
        if pendingTool != nil { cancelTool() }
        let all = picks(for: finding), faces = all.filter(\.isFace)
        guard !all.isEmpty else { return }
        selectedFeature = nil
        selection = faces.isEmpty ? all : faces
        if let first = faces.first { zoomToFace(first, aslant: true) }
    }
}
#endif

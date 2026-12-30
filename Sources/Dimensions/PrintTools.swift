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
        /// Nil: none was chosen.
        var filament: String?
        var color: String?
        /// Those of painted faces, inlays and changes at a height: more filaments to load.
        var moreColors: [String] = []
        /// How many of it are in the file.
        var count = 1

        var title: String { name + (count > 1 ? " × \(count)" : "") }
    }

    /// One more thing to know: "Brim", "round the outside".
    struct Detail: Equatable { var title: String, value: String }

    var part: String
    var pieces: [Piece]
    /// Which way up, and whatever is set for this part besides the layers, the walls and the infill.
    var details: [Detail] = []
    /// One wall that winds up.
    var isVase = false
    var layer: Double
    var walls: Int
    /// 0 to 1.
    var infill: Double
    /// The layers, walls and infill come from Bambu Studio, rather than being the usual ones.
    var settingsKnown: Bool
    /// Of everything in the file, in grams.
    var grams: Double
    /// The weight is Bambu Studio's, from slicing the part, rather than the app's own.
    var sliced = false
    /// How many times the file is to be printed. The copies in it are not counted again.
    var quantity = 1

    /// How many pieces the file holds, copies included.
    var inFile: Int { pieces.reduce(0) { $0 + $1.count } }

    var settings: String {
        "\(Self.mm(layer, 100)) mm layers, " + (isVase ? "spiral vase: one outer wall that winds up, with a solid bottom, no top, no supports and no infill"
            : "\(walls) wall\(walls == 1 ? "" : "s"), \(Int((infill * 100).rounded())) % infill")
    }

    var weight: String {
        "about \(PrintCheckPanel.gramsText(grams * Double(quantity)))"
            + (quantity > 1 ? " (\(PrintCheckPanel.gramsText(grams)) each time the file is printed)" : "")
    }

    /// "2 × the file, 6 pieces in all".
    var quantityText: String { "\(quantity) × the file" + (quantity * inFile > 1 ? ", \(quantity * inFile) pieces in all" : "") }

    /// A number without needless zeros, to a tenth or so.
    static func mm(_ v: Double, _ steps: Double = 10) -> String { String(format: "%g", (v * steps).rounded() / steps) }

    static func sizeText(_ v: SIMD3<Double>) -> String { [v.x, v.y, v.z].map { mm($0) }.joined(separator: " × ") + " mm" }

    /// The size of the only kind of piece in the file.
    static func sizeText(_ piece: Piece) -> String { sizeText(piece.size) + (piece.count > 1 ? " each" : "") }

    static func material(_ piece: Piece) -> String {
        let filament = piece.filament ?? "not chosen (PLA assumed)"
        guard !piece.moreColors.isEmpty else { return filament + (piece.color.map { ", \($0)" } ?? "") }
        let all = [piece.color ?? "any colour"] + piece.moreColors
        return "\(filament), \(all.dropLast().joined(separator: ", ")) and \(all.last!)"
    }

    /// As one message to paste.
    var text: String {
        var lines = ["Part: \(part)", "Pieces in the file: \(inFile)"]
        if pieces.count == 1, let only = pieces.first {
            lines += ["Size: \(Self.sizeText(only))", "Material: \(Self.material(only))"]
        } else {
            lines += pieces.map { "- \($0.title): \(Self.sizeText($0.size)), \(Self.material($0))" }
        }
        lines += ["Quantity: \(quantityText)", "Print settings: \(settings)"]
        lines += details.map { "\($0.title): \($0.value)" }
        lines.append("Weight: \(weight)")
        return lines.joined(separator: "\n")
    }
}

extension DocumentModel {
    /// The shown bodies as an order; nil with nothing to print.
    /// `quantity`: how many times to print the file, which holds everything on the plates, copies included.
    func orderSummary(quantity: Int = 1, estimate: PrintEstimator.Status? = nil) -> OrderSummary? {
        guard let scene = printScene, var grams = filamentGrams() else { return nil }
        // Sliced, it is the slicer's weight, as Print's panel says it.
        var sliced = false
        if case .ready(let e) = estimate ?? estimateStatus { grams = e.grams; sliced = true }
        let process = printProcess, choices = printedChoices, shown = printBodies
        // An inlay is printed as a part of the body it lies in, so it is no piece of its own.
        func host(of id: FeatureID) -> FeatureID? { choices.inlays?[id].flatMap { h in h != id && shown.contains { $0.id == h } ? h : nil } }
        let pieces = zip(shown, scene.flat).compactMap { body, laid -> OrderSummary.Piece? in
            guard host(of: body.id) == nil else { return nil }
            let line = filamentLine(of: body.id), own = displayColor(of: body.id)
            let more = Set(faceColors(of: body.id).values).union(choices.colorChanges(of: body.id).filter { $0.height < laid.size.z }.map(\.color))
                .union(shown.filter { host(of: $0.id) == body.id }.compactMap { displayColor(of: $0.id) })
            return OrderSummary.Piece(name: body.name, size: laid.size, filament: line,
                                      color: own.map { Self.colorName($0, line: line) },
                                      moreColors: more.filter { $0 != own }.map { Self.colorName($0, line: line) }.sorted(),
                                      count: scene.placedIDs.count { $0 == body.id })
        }
        return OrderSummary(part: partName, pieces: pieces, details: orderDetails(scene, choices, colors: pieces.contains { !$0.moreColors.isEmpty }),
                            isVase: choices.vase == true, layer: printLayerHeight,
                            walls: process?.wallLoops ?? FilamentEstimate.walls, infill: process?.infill ?? FilamentEstimate.infill,
                            settingsKnown: process != nil, grams: grams, sliced: sliced, quantity: max(1, quantity))
    }

    /// Which way up, and every setting that is chosen for this part. What Bambu Studio does by itself is left out. `colors`: a piece has several.
    private func orderDetails(_ scene: PrintScene, _ choices: PrintChoices, colors: Bool) -> [OrderSummary.Detail] {
        typealias Detail = OrderSummary.Detail
        let shown = printBodies, vase = choices.vase == true
        func mm(_ v: Double) -> String { OrderSummary.mm(v) }
        func among(_ id: FeatureID) -> String { shown.count > 1 ? ", in \(bodyName(id))" : "" }
        var out = [Detail(title: "Way up", value: "as it lies in the file, not turned over")]
        if vase { out.append(Detail(title: "Vase", value: "Turn on Spiral vase in the slicer. It is a setting for the whole plate, which the file can't bring along")) }

        // Leaning a part turns both on in the same step (`putDown`).
        let leaning = shown.filter { document.printDown[$0.id].flatMap(PrintLean.direction) != nil }.map(\.name)
        let why = leaning.isEmpty ? "" : ", switched on automatically because "
            + (shown.count == 1 ? "it prints" : ListFormatter.localizedString(byJoining: leaning) + (leaning.count == 1 ? " prints" : " print")) + " leaning on an edge"
        if let on = choices.supports, !vase { out.append(Detail(title: "Supports", value: on ? "on" + why : "none")) }
        switch choices.brim {
        case .outside?: out.append(Detail(title: "Brim", value: "round the outside" + why))
        case PrintChoices.Brim.none?: out.append(Detail(title: "Brim", value: "none"))
        case .auto?, nil: break
        }
        switch choices.seam {
        case .back?: out.append(Detail(title: "Seam", value: "at the back"))
        case .nearest?: out.append(Detail(title: "Seam", value: "wherever is nearest"))
        case .random?: out.append(Detail(title: "Seam", value: "scattered"))
        case .aligned?, nil: break
        }
        if choices.ironing == true, !vase { out.append(Detail(title: "Ironing", value: "every flat top")) }

        let general = out.count
        for spot in solidSpots(of: scene.ids, poses: scene.plates.bodies.map(\.pose)).flatMap({ $0 }) {
            out.append(Detail(title: "Solid spot", value: "\(mm(2 * spot.radius)) mm wide, \(mm(spot.z)) mm up, with \(spot.walls) walls" + among(spot.body)))
        }
        for (id, laid) in zip(scene.ids, scene.flat) {
            let height = laid.size.z
            for r in choices.layerRanges(of: id) where r.from < height {
                out.append(Detail(title: "Other layers", value: "\(OrderSummary.mm(r.layer, 100)) mm from \(mm(r.from)) to \(mm(min(r.to, height))) mm up" + among(id)))
            }
            for c in choices.colorChanges(of: id) where c.height < height {
                out.append(Detail(title: "Colour change", value: "\(Self.colorName(c.color, line: filamentLine(of: id))) from \(mm(c.height)) mm up" + among(id)))
            }
            let painted = facePaint.filter { $0.body == id }
            func faces(_ title: String, _ has: (FacePaint) -> Bool) {
                let n = painted.count(where: has)
                if n > 0 { out.append(Detail(title: title, value: "\(n) face\(n == 1 ? "" : "s")" + among(id))) }
            }
            faces("Rough (fuzzy skin)") { $0.fuzzy }
            faces("Ironed") { $0.ironed }
            faces("Open gyroid infill, no solid skin") { $0.open }
            faces("No supports on") { $0.support == .never }
            faces("Always supported") { $0.support == .always }
        }
        if out.count > general || colors {
            out.append(Detail(title: "Note", value: "the colours and places named here are marked only in a 3MF file, not in an STL"))
        }
        for pause in nutPausesOnBed {
            out.append(Detail(title: "Pause", value: "at \(mm(pause.height)) mm\(among(pause.body)), to put in \(pause.screw.map { "an \($0) nut" } ?? "a nut"). "
                + "The pause is not in the exported file: add it in the slicer"))
        }
        return out
    }

    /// The filament's own name for a colour ("Mistletoe Green"), else its code.
    private static func colorName(_ color: BodyColor, line: String?) -> String {
        AppearancePanel.filamentLines.first { $0.name == line }?.colors.first { $0.color == color }?.name ?? color.hex
    }
}

struct OrderPanel: View {
    let model: DocumentModel
    /// How many times the file is to be printed.
    @State private var quantity = 1
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            Text("Order Summary").font(.headline)
            if let order = model.orderSummary(quantity: quantity) {
                Text("What a print service needs to know. Send it with the exported 3MF or STL file: a STEP file leaves out the copies and the way up.")
                    .foregroundStyle(.secondary)
                fact("Pieces in the file", "\(order.inFile)")
                Stepper("Quantity: \(order.quantityText)", value: $quantity, in: 1...999)
                    .help("How many times to print the file. The copies in it are not counted again")
                if order.pieces.count > 1, order.inFile > order.pieces.count {
                    Text("This is for one file with everything. In one file for each body there is a single copy, and how many are wanted is in its name.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if order.pieces.count == 1, let only = order.pieces.first {
                    fact("Size", OrderSummary.sizeText(only))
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
                let details = VStack(alignment: .leading, spacing: DS.Spacing.space4) {
                    ForEach(Array(order.details.enumerated()), id: \.offset) { _, d in fact(d.title, d.value) }
                }
                if order.details.count > 6 { ScrollView { details }.frame(maxHeight: 200) } else { details }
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

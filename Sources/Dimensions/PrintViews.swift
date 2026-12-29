// The Print workspace's two columns. Left: the bodies and which way up each is printed, and the parameters, to size the part to the
// bed. Right: whether it is ready and what to look at,
// how it lies on the bed, its filament and layers, with Export always at the bottom.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADKernel
import SwiftUI

struct PrintSidebar: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let scene = model.printScene
        WorkspaceSidebar(model: model, title: nil, parameters: true, detail: { body in
            if model.isHidden(body.id) { return "Hidden, so not printed" }
            if model.isReference(body.id) { return "Only a reference, not printed" }
            guard let way = scene?.way(of: body.id)?.words else { return nil }
            return way.prefix(1).uppercased() + way.dropFirst() + (model.userDown(of: body) != nil ? ", as you picked" : model.pickedDown(of: body) != nil ? ", so the nut can go in" : "")
        }) { EmptyView() } items: { EmptyView() }
    }
}

struct PrintColumn: View {
    @Bindable var model: DocumentModel

    var body: some View {
        WorkspaceColumn(model: model, title: "Print") {
            if model.bodies.isEmpty {
                PanelEmpty(title: "Nothing to print yet", text: "Make a body first, then see how it prints.", button: "Go to Design") { model.setWorkspace(.design) }
            } else {
                Form {
                    Section { PrintCheckResult(model: model) }
                    if model.printScene != nil {
                        Section("Pieces") { PrintPieceRows(model: model) }
                        Section("Colours") { PrintColorRows(model: model) }
                        Section("On the bed") { TurnOnBedRows(model: model) }
                        if !model.nutPausesOnBed.isEmpty { Section("Nuts to put in") { NutPauseRows(model: model) } }
                        Section("Time and filament") { FilamentRows(model: model) }
                        if !model.filamentAdvice.isEmpty {
                            Section("Good to know about \(model.filamentLabel == "filament" ? "these filaments" : model.filamentLabel)") { FilamentAdviceRows(model: model) }
                        }
                        Section("Print settings") { PrintChoiceRows(model: model) }
                    }
                    if model.printPreview, model.visualStyle.isShaded {
                        Section("Layers") { PrintLayerRows(model: model, asLists: true) }
                    }
                }
                .formStyle(.grouped)
                .task(id: model.estimateQuestion) { await model.estimatePrint() }
                PrintFooter(model: model)
            }
        }
    }
}

/// Turns the part about the vertical on the bed, by a slider or a typed angle, or by itself to the turn that fits. Print placement only:
/// the model and its timeline stay as they are.
private struct TurnOnBedRows: View {
    @Bindable var model: DocumentModel
    @State private var note: String?

    var body: some View {
        let picked = model.pickedSides.count, shown = model.printBodies.count
        LabeledContent("Side down") {
            if picked == 0 {
                Text("Automatic").foregroundStyle(.secondary)
            } else {
                HStack(spacing: DS.Spacing.space4) {
                    Text(picked == shown ? "Picked by you" : "\(picked) of \(shown) picked by you").foregroundStyle(.secondary)
                    Button("Automatic") { model.clearPickedSides() }
                        .controlSize(.small)
                        .help("Go back to the side Dimensions finds best")
                }
            }
        }
        .help("Automatic puts the biggest flat side with the least hanging in the air on the bed. Choose another with This Side Down, in the toolbar")
        if let warning = model.sideWarning {
            PanelMessage(warning) { Button("Compare Sides") { model.showSideCompare = true } }
        }
        LabeledContent("Turn") {
            HStack(spacing: DS.Spacing.space2) {
                // The bed follows the slider while it is dragged; letting go is one undo step.
                Slider(value: Binding(get: { model.printTurn }, set: { note = nil; model.previewPrintTurn(($0 * 2).rounded() / 2) }),
                       in: -180...180) { editing in
                    if !editing, let turn = model.printTurnPreview { model.setPrintTurn(turn) }
                }
                    .labelsHidden()
                NumberField(title: "Angle", value: Binding(get: { model.printTurn }, set: { note = nil; model.setPrintTurn($0) }),
                            digits: 1, limit: { DocumentModel.keptTurn($0) })
                    .labelsHidden()
                    .frame(width: 48)
                    .multilineTextAlignment(.trailing)
                Text("°")
            }
        }
        .help("Only where it lies on the bed: the design is not changed. The check, the layers and the export follow it")
        HStack {
            Button("Turn to Fit") { note = DocumentModel.fitDiagonallyNote(model.fitDiagonally()) }
                .help("The smallest turn at which everything fits the bed")
            Spacer()
            Button("Reset") { note = nil; model.setPrintTurn(0) }.disabled(model.document.printTurn == 0)
        }
        if let note { Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        if model.canBevelBedEdge {
            Button("Bevel the Bottom Edge") { model.bevelBedEdge() }
                .help("The first layers are pressed a little wide on the bed. A 0.4 mm bevel round the bottom keeps them from sticking out. It is a step in the design, which you can change or delete")
        }
    }
}

/// How long the print takes and how much filament, and in what: Bambu Studio's own numbers once it has sliced the part, the app's
/// estimate of the filament until then.
struct FilamentRows: View {
    @Bindable var model: DocumentModel

    var body: some View {
        let status = model.estimateStatus
        if case .ready(let e) = status {
            LabeledContent("Time", value: "About \(PrintEstimate.timeText(e.seconds))")
            LabeledContent(model.weighedFilament == "filament" ? "Filament" : model.weighedFilament, value: PrintCheckPanel.gramsText(e.grams))
            LabeledContent("Of that, supports", value: Self.supportText(e))
            if e.purgedGrams >= 0.05 {
                LabeledContent("Of that, thrown away for colours", value: PrintCheckPanel.gramsText(e.purgedGrams))
                    .help("What is pushed through the nozzle at each filament change, and the prime tower")
            }
            if let cost = PrintCheckPanel.costText(e.grams) { LabeledContent("Cost", value: "About \(cost)") }
            if let words = Self.platesText(e, laid: model.printScene?.plates.count) { LabeledContent("Plates", value: words) }
            ForEach(Array(e.each.enumerated()), id: \.offset) { n, plate in
                LabeledContent("Plate \(n + 1)", value: "\(PrintEstimate.timeText(plate.seconds)), \(PrintCheckPanel.gramsText(plate.grams))")
            }
            if model.manyColoursOnOnePlate { caption("Most of the waste is from changing colour on every layer. Parts of one colour each: print one plate per colour and next to nothing is thrown away.") }
            if model.printEstimator.supports != nil {
                Toggle("Show supports", isOn: $model.showSupports).help("The supports as Bambu Studio lays them, in green")
            }
            ForEach(model.slicerWarnings, id: \.self) { PanelMessage("Bambu Studio: \($0)") }
            if let note = model.estimateNote { PanelMessage(note) }
            caption("Sliced by Bambu Studio" + (model.printEstimator.settingsWords.map { " with \($0)" } ?? "")
                + (model.printedChoices.isEmpty ? "." : ", and the settings chosen for this part.")
                + (e.preparing >= 60 ? " \(PrintEstimate.timeText(e.preparing)) of the time is heating up\((e.filamentChanges ?? 0) > 0 ? ", changing filament" : "") and getting ready." : ""))
        } else if status == .working {
            LabeledContent("Time and weight") {
                HStack(spacing: DS.Spacing.space3) {
                    Text("Slicing…").foregroundStyle(.secondary)
                    ProgressView().controlSize(.small)
                }
            }
        } else if let grams = model.filamentGrams() {
            LabeledContent(model.filamentLabel == "filament" ? "Parts only" : "\(model.filamentLabel), parts only", value: "About \(PrintCheckPanel.gramsText(grams))")
            caption("A rough weight, with \(PrintCheckPanel.settingsText(of: model)). Supports and what is thrown away for colour changes come on top.")
            if case .failed(let why) = status { caption("Bambu Studio could not slice it: \(why)") }
        }
        SpoolRow(model: model)
    }

    /// How many plates; where Bambu Studio packs the parts onto another number than are drawn here, both.
    static func platesText(_ e: PrintEstimate, laid: Int?) -> String? {
        guard let laid, laid != e.plates else { return e.plates > 1 ? "\(e.plates)" : nil }
        return "\(e.plates) as Bambu Studio packs them, \(laid) here"
    }

    static func supportText(_ e: PrintEstimate) -> String {
        e.supportGrams < 0.05 ? "None" : "\(PrintCheckPanel.gramsText(e.supportGrams)) (\(max(1, Int((100 * e.supportGrams / e.grams).rounded()))) %)"
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The nuts that go in while it prints: at what height the printer has to wait, and who tells it (`addNutPauses`).
private struct NutPauseRows: View {
    let model: DocumentModel

    var body: some View {
        if model.hasTurnedNutPocket {
            PanelMessage("As the part lies now, a nut's pocket doesn't open upwards, so the nut can't be put in. Turn it back, or make the pocket again.")
        }
        ForEach(Array(model.nutPausesOnBed.enumerated()), id: \.offset) { _, pause in
            LabeledContent(pause.screw.map { "\($0) nut" } ?? "Nut", value: "Pause at \(String(format: "%.1f", pause.height)) mm")
        }
        Text(model.printScene?.plates.count == 1
            ? "Open in Bambu Studio puts the pause in for you: it opens as a project with the printer and filament you last used there. When the printer waits, put the nut in and go on. In a file you save with Export the pause is missing."
            : "With more than one plate the pause has to be added by hand. In Bambu Studio, slice, drag the layer slider at the right to that height, right-click its handle and choose Add Pause. When the printer waits, put the nut in and go on.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The settings kept with the part. Each says what Bambu Studio has picked until another is chosen here; the ones chosen go along in the
/// 3MF file, so the part prints the same way next time.
private struct PrintChoiceRows: View {
    let model: DocumentModel

    var body: some View {
        let picked = model.printSettings(), chosen = model.document.printChoices
        row("Walls", [1, 2, 3, 4, 5, 6, 8], \.walls, usual: picked.map { "\($0.wallLoops)" }) { "\($0)" }
        row("Infill", [0, 0.05, 0.1, 0.15, 0.2, 0.25, 0.3, 0.4, 0.5, 0.6, 0.8, 1], \.infill, usual: picked?.infill.map(Self.percent)) { Self.percent($0) }
        row("Layer height", DocumentModel.printLayerHeights, \.layerHeight, usual: picked.map { Self.mm($0.layerHeight) }) { Self.mm($0) }
        row("Supports", [true, false], \.supports, usual: nil) { $0 ? "On" : "Off" }
        row("Brim", PrintChoices.Brim.allCases, \.brim, usual: nil) { Self.words($0) }
            .help("A flat rim round the first layer, which holds the part to the bed. You peel it off afterwards")
        row("Seam", BambuStudioProcess.Seam.allCases, \.seam, usual: picked.map { Self.words($0.seam) }) { Self.words($0) }
            .help("Where each layer starts and ends, seen as a line up the outside. At the back: on the side away from you on the bed")
        PrintSpecialRows(model: model)
        ForEach(model.solidSpots, id: \.self) { spot in
            LabeledContent("Solid spot") {
                HStack(spacing: DS.Spacing.space4) {
                    Text("\(String(format: "%g", (2 * spot.radius).rounded())) mm, in \(model.bodyName(spot.body))").foregroundStyle(.secondary)
                    Button("Remove") { model.removeSolidSpot(spot) }.controlSize(.small)
                }
            }
            .help("Printed solid because the strength test found it the weakest. It stays where it is when the design changes: run the test again then")
        }
        Text(chosen.isEmpty ? "What you choose here is kept with the part and goes along to Bambu Studio."
            : "Kept with the part. In Bambu Studio they are each object's own settings (Objects, in the left panel).")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }
    static func mm(_ v: Double) -> String { String(format: "%g mm", v) }
    static func words(_ b: PrintChoices.Brim) -> String {
        switch b {
        case .auto: "Where it is needed"
        case .outside: "Round the outside"
        case .none: "None"
        }
    }
    static func words(_ s: BambuStudioProcess.Seam) -> String {
        switch s {
        case .aligned: "In one line"
        case .nearest: "Wherever is nearest"
        case .back: "At the back"
        case .random: "Scattered"
        }
    }

    /// `usual`: what Bambu Studio has picked, when it is known. A value kept in the part that isn't among `values` is offered too.
    private func row<V: Hashable & Sendable>(_ title: String, _ values: [V], _ field: WritableKeyPath<PrintChoices, V?> & Sendable, usual: String?,
                                             name: @escaping (V) -> String) -> some View {
        let now = model.document.printChoices[keyPath: field]
        let offered = now.map { values.contains($0) ? values : values + [$0] } ?? values
        return Picker(title, selection: Binding(get: { now }, set: { v in model.setPrintChoice(title) { $0[keyPath: field] = v } })) {
            // The value alone, and what it is in the list: the column has no room for "0.2 mm, as in Bambu Studio".
            if let usual {
                Section("As in Bambu Studio") { Text(usual).tag(V?.none) }
            } else {
                Text("As in Bambu Studio").tag(V?.none)
            }
            Section("Always, for this part") {
                ForEach(offered, id: \.self) { Text(name($0)).tag(V?.some($0)) }
            }
        }
    }
}

extension DocumentModel {
    /// Changes the print settings kept with the part, as one undo step. Nothing is rebuilt.
    func setPrintChoice(_ title: String, _ change: (inout PrintChoices) -> Void) {
        var c = document.printChoices
        change(&c)
        guard c != document.printChoices else { return }
        mutate("Change \(title)") { $0.printChoices = c }
        overlayRevision += 1
    }
}

/// Handing it over, always in the same place, and where the file went.
private struct PrintFooter: View {
    let model: DocumentModel

    var body: some View {
        let nothing = model.printBodies.isEmpty
        PanelFooter {
            if let saved = model.savedFiles {
                SavedFilesNote(model: model, files: saved)
            } else if nothing {
                Text("Show a body first: hidden ones aren't printed.").font(.callout).foregroundStyle(.secondary)
            }
            Button { model.exportWithDialog() } label: { Text("Export…").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(nothing)
                .help("Save the part as you see it here, as STL or 3MF for a slicer or a print service")
            // OrcaSlicer only where it is installed; Bambu Studio also when neither is, to say where to get it.
            let orca = DocumentModel.slicerURL(.orca) != nil
            ForEach(SlicerApp.allCases.filter { $0 == .orca ? orca : !orca || DocumentModel.slicerURL($0) != nil }, id: \.self) { slicer in
                Button { model.openInSlicer(slicer) } label: { Text(model.handingOver ? "Getting It Ready…" : "Open in \(slicer.name)").frame(maxWidth: .infinity) }
                    .controlSize(.large)
                    .disabled(nothing || model.handingOver)
                    .help("Hand the part to \(slicer.name) to slice and print")
            }
        }
    }
}
#endif

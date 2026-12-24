// The Print workspace's two columns. Left: the bodies and which way up each is printed. Right: whether it is ready and what to look at,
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
        WorkspaceSidebar(model: model, title: nil, detail: { body in
            if model.isHidden(body.id) { return "Hidden, so not printed" }
            if model.isReference(body.id) { return "Only a reference, not printed" }
            guard let way = scene?.way(of: body.id)?.words else { return nil }
            return way.prefix(1).uppercased() + way.dropFirst() + (model.pickedDown(of: body) != nil ? ", as you picked" : "")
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
                        Section("On the bed") { TurnOnBedRows(model: model) }
                        Section("Filament") { FilamentRows(model: model) }
                    }
                    if model.printPreview, model.visualStyle.isShaded {
                        Section("Layers") { PrintLayerRows(model: model) }
                    }
                }
                .formStyle(.grouped)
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
        LabeledContent("Turn") {
            HStack(spacing: DS.Spacing.space2) {
                // The bed follows the slider while it is dragged; letting go is one undo step.
                Slider(value: Binding(get: { model.printTurn }, set: { note = nil; model.previewPrintTurn(($0 * 2).rounded() / 2) }),
                       in: -180...180) { editing in
                    if !editing, let turn = model.printTurnPreview { model.setPrintTurn(turn) }
                }
                    .labelsHidden()
                TextField("Angle", value: Binding(get: { model.printTurn }, set: { note = nil; model.setPrintTurn($0) }),
                          format: .number.precision(.fractionLength(0...1)))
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
    }
}

/// How much filament the shown bodies take, and in what.
private struct FilamentRows: View {
    let model: DocumentModel

    var body: some View {
        if let grams = model.filamentGrams() {
            LabeledContent(model.filamentLabel, value: "About \(PrintCheckPanel.gramsText(grams))")
            if let cost = PrintCheckPanel.costText(grams) { LabeledContent("Cost", value: "About \(cost)") }
            Text("With \(PrintCheckPanel.settingsText). A slicer's number can differ by a fifth.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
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
            Button { model.openInBambuStudio() } label: { Text("Open in Bambu Studio").frame(maxWidth: .infinity) }
                .controlSize(.large)
                .disabled(nothing)
                .help("Hand the part to Bambu Studio to slice and print")
        }
    }
}
#endif

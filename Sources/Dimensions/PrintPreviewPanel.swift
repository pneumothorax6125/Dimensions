// The options of the FDM print preview: layer height and nozzle. In Print they are rows of its panel; elsewhere a panel of their own
// opens with the preview (View ▸ FDM 3D Print Preview).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct PrintPreviewPanel: View {
    @Bindable var model: DocumentModel
    static let width: CGFloat = 270

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            HStack {
                Text("Layers").font(.headline)
                Spacer()
                HeaderIconButton(systemImage: "xmark", help: "Close these options (the preview stays on)") { model.showPrintOptions = false }
            }
            PrintLayerRows(model: model)
        }
        .padding(DS.Spacing.space6)
        .frame(width: Self.width)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
    }
}

/// The choices themselves, and what the drawing is worth.
struct PrintLayerRows: View {
    @Bindable var model: DocumentModel
    /// In Print's column, as lists: seven heights side by side are wider than the column, which pushed the whole of it off the window.
    var asLists = false

    var body: some View {
        // Bambu Studio may print at a height that is not among the usual ones: it is offered too.
        option("Layer height", values: Set(DocumentModel.printLayerHeights + [model.printLayer]).sorted(), selection: $model.printLayer)
        option("Nozzle", values: DocumentModel.printNozzles, selection: $model.printNozzle)
        Text("A quick drawing of the layers, not Bambu Studio's real slicing.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func option(_ title: String, values: [Double], selection: Binding<Double>) -> some View {
        if asLists {
            Picker(title, selection: selection) { ForEach(values, id: \.self) { Text(String(format: "%g mm", $0)).tag($0) } }
        } else {
            VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                Text("\(title) (mm)").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                SegmentedPicker(selection: selection, options: values) { $0.formatted(.number.precision(.fractionLength(2))) }
            }
        }
    }
}

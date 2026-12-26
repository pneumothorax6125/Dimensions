// The line under a size field: how many lines or layers of the printer the size is, and the nearest sizes that come out whole, a click
// each. See PrintSteps.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI

struct PrintStepsHint: View {
    let model: DocumentModel
    /// What stands in the field now.
    let text: String
    let kind: PrintedSize
    let snap: (String) -> Void

    var body: some View {
        if let hint = Self.hint(text, kind, model) {
            HStack(spacing: DS.Spacing.space2) {
                Text(hint.text).foregroundStyle(hint.whole ? Color.secondary : .orange).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                // A formula is left alone: a number in its place would cut the size loose from its parameters.
                if !DocumentModel.isParametric(text) {
                    ForEach(hint.snaps, id: \.self) { size in
                        Button(PrintSteps.text(size)) { snap(Self.expression(size, like: text)) }
                            .buttonStyle(.borderless)
                            .help("Make it \(PrintSteps.text(size)) mm, which prints whole")
                            .accessibilityLabel("Make it \(PrintSteps.text(size)) millimetres")
                    }
                }
            }
            .font(.caption)
        }
    }

    @MainActor static func hint(_ text: String, _ kind: PrintedSize, _ model: DocumentModel) -> PrintSteps.Hint? {
        guard let mm = try? model.parameterValues.value(of: text, kind: .length) else { return nil }
        return PrintSteps(layer: model.printLayerHeight, line: model.printLineWidth).hint(mm, kind)
    }

    /// The size as the field writes it; one pushed the other way stays so.
    static func expression(_ mm: Double, like text: String) -> String {
        (text.trimmingCharacters(in: .whitespaces).hasPrefix("-") ? "-" : "") + PrintSteps.text(mm) + " mm"
    }
}

extension PlaneRef {
    /// How a size straight out of this plane prints, with the part standing as it is drawn.
    var printedOutward: PrintedSize {
        switch self {
        case .xy: .height
        case .xz, .yz: .wall
        case .face, .plane: .either
        }
    }

    var printedAcross: PrintedSize { self == .xy ? .wall : .either }
}

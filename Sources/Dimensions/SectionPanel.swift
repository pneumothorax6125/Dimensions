// Section Analysis's panel (Mac). The cutting is in SectionAnalysis.swift, which the iPad app shares.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd
import SwiftUI

/// The Section Analysis tool's options, floating at the top left of the view while a cut is made.
struct SectionPanel: View {
    @Bindable var model: DocumentModel
    static let width: CGFloat = 270

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            HStack {
                Text("Section Analysis").font(.headline)
                Spacer()
                HeaderIconButton(systemImage: "xmark", help: "End the section analysis") { model.endSection() }
            }
            if let cut = model.section {
                Toggle(isOn: Binding(get: { model.sectionOn }, set: { model.setSectionAnalysis($0) })) {
                    Text("Show the cut")
                }
                .toggleStyle(.switch)
                .help("Turn the cut on or off; the plane stays")
                LabeledContent("Cut at", value: cut.title)
                    .font(.callout)
                    .help("The plane the bodies are cut by")
                LabeledContent("Offset") {
                    // The app's own field, as in the other tool panels: a distance or a parameter, ↑ ↓ nudge it.
                    ExpressionField(text: model.sectionOffsetText, commit: commit)
                        .frame(width: 110)
                        .help("How far the cut is from the plane: type a distance, or drag the arrow in the view")
                        .accessibilityLabel("Offset")
                }
                .font(.callout)
                HStack {
                    Button("Flip Side") { model.flipSection() }
                        .help("Cut away the other side of the plane")
                    Button("Other Plane…") { model.chooseSectionPlane() }
                        .help("Click another plane, face, sketch or canvas to cut at")
                }
                .controlSize(.small)
                Text("Drag the arrow in the view to slide the cut in or out.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DS.Spacing.space6)
        .frame(width: Self.width)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
    }

    private func commit(_ text: String) {
        if !model.setSectionOffset(text: text) {
            #if os(macOS)
            NSSound.beep()
            #else
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            #endif
        }
    }
}

// The Render workspace's tool row (Mac): the controls you reach for all the time, kept out of the options panel.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The Render view's tool row: the quality segments · View (turntable, options panel) · Export. What is tuned value by value (floor, light,
/// shadows, the Advanced tab) stays in `RenderPanel`.
struct RenderToolbar: View {
    @Bindable var model: DocumentModel

    var body: some View {
        SectionRow(sections: sections)
            .workspaceRowHeight()
            .fixedSize()
    }

    /// The tools, one native toolbar group each (with a divider between each two in the ribbon).
    var sections: [ToolSection] {
        // Its own glass track, tight round the picker, instead of the toolbar's capsule (whose padding left the chosen segment
        // small in a wide band): the chosen capsule fills the track, as in Apple's segmented control.
        [ToolSection("quality", ownBackground: true) {
            CapsuleSegmentedRow(items: RenderSettings.Quality.allCases.map { q in
                SegmentedRow.Item(title: q.title, selected: model.renderQualityShown == q) { model.chooseRenderQuality(q) }
            } + [SegmentedRow.Item(title: "Custom", selected: model.renderQualityShown == nil) {
                model.chooseRenderQuality(nil)  // your own mix is made in the options it opens
            }], label: "Quality")
                .help(model.renderSettings.matchingQuality?.detail ?? "Your own mix of the Advanced settings")
        }] + (model.renderSettings.rayTraced ? [ToolSection("trace") { TraceIndicator(status: model.traceStatus) }] : []) + [
        ToolSection("view") {
            MoldGroup(title: "View") {
                ToolButton(title: "Turntable", icon: model.renderSpinning ? "pause" : "play", active: model.renderSpinning,
                           help: model.renderSpinning ? "Pause the turntable" : "Slowly turn the part around so every side comes into view") {
                    model.renderSpinning.toggle()
                }
                ToolButton(title: "Colour & Filament", icon: "palette", active: model.showInspector && model.showAppearance,
                           help: "Colour and material of the bodies: pick a body, then choose how it looks") {
                    model.toggleAppearanceColumn()
                }
                ToolButton(title: "Options", icon: "sliders-horizontal", active: model.showRenderOptions,
                           help: model.showRenderOptions ? "Hide the render options" : "Show the render options: floor, light, shadows and the rest") {
                    model.showRenderOptions.toggle()
                }
            }
        },
        ToolSection("export") {
            MoldGroup(title: "Export") {
                ToolButton(title: "Save Picture", icon: "download", help: "Save what the view shows as a picture, with or without the background") {
                    model.exportImageWithDialog()
                }
            }
        }]
    }
}

/// How far the Ray Traced picture is: refining (with its samples so far) while the view is still, finished, or the quick raster
/// picture standing in while the view moves. A fixed width, so the toolbar does not shift as the count grows.
struct TraceIndicator: View {
    let status: TraceStatus

    var body: some View {
        HStack(spacing: 6) {
            if status.refining && status.samples > 0 {
                ProgressView(value: Double(status.samples), total: Double(max(status.target, 1)))
                    .progressViewStyle(.circular)
                    .controlSize(.mini)
            } else {
                Image(systemName: status.samples > 0 ? "checkmark.circle" : "circle.dashed")
                    .foregroundStyle(.secondary)
            }
            // As wide as its longest wording and no wider, so the toolbar does not shift as the figure grows.
            Text(Self.sharpening(100))
                .hidden()
                .overlay(alignment: .leading) { Text(Self.title(status)).fixedSize() }
                .font(.callout)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, DS.Spacing.space5)  // the text clear of the group's round ends
        .help(help)
        .accessibilityElement(children: .combine)
    }

    private static func sharpening(_ percent: Int) -> String { "Sharpening… \(percent)%" }

    static func title(_ status: TraceStatus) -> String {
        if status.samples == 0 { return "Live preview" }
        if status.refining { return sharpening(min(99, status.samples * 100 / max(status.target, 1))) }
        return "Finished"
    }

    private var help: String {
        if status.samples == 0 { return "A quick picture while the view moves; the sharp one starts once it is still" }
        if status.refining { return "The picture gets sharper the longer the view stays still" }
        return "The picture is as sharp as it gets; move the view to start again"
    }
}

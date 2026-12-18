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
        },
        ToolSection("view") {
            MoldGroup(title: "View") {
                ToolButton(title: "Turntable", icon: model.renderSpinning ? "pause" : "play", active: model.renderSpinning,
                           help: model.renderSpinning ? "Pause the turntable" : "Slowly turn the part around so every side comes into view") {
                    model.renderSpinning.toggle()
                }
                ToolButton(title: "Colours", icon: "palette", active: model.showInspector && model.showAppearance,
                           help: "Colour and material of the bodies: pick a body, then choose how it looks") {
                    model.toggleAppearanceInRender()
                }
                ToolButton(title: "Options", icon: "sliders-horizontal", active: model.showRenderOptions,
                           help: model.showRenderOptions ? "Hide the render options" : "Show the render options: floor, light, shadows and the rest") {
                    model.showRenderOptions.toggle()
                }
            }
        },
        ToolSection("export") {
            MoldGroup(title: "Export") {
                ToolButton(title: "Export", icon: "download", help: "Save what the view shows as a picture, with or without the background") {
                    model.exportImageWithDialog()
                }
            }
        }]
    }
}

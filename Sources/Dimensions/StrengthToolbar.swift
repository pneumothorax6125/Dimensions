// The Test workspace's tools on its Strength side: fixing and pushing the picked faces, and how the part is shown. The tests are listed
// at the left and run from the panel at the right (TestViews.swift).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI

struct StrengthToolbar: View {
    @Bindable var model: DocumentModel

    var body: some View {
        SectionRow(sections: sections)
            .workspaceRowHeight()
            .fixedSize()
    }

    var sections: [ToolSection] {
        [ToolSection("setup", systemBackground: true) {
             MoldGroup(title: "Setup") {
                 let picked = model.hasPickedFaces
                 ToolButton(title: "Push", icon: "push",
                            help: picked ? "Push on the picked faces with the last weight set; change it in the bar over the faces" : "Click a face of the part first") {
                     model.pushOnSelectedFaces(amount: model.stressPushAmount, unit: model.stressPushUnit, direction: model.stressPushDirection,
                                               spread: model.stressPushSpread)
                 }
                 .disabled(!picked)
                 ToolButton(title: "Fixed here", icon: "lock",
                            help: picked ? "The part is fixed at the picked faces: screwed, glued or taped. (Just standing on the desk needs nothing fixed.)" : "Click a face of the part first") {
                     model.holdSelectedFaces()
                 }
                 .disabled(!picked)
             }
         },
         ToolSection("view") {
             MoldGroup(title: "View") {
                 let tested = model.stressOutcome != nil && !model.stressStale
                 ToolButton(title: "Bend", icon: "bend", active: tested && model.showStressBend,
                            help: tested ? "Show the bend, exaggerated so it can be seen" : "Run the test first") { model.showStressBend.toggle() }
                     .disabled(!tested)
                 ToolButton(title: "Show Weakest Spot", icon: "crosshair",
                            help: tested ? "Turn the view to where the part gives way first" : "Run the test first") { model.showWeakestSpot() }
                     .disabled(!tested)
                 ToolButton(title: "Colour & Filament", icon: "palette", active: model.showInspector && model.showAppearance,
                            help: "The filament each body is printed in: its colour, and how strong and heavy it is") {
                     model.toggleAppearanceColumn()
                 }
             }
         }]
    }

    /// The status bar's words in Strength: the test worked on and how it stands.
    static func statusText(_ model: DocumentModel) -> String {
        guard let test = model.activeStressTest else { return "" }  // the panel says what to do first
        let verdict = StressPanel.verdict(of: test.id, model)
        // (What was tested without one of its weights has no number to give.)
        guard let o = model.stressOutcome, !model.stressStale, model.stressFailure(test.id) == nil, o.missing.isEmpty else {
            return "\(test.name): \(verdict.prefix(1).lowercased() + verdict.dropFirst())"
        }
        let tape = test.tape ? StressPanel.tapeMargin(o, longTerm: test.longTerm) : nil
        if let tape, tape < 1, tape < o.safeMargin(longTerm: test.longTerm) || o.material.soft {
            return "\(test.name): \(verdict.prefix(1).lowercased() + verdict.dropFirst()), holds \(StressPanel.times(tape))×"
        }
        if o.material.soft { return "\(test.name): \(verdict)" }
        return "\(test.name): \(verdict), safety margin \(StressPanel.range(o.safeMargin(longTerm: test.longTerm), o.bestMargin(longTerm: test.longTerm)))×"
    }
}

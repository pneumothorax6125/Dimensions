// The Test workspace's tools on its Strength side: the tests on the part, fixing and pushing, running them, and how the result is shown.
// The panel beside the view (StressPanel) holds the weight, the detail and the result.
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
        [ToolSection("test", systemBackground: true) { MoldGroup(title: "Test") { StrengthTestMenu(model: model) } },
         ToolSection("setup") {
             MoldGroup(title: "Setup") {
                 let picked = model.hasPickedFaces
                 ToolButton(title: "Fixed here", icon: "lock",
                            help: picked ? "The part is fixed at the picked faces: screwed, glued or taped. (Just standing on the desk needs nothing fixed.)" : "Click a face of the part first") {
                     model.holdSelectedFaces()
                 }
                 .disabled(!picked)
                 ToolButton(title: "Push", icon: "arrow.down.to.line",
                            help: picked ? "Push on the picked faces with the last weight set; change it in the bar over the faces" : "Click a face of the part first") {
                     model.pushOnSelectedFaces(amount: model.stressPushAmount, unit: model.stressPushUnit, direction: model.stressPushDirection,
                                               spread: model.stressPushSpread)
                 }
                 .disabled(!picked)
             }
         },
         ToolSection("run") {
             MoldGroup(title: "Run") {
                 if model.stressRunning {
                     ToolButton(title: "Stop", icon: "square", help: "Stop the test") { model.cancelStressTest() }
                 } else {
                     ToolButton(title: "Run", icon: "play",
                                help: model.activeStressTest == nil ? "Add a test first: click where the weight goes, then Push" : "Work out how the part takes the test") { model.runStressTest() }
                         .disabled(model.activeStressTest == nil)
                 }
                 ToolButton(title: "Run All", icon: "refresh-cw", help: "Run every test, and see which is the weakest") {
                     model.runAllStressTests()
                 }
                 .disabled(model.document.stressTests.count < 2 || model.stressRunning)
             }
         },
         ToolSection("view") {
             MoldGroup(title: "View") {
                 ToolButton(title: "Bend", icon: "spline", active: model.showStressBend,
                            help: "Show the bend, exaggerated so it can be seen") { model.showStressBend.toggle() }
                 ToolButton(title: "Colour & Filament", icon: "palette", active: model.showInspector && model.showAppearance,
                            help: "The filament each body is printed in: its colour, and how strong and heavy it is") {
                     model.toggleAppearanceColumn()
                 }
             }
         }]
    }

    /// The status bar's words in Strength: the test worked on and how it stands.
    static func statusText(_ model: DocumentModel) -> String {
        guard let test = model.activeStressTest else { return "Click where the weight goes and Push to start" }
        guard let o = model.stressOutcome else { return "\(test.name): not run yet" }
        if model.stressStale { return "\(test.name): the part changed, run again" }
        let verdict = StressPanel.marginLines(margin: o.margin, layerMargin: o.layerMargin, bendsTooFar: o.bendsTooFar,
                                              longTerm: test.longTerm, material: o.material).verdict
        let f = StressPanel.heldFraction(longTerm: test.longTerm, material: o.material)
        return "\(test.name): safety margin \(StressPanel.times(o.margin * f))×, \(verdict)"
    }
}

/// The test worked on, as a menu: the tests to choose from, then New, Duplicate, Rename and Delete.
private struct StrengthTestMenu: View {
    @Bindable var model: DocumentModel
    @State private var renaming = false
    @State private var newName = ""
    @Environment(\.toolsOnTint) private var onTint
    @Environment(\.toolsInk) private var toolsInk

    var body: some View {
        let ink = onTint ? toolsInk : Color.primary
        let active = model.activeStressTest
        Menu {
            Picker("Test", selection: Binding(get: { active?.id ?? "" }, set: { model.chooseStressTest($0) })) {
                ForEach(model.document.stressTests) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("New Test") { model.newStressTest() }
            if let active {
                Button("Duplicate") { model.duplicateStressTest(active.id) }
                Button("Rename…") { newName = active.name; renaming = true }
                Button("Delete", role: .destructive) { model.deleteStressTest(active.id) }
            }
        } label: {
            HStack(spacing: DS.Spacing.space3) {
                Icon("dumbbell", size: 16)
                Text(active?.name ?? "No test yet").font(.system(size: 12, weight: .medium)).lineLimit(1)
                Icon("chevron-down", size: 8, weight: .medium).opacity(0.7)
            }
            .foregroundStyle(ink)
            .frame(maxWidth: 190, minHeight: ToolListMetrics.toolMinHeight)
            .padding(.horizontal, DS.Spacing.space3)
        }
        .ribbonMenuStyle()
        .fixedSize()
        .toolTip("The test worked on: each fixes and pushes the part its own way")
        .alert("Rename Test", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { if let id = active?.id { model.renameStressTest(id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
    }
}

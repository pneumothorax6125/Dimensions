// Stress Test (View menu): hold some faces of a body, push on others with a weight, and see how hard the part is worked,
// how it bends and how much margin it has in its filament. The engine is CADStress (Netgen's mesh, an Accelerate solve).
// Mac only, like Check for Printing.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import SwiftUI

struct StressPanel: View {
    @Bindable var model: DocumentModel
    static let width: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            Text("Strength").font(.headline)
            if !model.document.stressTests.isEmpty { testList }
            step("Hold — pick the faces that are screwed, glued or clamped, then click Hold",
                 count: model.activeStressTest?.held.count ?? 0, noun: "held")
            Button("Hold") { model.holdSelectedFaces() }
            step("Push — pick the faces the weight presses on", count: model.activeStressTest?.pushes.count ?? 0, noun: "weight")
            HStack {
                TextField("Amount", value: $model.stressPushAmount, format: .number.precision(.fractionLength(0...2)))
                    .frame(width: 64)
                Picker("Unit", selection: $model.stressPushUnit) {
                    Text("kg").tag(StressPush.Unit.kilograms)
                    Text("N").tag(StressPush.Unit.newtons)
                }
                .labelsHidden()
                .fixedSize()
                Picker("Direction", selection: $model.stressPushDirection) {
                    ForEach(StressPush.Direction.allCases, id: \.self) { Text(Self.title(of: $0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Button("Push") {
                model.pushOnSelectedFaces(amount: model.stressPushAmount, unit: model.stressPushUnit, direction: model.stressPushDirection)
            }
            Divider()
            HStack {
                Picker("Detail", selection: sizeBinding) {
                    Text("Coarse").tag(MeshSizeChoice.coarse)
                    Text("Normal").tag(MeshSizeChoice.normal)
                    Text("Fine").tag(MeshSizeChoice.fine)
                }
                .fixedSize()
                Spacer()
                if model.stressRunning {
                    Button("Stop") { model.cancelStressTest() }
                } else {
                    Button("Run") { model.runStressTest() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.activeStressTest == nil)
                }
            }
            if model.stressRunning {
                ProgressView(value: model.stressProgress) {
                    Text(model.stressProgress < 0.2 ? "Meshing…" : "Solving…").font(.caption)
                }
            }
            if let message = model.stressMessage {
                Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            StressResultView(model: model)
            if let test = model.activeStressTest {
                Button("Delete \(test.name)", role: .destructive) { model.deleteStressTest(test.id) }
                    .buttonStyle(.link)
            }
        }
        .padding(DS.Spacing.space6)
        .frame(width: Self.width)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
    }

    /// The part's tests, each with how it stands; click one to work on it.
    private var testList: some View {
        let weakest = model.weakestStressTest
        return VStack(alignment: .leading, spacing: DS.Spacing.space2) {
            ForEach(model.document.stressTests) { test in
                Button { model.chooseStressTest(test.id) } label: {
                    HStack {
                        Text(test.name).fontWeight(test.id == model.activeStressTest?.id ? .semibold : .regular)
                        Spacer()
                        if test.id == weakest { Text("Weakest").font(.caption.bold()).foregroundStyle(.orange) }
                        Text(Self.verdict(of: test.id, model)).font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// One test's standing, in a word or two.
    static func verdict(of id: String, _ model: DocumentModel) -> String {
        guard let o = model.stressOutcomes[id] else { return "Not run yet" }
        if model.stressStale(id) { return "Changed, run again" }
        return marginLines(margin: o.margin, layerMargin: o.layerMargin, bendsTooFar: o.bendsTooFar).verdict
    }

    private var sizeBinding: Binding<MeshSizeChoice> {
        Binding(get: { model.activeStressTest?.size ?? .normal },
                set: { size in
                    guard let id = model.activeStressTest?.id else { return }
                    model.mutate("Test Detail") { doc in
                        if let i = doc.stressTests.firstIndex(where: { $0.id == id }) { doc.stressTests[i].size = size }
                    }
                })
    }

    private func step(_ text: String, count: Int, noun: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space1) {
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            if count > 0 {
                Text(count == 1 ? "1 \(noun == "held" ? "face held" : "weight")" : "\(count) \(noun == "held" ? "faces held" : "weights")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    static func title(of d: StressPush.Direction) -> String {
        switch d {
        case .down: "Down"
        case .up: "Up"
        case .intoFace: "Into the face"
        case .plusX: "+X"
        case .minusX: "−X"
        case .plusY: "+Y"
        case .minusY: "−Y"
        }
    }

    /// What went wrong, as the panel says it.
    static func message(for error: Error) -> String {
        switch error as? StressError {
        case .notHeld: "Hold at least one face."
        case .unstable: "The part can still move. Hold another face."
        case .noLoad: "Push on at least one face."
        case .tooDetailed: "Too detailed for this size. Try Coarse."
        case .unsupportedMaterial(let name): "\(name) is too soft to simulate this way."
        case .meshFailed(let why): "Couldn't fill this shape with elements: \(why)"
        case nil: error.localizedDescription
        }
    }

    /// The reminder that the test assumes a solid part, when the slicer settings print it with less infill.
    static func infillLine(_ infill: Double?) -> String? {
        guard let infill, infill < 1 else { return nil }
        return "Assumes a solid part. Printed at \(Int((infill * 100).rounded())) % infill it is weaker."
    }
}

extension StressPanel {
    /// The margin as the panel words it: a verdict, the sentence, and the warnings that go with it.
    static func marginLines(margin: Double, layerMargin: Double, bendsTooFar: Bool)
        -> (verdict: String, sentence: String, notes: [String]) {
        let verdict = margin >= 3 ? "Comfortable" : margin >= 1.5 ? "Tight" : "May break"
        let m = times(margin)
        var notes: [String] = []
        if layerMargin < margin {
            notes.append("Across the layers only \(times(layerMargin))×: printed parts split along layer lines first.")
        }
        if bendsTooFar { notes.append("It bends a lot; the real part may behave differently.") }
        return (verdict, "Safety margin \(m)× (about \(m) times the weight before it breaks)", notes)
    }

    /// A margin with one decimal ("3.4"), or none past 100.
    static func times(_ x: Double) -> String {
        x >= 100 ? String(Int(x.rounded())) : String(format: "%.1f", x)
    }
}

/// The result under the panel's controls: the margin, the colours' legend, the bend.
struct StressResultView: View {
    @Bindable var model: DocumentModel
    var body: some View {
        if let o = model.stressOutcome, !model.stressStale {
            let lines = StressPanel.marginLines(margin: o.margin, layerMargin: o.layerMargin, bendsTooFar: o.bendsTooFar)
            VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                Label(lines.verdict, systemImage: o.margin >= 3 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(o.margin >= 3 ? .green : o.margin >= 1.5 ? .orange : .red)
                    .font(.callout.weight(.semibold))
                Text(lines.sentence).font(.callout).fixedSize(horizontal: false, vertical: true)
                ForEach(lines.notes, id: \.self) { note in
                    Text(note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("In \(o.material.name). Largest bend \(o.result.maxDisplacement, format: .number.precision(.fractionLength(2))) mm.")
                    .font(.caption).foregroundStyle(.secondary)
                legend
                Toggle("Show the bend", isOn: $model.showStressBend)
                if model.showStressBend {
                    Text("Bend shown ×\(Int(StressView.bendScale(o)))").font(.caption).foregroundStyle(.secondary)
                }
                if let line = StressPanel.infillLine(Preferences.bambuStudioProcess?.infill) {
                    Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if model.stressOutcome != nil {
            Text("The part changed. Run again.").font(.callout).foregroundStyle(.secondary)
        }
    }

    /// The colour ramp the part is drawn in, from barely worked to the filament's strength.
    private var legend: some View {
        VStack(alignment: .leading, spacing: 2) {
            LinearGradient(colors: [.blue, .cyan, .green, .yellow, .red], startPoint: .leading, endPoint: .trailing)
                .frame(height: 8)
                .clipShape(.capsule)
            HStack {
                Text("Barely worked")
                Spacer()
                Text("At its strength")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }
}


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
    @State private var amount = 1.0
    @State private var unit = StressPush.Unit.kilograms
    @State private var direction = StressPush.Direction.down

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            HStack {
                Text("Stress Test").font(.headline)
                Spacer()
                HeaderIconButton(systemImage: "xmark", help: "Close the stress test") { model.showStressTest = false }
            }
            step("Hold — pick the faces that are screwed, glued or clamped, then click Hold",
                 count: model.document.stress?.held.count ?? 0, noun: "held")
            Button("Hold") { model.holdSelectedFaces() }
            step("Push — pick the faces the weight presses on", count: model.document.stress?.pushes.count ?? 0, noun: "weight")
            HStack {
                TextField("Amount", value: $amount, format: .number.precision(.fractionLength(0...2)))
                    .frame(width: 64)
                Picker("Unit", selection: $unit) {
                    Text("kg").tag(StressPush.Unit.kilograms)
                    Text("N").tag(StressPush.Unit.newtons)
                }
                .labelsHidden()
                .fixedSize()
                Picker("Direction", selection: $direction) {
                    ForEach(StressPush.Direction.allCases, id: \.self) { Text(Self.title(of: $0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Button("Push") { model.pushOnSelectedFaces(amount: amount, unit: unit, direction: direction) }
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
                        .disabled(model.document.stress == nil)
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
            if model.document.stress != nil {
                Button("Clear", role: .destructive) { model.clearStressTest() }
                    .buttonStyle(.link)
            }
        }
        .padding(DS.Spacing.space6)
        .frame(width: Self.width)
        .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
    }

    private var sizeBinding: Binding<MeshSizeChoice> {
        Binding(get: { model.document.stress?.size ?? .normal },
                set: { size in model.mutate("Stress Test Detail") { $0.stress?.size = size } })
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

extension DocumentModel {
    /// The picked faces, if they all belong to one body; otherwise nil, with the reason in the panel.
    private func pickedFaces() -> (body: FeatureID, faces: [FaceRef])? {
        let refs = selection.compactMap { faceRef($0) }
        guard let first = refs.first else { stressMessage = "Pick the faces first."; return nil }
        guard refs.allSatisfy({ $0.body == first.body }) else { stressMessage = "Pick faces of one body."; return nil }
        if let setup = document.stress, setup.body != first.body, bodies.contains(where: { $0.id == setup.body }) {
            stressMessage = "The test is on another body. Clear it first."
            return nil
        }
        stressMessage = nil
        return (first.body, refs)
    }

    /// The setup for `body`: the one there is, or a new one when there is none (or its body is gone).
    private func setup(for body: FeatureID, in doc: CADDocument) -> StressSetup {
        if let s = doc.stress, s.body == body { return s }
        return StressSetup(body: body)
    }

    func holdSelectedFaces() {
        guard let (body, faces) = pickedFaces() else { return }
        mutate("Hold Faces") { doc in
            var s = setup(for: body, in: doc)
            for f in faces where !s.held.contains(f) { s.held.append(f) }
            doc.stress = s
        }
    }

    func pushOnSelectedFaces(amount: Double, unit: StressPush.Unit, direction: StressPush.Direction) {
        guard let (body, faces) = pickedFaces() else { return }
        mutate("Push on Faces") { doc in
            var s = setup(for: body, in: doc)
            s.pushes.append(StressPush(faces: faces, amount: amount, unit: unit, direction: direction))
            doc.stress = s
        }
    }

    func clearStressTest() {
        cancelStressTest()
        stressOutcome = nil
        stressMessage = nil
        stressRanOn = nil
        mutate("Clear Stress Test") { $0.stress = nil }
    }

    /// The shown outcome no longer matches the part: the body was rebuilt or the setup changed since the run.
    var stressStale: Bool {
        guard stressOutcome != nil, let ran = stressRanOn else { return false }
        guard let body = bodies.first(where: { $0.id == ran.setup.body })?.body else { return true }
        return ObjectIdentifier(body) != ran.body || document.stress != ran.setup
    }

    /// Runs the test off the main thread; the panel shows its progress and can stop it.
    func runStressTest() {
        guard let setup = document.stress, let body = bodies.first(where: { $0.id == setup.body })?.body else {
            stressMessage = "Hold at least one face."
            return
        }
        stressTask?.cancel()
        stressRunning = true
        stressProgress = 0
        stressMessage = nil
        let filament = filamentLine(of: setup.body)
        let identity = ObjectIdentifier(body)
        stressTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let outcome = try StressRun.run(setup, body: body, filament: filament) { p in
                    Task { @MainActor in if self?.stressRunning == true { self?.stressProgress = p } }
                }
                try Task.checkCancellation()
                await MainActor.run {
                    guard let self else { return }
                    self.stressOutcome = outcome
                    self.stressRanOn = (identity, setup)
                    self.stressRun += 1
                    self.stressRunning = false
                    if outcome.missingFaces > 0 {
                        self.stressMessage = outcome.missingFaces == 1 ? "1 face is no longer on the part and was left out."
                            : "\(outcome.missingFaces) faces are no longer on the part and were left out."
                    }
                }
            } catch is CancellationError {
                await MainActor.run { self?.stressRunning = false }
            } catch {
                await MainActor.run {
                    self?.stressRunning = false
                    self?.stressMessage = StressPanel.message(for: error)
                }
            }
        }
    }

    func cancelStressTest() {
        stressTask?.cancel()
        stressRunning = false
    }
}

// Steps that stopped working because of a change: they are named once, with Undo and Show, and the bottom line keeps saying so until
// they work again.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import SwiftUI

/// The steps a change has just broken, in words.
struct StepTrouble: Equatable {
    var steps: [FeatureID]
    var title: String
    var message: String
    /// How many changes were made since they last worked: what Undo takes back.
    var changes: Int
    /// The part as it was then.
    var before: CADDocument

    /// `reason`: what is wrong with the one step, when it is only one.
    init(steps: [FeatureID], names: [String], reason: String?, changes: Int, before: CADDocument) {
        self.steps = steps
        self.changes = changes
        self.before = before
        if names.count == 1 {
            title = "\(names[0]) no longer works"
            message = [reason, "The part is shown without it."].compactMap { $0 }.joined(separator: " ")
        } else {
            title = "\(names.count) steps no longer work"
            message = "\(Self.list(names)). The part is shown without them. Click Show to see what is wrong with the first."
        }
    }

    /// The first of the steps that is a sketch without its face: the message offers it another.
    @MainActor func lostSketch(in model: DocumentModel) -> FeatureID? {
        steps.first { model.hasLostItsFace($0) && model.canPutOnAnotherFace($0) }
    }

    var undoTitle: String {changes == 1 ? "Undo" : "Undo the Last \(changes) Changes" }

    /// Every name while there are few, then how many more.
    static func list(_ names: [String]) -> String {
        let said = names.count > 5 ? Array(names.prefix(4)) + ["\(names.count - 4) more"] : names
        return ListFormatter.localizedString(byJoining: said)
    }
}

extension DocumentModel {
    /// The steps that can't be built, or cut nothing, in the order of the timeline.
    var brokenSteps: [FeatureID] {
        guard !troubledSteps.isEmpty else { return [] }
        return document.activeFeatures.filter { !$0.suppressed && troubledSteps.contains($0.id) }.map(\.id)
    }

    /// "1 step has a problem", for the bottom line; nil when all of them work.
    var brokenStepsWords: String? {
        let count = brokenSteps.count
        return count == 0 ? nil : count == 1 ? "1 step has a problem" : "\(count) steps have a problem"
    }

    /// Takes in how the steps came out of a rebuild of the part as it is now. `quietly`: something else says it, or the user has just
    /// undone something. A step that never worked is only counted, and so is one the user is changing: its own panel says why.
    func noteSteps(quietly: Bool) {
        guard let result else { return }
        var built = Array(document.activeFeatures)
        // While a sketch is edited, the steps after it aren't built.
        if let session = sketchSession, let i = document.index(of: session.featureID) { built = Array(built.prefix(i + 1)) }
        var lost: [Feature] = []
        for step in built where !step.suppressed {
            guard result.errors[step.id] != nil || result.idleCuts.contains(step.id) else {
                troubledSteps.remove(step.id)
                soundSteps[step.id] = step
                noteDrawn(step, in: result)
                continue
            }
            troubledSteps.insert(step.id)
            guard let before = soundSteps.removeValue(forKey: step.id) else { continue }
            let atHand = step.id == newFeature || step.id == sketchSession?.featureID || (step.id == selectedFeature && before.kind != step.kind)
            if !atHand { lost.append(step) }
        }
        if let shown = stepTrouble, troubledSteps.isDisjoint(with: shown.steps) { stepTrouble = nil }
        if !lost.isEmpty, !quietly {
            stepTrouble = StepTrouble(steps: lost.map(\.id), names: lost.map(\.name),
                                      reason: lost.count == 1 ? errorText(of: lost[0].id) ?? warningText(of: lost[0].id) : nil,
                                      changes: changesSinceSound, before: soundDocument)
        }
        if sketchSession == nil {
            soundDocument = document
            changesSinceSound = 0
        }
    }

    /// Undo in the message: takes back what was changed since the steps last worked (a sketch can have been changed several times).
    func undoStepTrouble(_ trouble: StepTrouble) {
        stepTrouble = nil
        for _ in 0..<trouble.changes {
            guard let undoManager, undoManager.canUndo, document.ignoringPresentation != trouble.before.ignoringPresentation else { return }
            undoManager.undo()
        }
    }

    /// Opens a step in the Inspector, with the timeline: in Design, wherever the user is.
    func showBrokenStep(_ id: FeatureID) {
        stepTrouble = nil
        guard document.index(of: id) != nil else { return }
        if sketchSession != nil { finishSketch() }
        if pendingTool != nil { cancelTool() }
        ensureDesignWorkspace()
        showTimeline = true
        showInspector = true
        inspectorOpen = true
        selection = []
        bringIntoModel(id)
        selectedFeature = id
    }
}

extension View {
    /// Says which steps a change broke. Esc leaves it as it is, like OK.
    func stepTroubleMessage(_ model: DocumentModel) -> some View {
        alert(model.stepTrouble?.title ?? "", isPresented: Binding(get: { model.stepTrouble != nil }, set: { if !$0 { model.stepTrouble = nil } }),
              presenting: model.stepTrouble) { trouble in
            if let sketch = trouble.lostSketch(in: model) {
                Button(DocumentModel.otherFaceTitle) { model.showBrokenStep(sketch); model.putOnAnotherFace(sketch) }
            }
            Button("Show") { if let first = trouble.steps.first { model.showBrokenStep(first) } }
            if trouble.changes > 0, model.undoManager?.canUndo == true {
                Button(trouble.undoTitle) { model.undoStepTrouble(trouble) }
            }
            Button("OK", role: .cancel) { model.stepTrouble = nil }
        } message: { Text($0.message) }
    }
}

// "Put on Another Face": a sketch goes onto another flat face or plane, with its sizes, and what was made from it follows.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation

extension DocumentModel {
    /// What the button and the menus call it.
    nonisolated static let otherFaceTitle = "Put on Another Face…"
    nonisolated static let otherFaceHelp = "Click another flat face, or a plane, for this sketch. Its sizes stay, and what was made from it follows."

    /// Whether this is a sketch that may be changed.
    func canPutOnAnotherFace(_ id: FeatureID) -> Bool { isSketch(id) && !isLocked(id) }

    /// Whether this is a sketch that can't be built because the face, part or plane it was drawn on is gone.
    func hasLostItsFace(_ id: FeatureID) -> Bool {
        guard isSketch(id), let error = result?.errors[id] else { return false }
        return FeatureErrorWords.lostPlace(error) != nil
    }

    /// Waits for a click on the face or plane this sketch goes on. Esc leaves it where it is.
    func putOnAnotherFace(_ id: FeatureID) {
        guard canPutOnAnotherFace(id) else { return }
        askForSketchPlane(for: id)
    }

    /// Notes where a sketch lies and what is drawn in it, for the day its face is gone. Not of one that a later step moves:
    /// what was built then is not where its face is.
    func noteDrawn(_ step: Feature, in result: RegenResult) {
        guard case .sketch(let sf) = step.kind, let built = result.sketches[step.id] else { return }
        let moved = document.activeFeatures.contains { f in
            guard !f.suppressed, f.references.contains(step.id) else { return false }
            switch f.kind {
            case .move, .rotate, .scale: return true
            default: return false
            }
        }
        drawnSketches[step.id] = moved ? nil : SketchReplane.Drawn(plane: sf.plane, built: built)
    }

    /// The click: worked out aside, as it may take a rebuild, then put in as one change. A face that won't do says why, and the
    /// question stays open.
    func putSketch(_ id: FeatureID, on plane: PlaneRef) {
        let doc = document, drawn = drawnSketches[id], cache = RegenCache(startingFrom: regenCache)
        sketchMove?.cancel()
        sketchMove = Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<SketchReplane.Moved, any Error> in
                guard KernelActivity.shared.begin() else { return .failure(CancellationError()) }  // the app is quitting
                defer { KernelActivity.shared.end() }
                return Result { try SketchReplane.move(id, to: plane, in: doc, drawn: drawn, cache: cache) }
            }.value
            // Esc, another click or another change in the meantime: this one is off.
            guard !Task.isCancelled, movingSketch == id, document.ignoringPresentation == doc.ignoringPresentation else { return }
            switch outcome {
            case .failure(let error):
                guard let refusal = error as? SketchReplane.Refusal else { return }
                alert = AlertInfo(title: "\(featureName(id)) can't go there", message: words(for: refusal, sketch: id))
            case .success(let moved):
                let lost = moved.lost.isEmpty ? nil : lostEdgesMessage(moved.lost, sketch: id)
                cancelSketchPlanePick()
                selection = []
                selectedFeature = id
                mutate("Put on Another Face") { $0.features = moved.document.features }
                if let lost { alert = lost }
            }
        }
    }

    private func words(for refusal: SketchReplane.Refusal, sketch id: FeatureID) -> String {
        let name = featureName(id), before = " Choose a face or plane that was there before it."
        return switch refusal {
        case .notFlat: "That face isn't flat. Choose a flat face, or the floor, front or side plane."
        case .madeFromSketch(let step): "That \(isPlaneStep(step) ? "plane" : "face") is made from \(name) itself, by \(featureName(step))." + before
        case .later(let step): "\(featureName(step)) comes after \(name) in the timeline." + before
        case .notThereYet: "A step after \(name) makes or changes that face." + before
        case .missing: "That face or plane isn't there any more." + " Choose another one."
        }
    }

    private func isPlaneStep(_ id: FeatureID) -> Bool {
        if case .plane? = document.features.first(where: { $0.id == id })?.kind { return true }
        return false
    }

    private func lostEdgesMessage(_ lost: [SketchProjection], sketch id: FeatureID) -> AlertInfo {
        var from: [String] = []
        for p in lost {
            let source = p.edge.body
            let name = document.index(of: source) == nil ? "a part that is gone" : isSketch(source) ? featureName(source) : bodyName(source)
            if !from.contains(name) { from.append(name) }
        }
        let one = lost.count == 1
        return AlertInfo(title: one ? "1 edge no longer follows the part" : "\(lost.count) edges no longer follow the part",
                         message: "\(featureName(id)) had brought \(one ? "it" : "them") in from \(StepTrouble.list(from)). "
                            + (one ? "It is a plain dashed line now, where it was in the drawing." : "They are plain dashed lines now, where they were in the drawing."))
    }
}

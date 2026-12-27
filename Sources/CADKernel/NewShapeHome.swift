// Which body a newly made shape belongs to.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore

extension RegenResult {
    /// The step, about to be added after this result, with its Join made to suit: a shape that reaches no body is a body of its own, and
    /// one that reaches only older bodies joins the newest of those. Join by itself takes the newest body however far away it is, which
    /// made one body of two things with nothing between them. Only for a new step: what a saved one does stays as it was. A step that
    /// can't be built yet, or is no Join, comes back as it is.
    /// `hidden` bodies are not there to join: the new shape would go out of sight with them.
    public func settingJoin(of feature: Feature, hidden: Set<FeatureID> = []) -> Feature {
        guard feature.kind.bodyOperation == .join, let newest else { return feature }
        var alone = feature
        alone.kind.setBodyOperation(.newBody, target: nil)
        var trial = self
        do {
            switch alone.kind {
            case .extrude(let f): try Regenerator.extrude(f, alone, &trial)
            case .revolve(let f): try Regenerator.revolve(f, alone, &trial)
            case .sweep(let f): try Regenerator.sweep(f, alone, &trial)
            case .loft(let f): try Regenerator.loft(f, alone, &trial)
            case .twistSweep(let f): try Regenerator.twistSweep(f, alone, &trial)
            default: return feature
            }
        } catch { return feature }
        guard let shape = trial.body(feature.id), let box = shape.bounds else { return feature }
        let reached = bodies.indices.filter { i in
            let body = bodies[i].body
            guard !boltBodies.contains(bodies[i].id), !hidden.contains(bodies[i].id), body.bounds.map({ overlaps($0, box) }) ?? true else { return false }
            // The boxes overlap also in the empty corner of an L. Measuring takes long on a body of very many faces (a thread, a mesh).
            guard body.faceCount + shape.faceCount < 400, let gap = try? shape.distance(.body, to: body, .body).distance else { return true }
            return gap < 1e-3
        }
        guard let last = reached.last else { return alone }
        guard last != newest else { return feature }
        var joined = feature
        joined.kind.setBodyOperation(.join, target: bodies[last].id)
        return joined
    }
}

private extension Feature.Kind {
    var bodyOperation: BodyOperation? {
        switch self {
        case .extrude(let f): f.operation
        case .revolve(let f): f.operation
        case .sweep(let f): f.operation
        case .loft(let f): f.operation
        case .twistSweep(let f): f.operation
        default: nil
        }
    }

    mutating func setBodyOperation(_ operation: BodyOperation, target: FeatureID?) {
        switch self {
        case .extrude(var f): f.operation = operation; f.target = target; self = .extrude(f)
        case .revolve(var f): f.operation = operation; f.target = target; self = .revolve(f)
        case .sweep(var f): f.operation = operation; f.target = target; self = .sweep(f)
        case .loft(var f): f.operation = operation; f.target = target; self = .loft(f)
        case .twistSweep(var f): f.operation = operation; f.target = target; self = .twistSweep(f)
        default: break
        }
    }
}

// Which parameters shape what is picked, and what a parameter shapes: a click on the one lights up the other.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation

extension DocumentModel {
    /// The parameters that size what is picked: of the steps that made the picked face or edge, of every step of a part picked whole,
    /// or of the step selected in the timeline. With the parameters those are worked out from.
    var pickedParameters: Set<String> {
        guard !document.parameters.isEmpty else { return [] }
        if let id = selectedFeature { return parameters(of: [id]) }
        var names = Set<String>()
        for pick in selection {
            switch pick.kind {
            case .face, .edge:
                guard let body = meshes[safe: pick.body]?.id else { continue }
                let own = pick.isWholeBody ? [] : parameters(of: creatingFeature(of: pick).map { [$0] } ?? [])
                names.formUnion(own.isEmpty ? parameters(of: steps(making: body)) : own)  // a side sized by plain numbers: the whole part's
            default:
                if let id = owner(of: pick) { names.formUnion(parameters(of: [id])) }
            }
        }
        return names
    }

    /// What the parameter being worked on shapes: the steps that follow it, the bodies those change, and what of them to light up.
    var shapedByFocusedParameter: (ids: Set<FeatureID>, picks: [UInt32])? {
        guard let name = focusedParameter, let result, document.parameters.contains(where: { $0.name == name }) else { return nil }
        // The parameter, and those worked out from it.
        var names: Set<String> = [name], grew = true
        while grew {
            let more = document.parameters.filter { !names.contains($0.name) && !Self.parameterNames(in: [$0.expression]).isDisjoint(with: names) }
            grew = !more.isEmpty
            names.formUnion(more.map(\.name))
        }
        var steps = Set(liveSteps.filter { !Self.parameterNames(in: $0.kind.expressions).isDisjoint(with: names) }.map(\.id))
        // What is drawn from a sketch or stands on a plane follows it.
        for f in liveSteps where !f.references.isDisjoint(with: steps.filter(isDrawnFrom)) { steps.insert(f.id) }

        var ids = steps, picks: [UInt32] = []
        let faceless = liveSteps.filter { steps.contains($0.id) && !stepsWithFaces.contains($0.id) }.reduce(into: Set<FeatureID>()) { $0.formUnion($1.references) }
        for body in result.bodies {
            guard let i = meshes.firstIndex(where: { $0.id == body.id }) else { continue }
            let faces = body.body.faceNames.indices.filter { steps.contains(Self.step(ofFace: body.body.faceNames[$0])) }
            // A move or a scale makes no face of its own: it is the whole part that follows.
            if faces.count == body.body.faceNames.count || faceless.contains(Regenerator.rootBody(body.id)) {
                picks.append(PickID(wholeBody: i).raw)
            } else if !faces.isEmpty {
                picks += faces.map { PickID(body: i, face: $0).raw }
            } else { continue }
            ids.insert(body.id)
        }
        return (ids, picks)
    }

    // MARK: steps and names

    /// The steps that are built: not turned off, nor past the timeline's marker.
    private var liveSteps: [Feature] { document.features.prefix(document.rollback ?? document.features.count).filter { !$0.suppressed } }

    /// Every face is named "<step>.…".
    private static func step(ofFace name: String) -> FeatureID { String(name.prefix { $0 != "." }) }

    private var stepsWithFaces: Set<FeatureID> { (result?.bodies ?? []).reduce(into: []) { $0.formUnion($1.body.faceNames.map(Self.step)) } }

    private func isDrawnFrom(_ id: FeatureID) -> Bool {
        guard let i = document.index(of: id) else { return false }
        switch document.features[i].kind {
        case .sketch, .plane: return true
        default: return false
        }
    }

    /// Every step a body has something of: those that made its faces, and those that only moved or scaled it.
    private func steps(making body: FeatureID) -> Set<FeatureID> {
        let root = Regenerator.rootBody(body), withFaces = stepsWithFaces
        var out = Set((result?.body(body)?.faceNames ?? []).map(Self.step))
        out.insert(root)
        for f in liveSteps where !isDrawnFrom(f.id) && !withFaces.contains(f.id) && f.references.contains(root) { out.insert(f.id) }
        return out
    }

    /// The parameters in the sizes of these steps and of the sketches and planes they are drawn from, and those they are worked out from.
    private func parameters(of steps: Set<FeatureID>) -> Set<String> {
        var seen = Set<FeatureID>(), open = Array(steps), names = Set<String>()
        while let id = open.popLast() {
            guard seen.insert(id).inserted, let i = document.index(of: id) else { continue }
            let f = document.features[i]
            names.formUnion(Self.parameterNames(in: f.kind.expressions))
            open += f.references.filter(isDrawnFrom)
        }
        let formulas = Dictionary(document.parameters.map { ($0.name, $0.expression) }, uniquingKeysWith: { a, _ in a })
        var found = Set<String>(), left = Array(names)
        while let name = left.popLast() {
            guard let formula = formulas[name], found.insert(name).inserted else { continue }
            left += Self.parameterNames(in: [formula])
        }
        return found
    }

    private static func parameterNames(in expressions: [String]) -> Set<String> {
        expressions.reduce(into: []) { $0.formUnion((try? Expressions.parse($1))?.references ?? []) }
    }
}

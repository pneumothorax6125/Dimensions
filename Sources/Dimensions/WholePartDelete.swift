// ⌫ with a whole part picked: everything that made it goes, not only the step it is named after, which left the rest broken.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel

/// What deleting whole parts does to the timeline.
struct PartDeletion {
    /// The steps that go: what made the parts, what was done to them, and the sketches and planes only those used.
    var gone: Set<FeatureID> = []
    /// Steps that go on without the parts, for the bodies they also work on (a Move of two bodies).
    var changed: [FeatureID: Feature] = [:]
    /// Steps of other parts that need one of these.
    var broken: [Feature] = []
    /// Bodies that were not picked and go too, since they come from the same step (the other half of a cut).
    var alongside: [String] = []
}

extension DocumentModel {
    /// Deletes whole parts the user picked, after asking when something else would go or break with them. False when a locked step
    /// is among what made them, or there is nothing to delete.
    func askThenDeleteParts(_ ids: [FeatureID]) -> Bool {
        guard let plan = partDeletion(of: ids), !plan.gone.contains(where: isLocked) else { return false }
        if !plan.broken.isEmpty || !plan.alongside.isEmpty {
            let names = bodies.filter { ids.contains($0.id) }.map(\.name)
            guard confirmDelete(DeleteQuestion(deletingParts: names, plan)) != .cancel else { return true }
        }
        mutate(ids.count == 1 ? "Delete Part" : "Delete Parts") { doc in
            if let r = doc.rollback { doc.rollback = r - doc.features.prefix(r).filter { plan.gone.contains($0.id) }.count }
            doc.features = doc.features.filter { !plan.gone.contains($0.id) }.map { plan.changed[$0.id] ?? $0 }
            if doc.rollback == doc.features.count { doc.rollback = nil }
        }
        if let id = selectedFeature, plan.gone.contains(id) { selectedFeature = nil }
        return true
    }

    func partDeletion(of ids: [FeatureID]) -> PartDeletion? {
        guard let result else { return nil }
        let roots = Set(ids.map(Regenerator.rootBody)).filter { document.index(of: $0) != nil }
        guard !roots.isEmpty else { return nil }
        func makers(_ body: BodyResult) -> Set<FeatureID> { Set(body.body.faceNames.map { String($0.prefix { $0 != "." }) }) }

        var plan = PartDeletion()
        plan.alongside = result.bodies.filter { roots.contains(Regenerator.rootBody($0.id)) && !ids.contains($0.id) }.map(\.name)
        let staying = result.bodies.filter { !roots.contains(Regenerator.rootBody($0.id)) }
        let stay = Set(staying.map { Regenerator.rootBody($0.id) })
        let onOthers = staying.reduce(into: Set<FeatureID>()) { $0.formUnion(makers($1)) }
        let onThese = result.bodies.filter { roots.contains(Regenerator.rootBody($0.id)) }.reduce(into: Set<FeatureID>()) { $0.formUnion(makers($1)) }
        // Past the timeline's marker nothing is built, so what a step there makes is not known: it is never taken without asking.
        let built = Set(document.features.prefix(document.rollback ?? document.features.count).map(\.id))
        let refs = Dictionary(uniqueKeysWithValues: document.features.map { ($0.id, Set($0.references.map(Regenerator.rootBody))) })

        // Whatever a step that stays is built from stays with it.
        var needed = stay.union(document.features.map(\.id).filter { !built.contains($0) })
        for f in document.features where !(refs[f.id] ?? []).isDisjoint(with: stay) && (refs[f.id] ?? []).isDisjoint(with: roots) { needed.insert(f.id) }
        var waiting = Array(needed)
        while let id = waiting.popLast() {
            for r in refs[id] ?? [] where !roots.contains(r) && needed.insert(r).inserted { waiting.append(r) }
        }

        plan.gone = roots.union(onThese.filter { document.index(of: $0) != nil && !onOthers.contains($0) && !needed.contains($0) })
        var again = true
        while again {
            again = false
            plan.changed = [:]
            plan.broken = []
            for f in document.features where !plan.gone.contains(f.id) {
                if !(refs[f.id] ?? []).isDisjoint(with: plan.gone) {
                    let left = f.without(plan.gone, worksOnOthers: onOthers.contains(f.id))
                    if let left, Set(left.references.map(Regenerator.rootBody)).isDisjoint(with: plan.gone) {
                        plan.changed[f.id] = left
                    } else if needed.contains(f.id) || left != nil && !(refs[f.id] ?? []).isDisjoint(with: stay) {
                        plan.broken.append(f)
                    } else {
                        plan.gone.insert(f.id)
                        again = true
                    }
                } else if !needed.contains(f.id) {  // a sketch, a plane or a joined body that only what goes was using
                    let users = document.features.filter { (refs[$0.id] ?? []).contains(f.id) }
                    if !users.isEmpty, users.allSatisfy({ plan.gone.contains($0.id) }) {
                        plan.gone.insert(f.id)
                        again = true
                    }
                }
            }
        }
        return plan
    }
}

private extension Feature {
    /// This step without the bodies that go; nil when it was about them alone. `worksOnOthers`: it shaped a body that stays, so a cut
    /// that names one of them as its target goes on through the others.
    func without(_ gone: Set<FeatureID>, worksOnOthers: Bool) -> Feature? {
        func goes(_ id: FeatureID?) -> Bool { id.map { gone.contains(Regenerator.rootBody($0)) } ?? false }
        func kept(_ ids: [FeatureID]) -> [FeatureID] { ids.filter { !goes($0) } }
        /// The target and targets of a step that adds to or cuts bodies; false when there is none left.
        func retarget(_ target: inout FeatureID?, _ targets: inout [FeatureID]?) -> Bool {
            let had = goes(target) || targets?.contains { goes($0) } == true
            targets = targets.map(kept)
            if targets?.isEmpty == true { targets = nil }
            if goes(target) { target = nil }
            return !had || worksOnOthers || targets != nil
        }
        var out = self
        var stays = true
        switch kind {
        case .extrude(var f): stays = retarget(&f.target, &f.targets); out.kind = .extrude(f)
        case .sweep(var f): stays = retarget(&f.target, &f.targets); out.kind = .sweep(f)
        case .twistSweep(var f): stays = retarget(&f.target, &f.targets); out.kind = .twistSweep(f)
        case .revolve(let f): stays = !goes(f.target)
        case .loft(let f): stays = !goes(f.target)
        case .rib(let f): stays = !goes(f.target)
        case .pipe(let f): stays = !goes(f.target)
        case .primitive(let f): stays = !goes(f.target)
        case .project(let f): stays = !goes(f.target)
        case .shell(let f): stays = !goes(f.body)
        case .draft(let f): stays = !goes(f.body)
        case .combine(var f):
            f.tools = kept(f.tools)
            stays = !goes(f.target) && !f.tools.isEmpty
            out.kind = .combine(f)
        case .move(var f):
            f.bodies = kept(f.bodies); f.sketches = kept(f.sketches)
            stays = !f.bodies.isEmpty || !f.sketches.isEmpty
            out.kind = .move(f)
        case .scale(var f):
            f.bodies = kept(f.bodies); f.sketches = kept(f.sketches)
            stays = !f.bodies.isEmpty || !f.sketches.isEmpty
            out.kind = .scale(f)
        case .rotate(var f): f.bodies = kept(f.bodies); stays = !f.bodies.isEmpty; out.kind = .rotate(f)
        case .split(var f): f.bodies = kept(f.bodies); stays = !f.bodies.isEmpty; out.kind = .split(f)
        case .mirror(var f): f.bodies = kept(f.bodies); stays = !f.bodies.isEmpty; out.kind = .mirror(f)
        case .pattern(var f):
            f.bodies = kept(f.bodies); f.features = f.features.map(kept)
            stays = !f.bodies.isEmpty || f.features?.isEmpty == false
            out.kind = .pattern(f)
        case .fillet(var f):
            f.edges.removeAll { goes($0.body) }; f.faces.removeAll { goes($0.body) }
            stays = !f.edges.isEmpty || !f.faces.isEmpty
            out.kind = .fillet(f)
        case .chamfer(var f):
            f.edges.removeAll { goes($0.body) }; f.faces.removeAll { goes($0.body) }
            stays = !f.edges.isEmpty || !f.faces.isEmpty
            out.kind = .chamfer(f)
        case .layOnFloor(var f): f.alongside = kept(f.alongside); stays = !goes(f.face.body); out.kind = .layOnFloor(f)
        default: break
        }
        return stays ? out : nil
    }
}

extension DeleteQuestion {
    init(deletingParts names: [String], _ plan: PartDeletion) {
        title = "Delete \(Self.list(names))?"
        value = nil
        var lines: [String] = []
        if !plan.alongside.isEmpty {
            lines.append("\(Self.list(plan.alongside)) \(plan.alongside.count == 1 ? "comes" : "come") from the same step and will be deleted too.")
        }
        if !plan.broken.isEmpty {
            lines.append("\(Self.list(plan.broken.map(\.name))) \(plan.broken.count == 1 ? "needs it and stops" : "need it and stop") working without it.")
        }
        message = lines.joined(separator: " ")
    }
}

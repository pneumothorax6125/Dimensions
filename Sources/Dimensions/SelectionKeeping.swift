// Keeping the selection on the same thing through an edit. A pick names a place in a list (the second body, its fifth face), and the
// lists change as steps are added and deleted; so before a change each pick is noted by what it points at, and found again after it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel

/// What a pick points at, by name.
enum PickTarget: Equatable {
    case body(FeatureID)
    case face(FeatureID, String)
    case edge(FeatureID, String)
    case profile(FeatureID, ProfileRef)
    case curve(FeatureID, EntityID)
    case plane(FeatureID)
    /// An origin plane or a handle: always in the same place.
    case fixed(PickID)
}

extension DocumentModel {
    /// What a pick points at now; nil when it points at nothing.
    func target(of pick: PickID) -> PickTarget? {
        if pick.isWholeBody { return meshes[safe: pick.body].map { .body($0.id) } }
        switch pick.kind {
        case .face, .edge:
            guard let body = meshes[safe: pick.body]?.id, let name = name(of: pick) else { return nil }
            return pick.isEdge ? .edge(body, name) : .face(body, name)
        case .region: return profile(of: pick).map { .profile($0.sketch, $0.ref) }
        case .sketchCurve: return curve(of: pick).map { .curve($0.sketch, $0.curve) }
        case .plane:
            if OriginPlane(pick: pick) != nil { return .fixed(pick) }
            return constructionPlane(of: pick).map { .plane($0) }
        default: return .fixed(pick)
        }
    }

    /// The pick that points at `target` now; nil when it is gone. `old`, the pick it had, is tried first.
    func pick(at target: PickTarget, was old: PickID) -> PickID? {
        if self.target(of: old) == target { return old }
        func place(_ sketch: FeatureID) -> Int? { sketchSlots.firstIndex(of: sketch).map { $0 + 1 } }
        switch target {
        case .fixed(let pick): return pick
        case .body(let id): return meshes.firstIndex { $0.id == id }.map { PickID(wholeBody: $0) }
        case .face(let id, let name):
            guard let k = meshes.firstIndex(where: { $0.id == id }), let i = meshes[k].mesh.faceNames.firstIndex(of: name) else { return nil }
            return PickID(body: k, face: i)
        case .edge(let id, let name):
            guard let k = meshes.firstIndex(where: { $0.id == id }), let i = meshes[k].mesh.edgeNames.firstIndex(of: name) else { return nil }
            return PickID(body: k, edge: i)
        case .plane(let id):
            return planeFeatures.firstIndex { $0.id == id }.map { PickID(plane: $0 + OriginPlane.allCases.count) }
        case .curve(let sketch, let curve):
            guard let slot = place(sketch), let i = result?.sketches[sketch]?.solved.curves.firstIndex(where: { $0.id == curve }) else { return nil }
            return PickID(sketchCurve: i, slot: slot)
        case .profile(let sketch, let ref):
            guard let slot = place(sketch), let built = result?.sketches[sketch], let region = Regenerator.region(ref, in: built),
                  let i = built.regions.firstIndex(where: { $0.index == region.index }) else { return nil }
            return PickID(region: i, slot: slot)
        }
    }

    /// Makes a change that may move things in the lists, and puts the selection (and what is hovered) back on what it was on. What is
    /// gone is let go.
    func keepingSelection(_ change: () -> Void) {
        let before = selection.map { (pick: $0, target: target(of: $0)) }
        let hover = hovered.map { (pick: $0, target: target(of: $0)) }
        change()
        var seen = Set<UInt32>()  // two profiles can have become one
        let after = before.compactMap { b in b.target.flatMap { pick(at: $0, was: b.pick) } }.filter { seen.insert($0.raw).inserted }
        if after != selection { selection = after }
        if let hover {
            let now = hover.target.flatMap { pick(at: $0, was: hover.pick) }
            if now != hovered { self.hover(now) }
        }
    }
}

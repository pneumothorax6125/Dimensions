// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation

/// Why a step doesn't build, in words the user can act on. The kernel's own words ("edge not found: plate.end|…",
/// "kernel: BRep_API: command not done") stay in the result for the assistant, which can read them; the screen shows these.
enum FeatureErrorWords {
    nonisolated static func plain(_ raw: String, canPickAgain: Bool, inSketch: Bool = false) -> String {
        let lower = raw.lowercased()
        if inSketch, let place = lostPlace(raw) {
            return "The \(place) after an earlier change. Click Put on Another Face and choose where it goes."
        }
        let lost = lower.contains("face not found") ? "faces" : lower.contains("edge not found") ? "edges" : nil
        if inSketch, lost == "edges" || lower.contains("the body with the projected edge") {  // lines brought in from a body: the rest of the drawing is fine
            return "Some edges this sketch brought in are gone after an earlier change. "
                + "Undo that change, or edit the sketch and choose Create ▸ References ▸ Clean Up Stale Projections."
        }
        if let lost {
            return "The \(lost) this step used are gone after an earlier change. "
                + (canPickAgain ? "Click Pick Again and choose them." : "Undo that change, or delete this step and make it again.")
        }
        if noCorner(raw) { return "There is no corner here to round or bevel: the sides already run smoothly into each other. Pick an edge where two sides meet at a corner." }
        if lower.contains("size too large") { return "That size is too big for the faces beside it. Try a smaller one." }
        if lower.contains("opencascade failed") || lower.contains("invalid solid") || lower.hasPrefix("kernel: ") {
            return "This shape couldn't be made at this size. Try a slightly smaller or larger value."
        }
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }

    /// For a sketch that has nothing to lie on any more: what became of it. Nil when something else is wrong with it.
    nonisolated static func lostPlace(_ raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.contains("the body this sketch is on is missing") { return "part this sketch was drawn on is gone" }
        if lower.contains("the construction plane failed or is missing") { return "plane this sketch was drawn on is gone" }
        if lower.contains("face not found") { return "face this sketch was drawn on is gone" }
        if lower.contains("face is not planar") { return "face this sketch was drawn on is no longer flat" }
        return nil
    }

    /// Whether a fillet or chamfer was given smooth edges alone, which no size helps.
    nonisolated static func noCorner(_ raw: String) -> Bool { raw.contains("there is no corner at these edges") }

    /// For a fillet or chamfer that was tried down to `smallest` and never built: a smaller size is no advice then.
    nonisolated static func noSizeFits(_ smallest: String) -> String {
        "Even \(smallest) doesn't work on this edge, so a smaller size won't help. It may run into another round next to it: "
            + "try making this one before that one."
    }

    /// Whether the error means the step's picked edges or faces are gone.
    nonisolated static func lostPicks(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        // A shell or draft whose body or faces are gone says "Pick the faces … again".
        return lower.contains("face not found") || lower.contains("edge not found") || lower.contains("pick the faces")
    }
}

extension DocumentModel {
    /// Whether Pick Again can mend this step: a fillet, chamfer, shell or draft whose edges or faces are gone. (Steps made from
    /// sketch profiles have Reselect for theirs.)
    func canPickAgain(_ id: FeatureID) -> Bool {
        guard let error = result?.errors[id], FeatureErrorWords.lostPicks(error) else { return false }
        return pickAgainTool(id) != nil
    }

    private func pickAgainTool(_ id: FeatureID) -> DesignTool? {
        switch document.features.first(where: { $0.id == id })?.kind {
        case .fillet?: return .fillet
        case .chamfer?: return .chamfer
        case .shell?: return .shell
        case .draft?: return .draft
        default: return nil
        }
    }

    /// What this step is made from, for the words that ask for it: a shell and a draft take no edges.
    func pickAgainWords(_ id: FeatureID) -> String {
        switch pickAgainTool(id) {
        case .shell?, .draft?: return "faces"
        default: return "edges or faces"
        }
    }

    /// Starts picking a step's edges or faces again: clicks select them, Return puts them in the step in place of the old ones,
    /// Esc leaves it as it was.
    func pickAgain(_ id: FeatureID) {
        guard let tool = pickAgainTool(id) else { return }
        if sketchSession != nil { finishSketch(keepingView: true) }
        cancelSketchPlanePick()
        pendingTool = tool
        repicking = id
        selectedFeature = id
        selection = []
        overlayRevision += 1
    }

    /// Return while picking again: the picked edges and faces become the step's.
    func finishPickAgain(_ id: FeatureID, confirmed: Bool) -> Bool {
        guard confirmed else { return false }
        let edges = pickedEdgeRefs(), faces = selection.compactMap { faceRef($0) }
        guard !edges.isEmpty || !faces.isEmpty else {
            let words = pickAgainWords(id)
            alert = AlertInfo(title: words == "faces" ? "Pick at least one face" : "Pick at least one edge or face",
                              message: "Click the \(words) to use, then press Return.")
            return false
        }
        // The face a draft pivots about stays the same while the new faces can still lean away from it.
        var fixed: FaceRef?
        if case .draft(let d)? = document.features.first(where: { $0.id == id })?.kind {
            let candidates = draftFixedCandidates(for: faces.filter { $0.body == faces.first?.body }).map(\.face)
            fixed = candidates.first { $0 == d.fixed } ?? candidates.first
            guard fixed != nil else {
                alert = AlertInfo(title: "Draft needs a flat face that stays put",
                                  message: "Pick faces that stand square to one: the sides of a box, or the wall of a hole.")
                return false
            }
        }
        updateFeature(id, "Pick Again") { f in
            switch f.kind {
            case .fillet(var e): e.edges = edges; e.faces = faces; f.kind = .fillet(e)
            case .chamfer(var e): e.edges = edges; e.faces = faces; f.kind = .chamfer(e)
            case .shell(var s):
                guard let body = faces.first?.body else { break }
                s.body = body; s.faces = faces.filter { $0.body == body }; f.kind = .shell(s)
            case .draft(var d):
                guard let body = faces.first?.body else { break }
                d.body = body; d.faces = faces.filter { $0.body == body && $0 != fixed }; d.fixed = fixed; f.kind = .draft(d)
            default: break
            }
        }
        repicking = nil
        selection = []
        selectedFeature = id
        return true
    }

    /// The edges a fillet or chamfer has nothing to do at (KBody.smoothEdges), as the view's picks, in ascending order: while such
    /// a tool runs the pointer passes over them, to the corner beside them.
    func smoothEdgePicks() -> [UInt32] {
        guard let bodies = result?.bodies else { return [] }
        return meshes.flatMap { m in
            (bodies.first { $0.id == m.id }?.body.smoothEdges ?? []).map { PickID(body: m.index, edge: $0).raw }
        }.sorted()
    }

    /// The edges picked in the view, as the kernel names them.
    func pickedEdgeRefs() -> [EdgeRef] {
        selection.compactMap { pick in
            guard pick.isEdge, pick.body < meshes.count else { return nil }
            let m = meshes[pick.body]
            guard pick.element < m.mesh.edgeNames.count else { return nil }
            return EdgeRef(body: m.id, edge: m.mesh.edgeNames[pick.element])
        }
    }
}

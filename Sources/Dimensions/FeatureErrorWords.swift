// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation

/// Why a step doesn't build, in words the user can act on. The kernel's own words ("edge not found: plate.end|…",
/// "kernel: BRep_API: command not done") stay in the result for the assistant, which can read them; the screen shows these.
enum FeatureErrorWords {
    nonisolated static func plain(_ raw: String, canPickAgain: Bool) -> String {
        let lower = raw.lowercased()
        let lost = lower.contains("face not found") ? "faces" : lower.contains("edge not found") ? "edges" : nil
        if let lost {
            return "The \(lost) this step used are gone after an earlier change. "
                + (canPickAgain ? "Click Pick Again and choose them." : "Undo that change, or delete this step and make it again.")
        }
        if lower.contains("size too large") { return "That size is too big for the faces beside it. Try a smaller one." }
        if lower.contains("opencascade failed") || lower.contains("invalid solid") || lower.hasPrefix("kernel: ") {
            return "This shape couldn't be made at this size. Try a slightly smaller or larger value."
        }
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }

    /// Whether the error means the step's picked edges or faces are gone.
    nonisolated static func lostPicks(_ raw: String) -> Bool {
        let lower = raw.lowercased()
        return lower.contains("face not found") || lower.contains("edge not found")
    }
}

extension DocumentModel {
    /// Whether Pick Again can mend this step: a fillet or chamfer whose edges or faces are gone. (Steps made from sketch
    /// profiles have Reselect for theirs.)
    func canPickAgain(_ id: FeatureID) -> Bool {
        guard let error = result?.errors[id], FeatureErrorWords.lostPicks(error) else { return false }
        return pickAgainTool(id) != nil
    }

    private func pickAgainTool(_ id: FeatureID) -> DesignTool? {
        switch document.features.first(where: { $0.id == id })?.kind {
        case .fillet?: return .fillet
        case .chamfer?: return .chamfer
        default: return nil
        }
    }

    /// Starts picking a fillet's or chamfer's edges or faces again: clicks select them, Return puts them in the step in
    /// place of the old ones, Esc leaves it as it was.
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
            alert = AlertInfo(title: "Pick at least one edge or face", message: "Click the edges or faces to use, then press Return.")
            return false
        }
        updateFeature(id, "Pick Again") { f in
            switch f.kind {
            case .fillet(var e): e.edges = edges; e.faces = faces; f.kind = .fillet(e)
            case .chamfer(var e): e.edges = edges; e.faces = faces; f.kind = .chamfer(e)
            default: break
            }
        }
        repicking = nil
        selection = []
        selectedFeature = id
        return true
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

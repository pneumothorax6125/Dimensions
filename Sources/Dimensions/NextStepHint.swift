// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation

/// What the bottom hint says when nothing else is going on (no sketch open, no tool, nothing hovered or picked):
/// the next step for where the part is, not a list of mouse gestures for faces that may not exist yet.
extension DocumentModel {
    var idleHint: String {
        // The panel of these two says what to do; only the hands are left to tell. In Motion a click presses, it picks no face.
        if workspace == .test, testMode == .motion { return bodies.isEmpty ? "" : "Drag to orbit" }
        if workspace == .test { return bodies.isEmpty ? "" : "Click a face to pick it · ⌘-click to add · drag to orbit" }
        #if os(macOS)
        if workspace == .print, arrangingPlate { return "Drag a body over the plate, or onto the next plate · drag beside it to orbit" }
        #endif
        if workspace == .print { return bodies.isEmpty ? "" : "Click a side · ⇧-click the whole part · drag to orbit" }
        let extrude = Shortcuts.label(.tool(.extrude)) ?? "E"
        if sketchWaitingForSolid != nil {
            return onlyShapeWaitingForSolid.isEmpty
                ? "Next: click inside the shape you want, then Extrude (\(extrude)) to make it solid"
                : "Next: Extrude (\(extrude)) to make your sketch solid"
        }
        if bodies.isEmpty {
            let sketch = Shortcuts.label(.newSketch).map { " (\($0))" } ?? ""
            return "Start with Sketch\(sketch): draw a shape, then extrude it into a solid · or right-click for a ready-made Box"
        }
        return "Click a side or an edge · ⇧-click the whole part · ⌘-click to add · double-click an edge to pick the whole outline · drag to orbit"
    }

    /// The last step of the part, when it is a showing sketch with at least one closed shape and nothing made from it yet:
    /// the sketch the user just drew, waiting to become a solid.
    var sketchWaitingForSolid: FeatureID? {
        let built = document.features.prefix(document.rollback ?? document.features.count)
        guard let last = built.last, case .sketch = last.kind, !document.hidden.contains(last.id),
              let regions = result?.sketches[last.id]?.regions, !regions.isEmpty else { return nil }
        return last.id
    }

    /// The profiles of that sketch when one click would take all of it (a single shape, or a single text), so Extrude has
    /// nothing to ask. Empty when there is a choice to make.
    var onlyShapeWaitingForSolid: [PickID] {
        guard let sketch = sketchWaitingForSolid else { return [] }
        let all = allProfilePicks(of: sketch)
        guard let first = all.first else { return [] }
        return all.count == 1 || Set(profileGroup(of: first)) == Set(all) ? all : []
    }
}

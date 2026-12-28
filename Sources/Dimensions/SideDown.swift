// Print ▸ This Side Down: click the flat face that should lie on the bed. Print placement only: the design and its timeline stay as
// they are. The view, the check, the layers, the export and the strength test's layers all take the side from `pickedDown`.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd

extension DocumentModel {
    /// The direction, in the body as drawn, that the user put on the bed. Nil when none was picked, or that face is gone or no longer
    /// flat: the body is then put down on its best side again.
    /// A pocket for a nut keeps the body the way up it was made for, as the nut is dropped in from above, unless a side was picked.
    func pickedDown(of body: BodyResult) -> SIMD3<Double>? { userDown(of: body) ?? nutDown(of: body.id) }

    /// Only the side the user picked.
    func userDown(of body: BodyResult) -> SIMD3<Double>? {
        guard let face = document.printDown[body.id] else { return nil }
        if let lean = PrintLean.direction(face) { return lean }
        guard let frame = try? body.body.faceFrame(face) else { return nil }
        return simd_normalize(frame.normal)
    }

    /// Whether any body has a pocket for a nut.
    private var hasNutPocket: Bool {
        document.activeFeatures.contains { if case .printShape(let s) = $0.kind { s.style == .nutPocket && !$0.suppressed } else { false } }
    }

    private func nutDown(of body: FeatureID) -> SIMD3<Double>? {
        guard hasNutPocket, let result else { return nil }
        return Regenerator.nutPauses(in: document, result).first { $0.body == body }.map { -$0.up }
    }

    /// Which of these bodies print together as they stand, because a hinge joins them.
    func printGroups(_ bodies: [BodyResult]) -> [[Int]]? {
        #if os(macOS)
        if document.printChoices.inlays?.isEmpty == false { return printGroups(of: bodies.map(\.id)) }
        #endif
        return result.flatMap { $0.hinges.isEmpty ? nil : $0.printGroups(of: bodies.map(\.id)) }
    }

    /// Which way the layers of each body with a picked side are stacked, for the strength test.
    var pickedLayersUp: [FeatureID: SIMD3<Double>] {
        guard !document.printDown.isEmpty || hasNutPocket else { return [:] }
        return Dictionary(bodies.compactMap { b in pickedDown(of: b).map { (b.id, -$0) } }, uniquingKeysWith: { a, _ in a })
    }

    static let sideDownPrompt = "Click the flat face that should lie on the bed"
    /// What the hint line says while a side is being picked: the question, or why the last click didn't answer it.
    var sideDownPrompt: String { sideDownNote ?? (pickingGoodFace ? "Click the face that has to look good" : Self.sideDownPrompt) }

    func toggleSideDownPick() {
        if pickingSideDown { return endSideDownPick() }
        if pendingTool != nil { cancelTool() }
        endFitSpotPick()
        let chosen = selection.count == 1 ? selection.first : nil
        beginSidePick()
        // The face was selected first (a double-click): nothing left to ask. A whole part still has to say which side.
        if let chosen, chosen.isFace, !chosen.isWholeBody { pickSideDown(chosen) }
    }

    private func beginSidePick() {
        selection = []
        sideDownNote = nil
        pickingSideDown = true
        overlayRevision += 1
    }

    func endSideDownPick() {
        guard pickingSideDown else { return }
        pickingSideDown = false
        pickingGoodFace = false
        sideDownNote = nil
        overlayRevision += 1
    }

    /// A click while a side is being picked. Anything but a flat face keeps asking.
    func pickSideDown(_ pick: PickID?) {
        guard let pick else { return }
        if pickingGoodFace {
            guard let ref = faceRef(pick) else { return }
            endSideDownPick()
            mutate("Face That Has to Look Good") { $0.printGoodFaces[ref.body] = ref.face }
            showSideCompare = true
            return
        }
        guard let ref = faceRef(pick), let body = result?.body(ref.body), (try? body.faceFrame(ref.face)) != nil else {
            sideDownNote = "That isn't a flat face, so it can't lie on the bed. Click a flat one"
            return
        }
        endSideDownPick()
        putDown(ref.face, of: ref.body)
    }

    /// Puts a flat face of a body on the bed, or leans it (`PrintLean.text`). On an edge it only stands with supports and a brim, so those are
    /// turned on in the same step.
    func putDown(_ face: String, of body: FeatureID) {
        // Parts on one hinge turn over together, so the side picked last is the one that counts.
        let ids = bodies.map(\.id)
        #if os(macOS)
        let groups = printGroups(of: ids)
        #else
        let groups = result?.printGroups(of: ids) ?? []
        #endif
        let mates = groups.first { $0.contains { ids[$0] == body } }?.map { ids[$0] } ?? []
        let leans = PrintLean.direction(face) != nil
        mutate(leans ? "Lean on Edge" : "This Side Down") { doc in
            for id in mates { doc.printDown[id] = nil }
            doc.printDown[body] = face
            if leans { doc.printChoices.supports = true; doc.printChoices.brim = .outside }
        }
        sideDownChanged(of: Set(mates + [body]))
    }

    /// The next click says which face has to look good.
    func pickGoodFace() {
        endSideDownPick()
        if pendingTool != nil { cancelTool() }
        endFitSpotPick()
        beginSidePick()
        pickingGoodFace = true
    }

    func forgetGoodFace(of body: FeatureID) { mutate("Forget the Good Face") { $0.printGoodFaces[body] = nil } }

    /// The shown bodies lying on a side the user picked.
    var pickedSides: [FeatureID] { ownBodies.filter { !isHidden($0.id) && userDown(of: $0) != nil }.map(\.id) }

    /// Back to each shown body's best side.
    func clearPickedSides() {
        let ids = Set(ownBodies.filter { !isHidden($0.id) }.map(\.id)).intersection(document.printDown.keys)
        guard !ids.isEmpty else { return }
        mutate("Automatic Side Down") { doc in for id in ids { doc.printDown[id] = nil } }
        sideDownChanged(of: ids)
    }

    private func sideDownChanged(of bodies: Set<FeatureID>) {
        #if os(macOS)
        printLayoutChanged()
        // Stood on its end a part can reach out of view.
        guard workspace == .print, let scene = printScene, let whole = fitBounds else { return }
        let boxes = scene.ids.indices.filter { bodies.contains(scene.ids[$0]) }.compactMap { scene.box($0) }
        guard let first = boxes.first else { return }
        let b = boxes.dropFirst().reduce(first) { (simd_min($0.min, $1.min), simd_max($0.max, $1.max)) }
        send(.reveal(min: SIMD3<Float>(b.min), max: SIMD3<Float>(b.max), whole: whole, all: true))
        #endif
    }
}

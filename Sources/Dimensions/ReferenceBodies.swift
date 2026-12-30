// Bodies that stand for real things (the pencil in its stand): which are, counting the pieces and copies made of them, and
// which way up a body is written into a file against how it is tested.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation

extension CADDocument {
    /// The body stands for a real thing: marked so itself, or a piece of one that is (the nearest mark counts, so one piece
    /// can be part of the print), or a mirrored or patterned copy of nothing but such bodies.
    func isReference(_ id: FeatureID) -> Bool {
        if isBoltPart(id) { return true }  // bought: there is no making it part of the print
        guard !referenceBodies.isEmpty else { return false }
        var at = id
        while true {
            if printedPieces.contains(at) { return false }
            if referenceBodies.contains(at) { return true }
            // "pencil~split~1~cut~2" is a piece of "pencil~split~1" (see `Regenerator.splitPieceID`).
            let parts = at.split(separator: "~", omittingEmptySubsequences: false)
            guard parts.count > 2 else { break }
            at = parts.dropLast(2).joined(separator: "~")
        }
        guard let sources = copied(by: at) else { return false }
        return !sources.isEmpty && sources.allSatisfy(isReference)
    }

    /// Marks bodies as references, or as part of the print again. `bodies`: every body there is now: the other pieces of the
    /// same body stay what they are (the first piece of a split keeps the whole body's id).
    mutating func setReference(_ ids: [FeatureID], _ on: Bool, among bodies: [FeatureID]) {
        let family = Set(ids.map(Regenerator.rootBody))
        let others = bodies.filter { !ids.contains($0) && family.contains(Regenerator.rootBody($0)) }.sorted { $0.count < $1.count }
            .map { ($0, isReference($0)) }  // the shorter id first: a piece takes after the one it was cut from
        for id in ids { mark(id, on) }
        for (id, wanted) in others where isReference(id) != wanted { mark(id, wanted) }
    }

    private mutating func mark(_ id: FeatureID, _ reference: Bool) {
        guard !isBoltPart(id) else { return }
        printedPieces.remove(id)
        if reference { referenceBodies.insert(id); return }
        referenceBodies.remove(id)
        if isReference(id) { printedPieces.insert(id) }
    }
}

extension DocumentModel {
    /// Bodies a mould is made for that are counted as a print as well.
    var castAndPrinted: [BodyResult] {
        let cast = Set(document.molds.map(\.body))
        return cast.isEmpty ? [] : printBodies.filter { cast.contains($0.id) }
    }

    /// Said when bodies go into a file standing as modelled, though they print better another way up (which is how the strength
    /// test, if there is one, takes them to be printed); nil when they stand that way already.
    func standsAnotherWay(_ bodies: [BodyResult], format: ExportFormat) -> String? {
        guard format != .step else { return nil }
        let bed = Preferences.printerVolume
        let turned = bodies.filter { (pickedDown(of: $0).map { -$0 } ?? StressRun.layersUp(of: $0.body, bed: bed)).z < 0.5 }.map(\.name)
        guard !turned.isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: turned), it = turned.count == 1 ? "it" : "them"
        let why = document.stressTests.isEmpty ? "\(names) \(turned.count == 1 ? "prints" : "print") better lying on another side"
            : "The strength test takes \(names) to be printed lying on another side, so its numbers only hold that way up"
        return "Written standing as modelled. \(why): turn \(it) in the slicer, or choose “Laid out for printing” in File ▸ Export…"
    }
}

// Which bodies are bought steel parts (bolts, bearings, rods, weights): a strength test takes them in as steel, they aren't printed.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation

extension CADDocument {
    /// Words that name a bought steel part.
    private static let steelWords: Set = ["bolt", "nut", "screw", "washer", "bearing", "608", "steel", "shaft", "axle", "rod", "pin", "dowel", "weight", "ballast"]

    /// Something bought that carries load: a part of an Add Bolt, or a body for reference only whose name says so ("608 bearing"). Any other
    /// reference body (the pencil in its stand) carries nothing.
    func isHardware(_ id: FeatureID, named name: String) -> Bool {
        if isBoltPart(id) { return true }
        guard isReference(id) else { return false }
        // "SteelRod2" is "steel", "rod" and "2".
        var words: [String] = [], word = ""
        for c in name {
            if !c.isLetter && !c.isNumber || c.isUppercase && !(word.last?.isUppercase ?? true) || c.isNumber != (word.last?.isNumber ?? c.isNumber) {
                words.append(word); word = ""
            }
            if c.isLetter || c.isNumber { word.append(c) }
        }
        words.append(word)
        return words.contains { w in
            let w = w.lowercased()
            return Self.steelWords.contains(w) || Self.steelWords.contains(String(w.dropLast(w.hasSuffix("s") ? 1 : 0)))
        }
    }
}

extension DocumentModel {
    /// The bodies a strength test may take in: those shown, and of the ones for reference only what is steel; any the test names itself.
    func testable(naming named: Set<FeatureID>) -> [BodyResult] {
        bodies.filter { named.contains($0.id) || !isHidden($0.id) && (!isReference($0.id) || document.isHardware($0.id, named: $0.name)) }
    }
}

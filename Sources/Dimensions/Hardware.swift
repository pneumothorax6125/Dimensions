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
        isBoltPart(id) || isReference(id) && Self.says(name, one: Self.steelWords)
    }

    /// A bought bearing, by its name: a shaft turns in it.
    func isBearing(_ id: FeatureID, named name: String) -> Bool { !isBoltPart(id) && isReference(id) && Self.says(name, one: ["bearing", "608"]) }

    /// Whether one of `words` is in a name, alone or with an s: "SteelRod2" is "steel", "rod" and "2".
    private static func says(_ name: String, one words: Set<String>) -> Bool {
        var found: [String] = [], word = ""
        for c in name {
            if !c.isLetter && !c.isNumber || c.isUppercase && !(word.last?.isUppercase ?? true) || c.isNumber != (word.last?.isNumber ?? c.isNumber) {
                found.append(word); word = ""
            }
            if c.isLetter || c.isNumber { word.append(c) }
        }
        found.append(word)
        return found.contains { w in
            let w = w.lowercased()
            return words.contains(w) || words.contains(String(w.dropLast(w.hasSuffix("s") ? 1 : 0)))
        }
    }
}

extension DocumentModel {
    /// The bodies a strength test may take in: those shown, and of the ones for reference only what is steel; any the test names itself.
    func testable(naming named: Set<FeatureID>) -> [BodyResult] {
        bodies.filter { named.contains($0.id) || !isHidden($0.id) && (!isReference($0.id) || document.isHardware($0.id, named: $0.name)) }
    }
}

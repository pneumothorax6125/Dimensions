// The fit test print: a small plate with five holes, each the peg's size plus twice a clearance (0.1 to 0.4 mm on each side), and
// a peg to try in them. Printed once, the hole the peg slides into snugly tells which clearance this printer needs; that number is
// then set as the fit clearance in Settings ▸ Printing. Under each hole are as many small dots as its place in the row (one dot for
// the tightest), since a printed plate has no labels.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

extension CADDocument {
    /// The clearances on each side, tightest first.
    public static let fitTestClearances: [Double] = [0.1, 0.15, 0.2, 0.3, 0.4]

    public static func fitTest() -> CADDocument {
        var doc = CADDocument()
        doc.parameters = [
            Parameter("PegDiameter", "10 mm", comment: "The peg, and the holes before their clearance"),
            Parameter("PlateThickness", "4 mm", comment: "How thick the plate with the holes is"),
            Parameter("HoleSpacing", "16 mm", comment: "From one hole's centre to the next"),
            Parameter("PlateDepth", "30 mm", comment: "The plate from front to back"),
            Parameter("PegHeight", "15 mm", comment: "How tall the peg stands"),
        ]
        let count = fitTestClearances.count
        func g(_ v: Double) -> String { String(format: "%g", v) }
        var features = [Feature(id: "plate", name: "Plate", .primitive(PrimitiveFeature(
            kind: .box, plane: .xy, width: "\(count) * HoleSpacing + 8 mm", length: "PlateDepth", height: "PlateThickness")))]
        for (i, c) in fitTestClearances.enumerated() {
            let u = "(\(i) - \(g(Double(count - 1) / 2))) * HoleSpacing"
            features.append(Feature(id: "hole\(i + 1)", name: "Hole \(g(c)) mm", .primitive(PrimitiveFeature(
                kind: .cylinder, plane: .xy, u: u, v: "2 mm", height: "PlateThickness + 1 mm", diameter: "PegDiameter + 2 * \(g(c)) mm",
                operation: .cut, target: "plate"))))
            // Dots in a row under the hole: one for the first hole, two for the second…
            for d in 0...i {
                let offset = Double(d) - Double(i) / 2
                features.append(Feature(id: "dot\(i + 1)_\(d + 1)", name: "Mark \(i + 1)", .primitive(PrimitiveFeature(
                    kind: .cylinder, plane: .xy, u: "\(u) + \(g(offset * 3)) mm", v: "-PlateDepth / 2 + 4 mm", height: "PlateThickness + 1 mm",
                    diameter: "2 mm", operation: .cut, target: "plate"))))
            }
        }
        features.append(Feature(id: "peg", name: "Peg", .primitive(PrimitiveFeature(
            kind: .cylinder, plane: .xy, v: "PlateDepth / 2 + PegDiameter", height: "PegHeight", diameter: "PegDiameter"))))
        doc.features = features
        doc.bodyNames = ["plate": "Fit test plate", "peg": "Peg"]
        return doc
    }
}

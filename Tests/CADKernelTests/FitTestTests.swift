// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

/// The fit test print: a plate with a hole for each clearance, a peg to try in them, and dots that tell the holes apart.
@Suite struct FitTestTests {
    @Test func theFitTestBuildsAPlateAndAPegThatFitThePrinter() throws {
        let doc = CADDocument.fitTest()
        let result = Regenerator.regenerate(doc)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(result.bodies.count == 2, "the plate and the peg")
        for b in result.bodies {
            let box = try #require(b.body.measure(.body).bounds)
            let size = box.max - box.min
            #expect(size.x <= 180 && size.y <= 180 && size.z <= 180, "fits an A1 mini: \(size)")
        }
        // Five holes and 1 + 2 + 3 + 4 + 5 dots go through the plate: each takes its cylinder out of the solid.
        let plate = try #require(result.bodies.first { $0.id == "plate" }).body
        let thickness = 4.0, width = 5 * 16.0 + 8, depth = 30.0
        let holes = CADDocument.fitTestClearances.reduce(0.0) { $0 + Double.pi * pow((10 + 2 * $1) / 2, 2) }
        let dots = 15 * Double.pi * pow(1.0, 2)
        let expected = (width * depth - holes - dots) * thickness
        #expect(abs(plate.volume - expected) < 1, "\(plate.volume) vs \(expected)")
    }

    @Test func eachHoleIsThePegPlusTwiceItsClearance() {
        let doc = CADDocument.fitTest()
        #expect(doc.parameters.map(\.name).contains("PegDiameter"))
        let holes = doc.features.compactMap { f -> String? in
            if case .primitive(let p) = f.kind, f.id.hasPrefix("hole") { return p.diameter }
            return nil
        }
        #expect(holes == CADDocument.fitTestClearances.map { "PegDiameter + 2 * \(String(format: "%g", $0)) mm" })
    }
}

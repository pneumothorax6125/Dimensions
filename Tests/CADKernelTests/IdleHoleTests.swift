// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

/// A hole that no longer lands on the part takes nothing away, and the rebuild says which one that is.
@Suite struct IdleHoleTests {
    /// A plate `width` wide round the origin, with a Ø4 hole 15 mm from its middle.
    private func plate(width: String, twice: Bool = false) -> RegenResult {
        var hole = HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "15 mm", v: "0 mm", diameter: "4 mm", depth: nil)
        hole.fromPart = true
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Plate", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: width, length: "20 mm", height: "5 mm"))),
                      Feature(id: "h", name: "Hole1", .hole(hole))]
        if twice { d.features.append(Feature(id: "h2", name: "Hole2", .hole(hole))) }
        return Regenerator.regenerate(d)
    }

    @Test func aHoleBesideThePartIsIdle() throws {
        let r = plate(width: "10 mm")
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(abs(try #require(r.body("b")).volume - 1000) < 1e-6)
        #expect(r.idleCuts == ["h"])
    }

    @Test func aHoleInThePartIsNot() throws {
        let r = plate(width: "40 mm")
        #expect(abs(try #require(r.body("b")).volume - (4000 - 20 * .pi)) < 1e-3)
        #expect(r.idleCuts.isEmpty)
    }

    /// Half over the side it still takes something away.
    @Test func aHoleOverTheSideIsNot() {
        #expect(plate(width: "30 mm").idleCuts.isEmpty)
    }

    @Test func aHoleWhereThereIsOneAlreadyIsIdle() {
        #expect(plate(width: "40 mm", twice: true).idleCuts == ["h2"])
    }
}

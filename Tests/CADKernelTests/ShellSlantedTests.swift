// Walls on bodies whose sides lean: a cone, and an oval that goes over into a circle (a cup, a vase, a watering can).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd
import Testing
@testable import CADKernel

@Suite struct ShellSlantedTests {
    typealias T = NewFeatureTests

    /// An oval 160 × `across` at the floor lofted straight to a circle of 90, `tall` up, its top open.
    static func can(across: Double, wall: String? = "2.4 mm", inside: Bool, tall: Double = 150) -> CADDocument {
        var d = CADDocument(), low = "K"
        d.features = [
            T.sketch("low") { s in
                if across == 160 {
                    s.addCircle(center: s.addPoint(0, 0), radius: 80, id: "K")
                } else {
                    low = s.addEllipse(center: SketchSnap(.zero), major: SketchSnap(SIMD2(80, 0)), minor: SketchSnap(SIMD2(0, across / 2)))?.curve ?? low
                }
            },
            Feature(id: "up", name: "up", .plane(PlaneFeature(base: .xy, offset: "\(tall) mm"))),
            T.sketch("high", on: .plane("up")) { s in
                let c = s.addPoint(0, 0)
                s.constrain(.fix(c, x: 0, y: 0))
                s.addCircle(center: c, radius: 45, id: "L")
            },
            Feature(id: "lf", name: "lf", .loft(LoftFeature(sections: [
                LoftSection(sketch: "low", profile: ProfileRef(curves: [low])),
                LoftSection(sketch: "high", profile: ProfileRef(curves: ["L"])),
            ], ruled: true))),
        ]
        if let wall {
            d.features.append(Feature(id: "sh", name: "Shell1", .shell(ShellFeature(
                body: "lf", faces: [FaceRef(body: "lf", face: "lf.end")], thickness: wall, inside: inside))))
        }
        return d
    }

    @Test(arguments: [160.0, 110.0], [false, true]) func aLeaningSideTakesAWall(across: Double, inside: Bool) throws {
        let r = Regenerator.regenerate(Self.can(across: across, inside: inside))
        #expect(r.errors.isEmpty, "\(r.errors)")
        let body = try #require(r.body("lf"))
        #expect(body.isValid)
        let solid = try #require(Regenerator.regenerate(Self.can(across: across, wall: nil, inside: inside)).body("lf"))
        let kept = try solid.faceNames.filter { $0 != "lf.end" }.reduce(0.0) { $0 + (try solid.measure(.face($1)).size) }
        let share = body.volume / (2.4 * kept)
        #expect(share > 0.94 && share < 1.06, "\(share) of a wall 2.4 mm thick everywhere")
    }
}

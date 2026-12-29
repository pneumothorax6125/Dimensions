// Test ▸ Motion for things that turn: the whole angle is looked at, and said in degrees.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct TurningMotionTests {
    private let middle = ["0 mm", "0 mm", "0 mm"]

    /// A 40 × 4 arm that Turn swings round the origin, and a post that it meets just before 90°.
    private func arm(post: String = "30 mm") -> CADDocument {
        var d = CADDocument()
        d.parameters = [Parameter("Turn", "0 deg", unit: .angle)]
        d.features = [
            Feature(id: "arm", name: "Arm", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "20 mm", width: "40 mm", length: "4 mm", height: "5 mm"))),
            Feature(id: "post", name: "Post", .primitive(PrimitiveFeature(kind: .box, plane: .xy, v: post, width: "4 mm", length: "4 mm", height: "5 mm"))),
            Feature(id: "swing", name: "Swing", .move(MoveFeature(bodies: ["arm"], rz: "Turn", rotating: true, pivot: middle)))]
        d.bodyNames = ["arm": "Arm", "post": "Post"]
        return d
    }

    @Test func theWholeAngleIsLookedAt() throws {
        let o = try MotionCheck.run(arm(), parameter: "Turn", from: "0", to: "90 deg", steps: 9, pairs: [])
        #expect(o.clashes, "the arm swings into the post")
        #expect(MotionCheck.headline(o).contains("Arm hits Post after 9") || MotionCheck.headline(o).contains("Arm hits Post after 8"), "\(MotionCheck.headline(o))")
        let clear = try MotionCheck.run(arm(), parameter: "Turn", from: "0", to: "70", steps: 7, pairs: [])
        #expect(MotionCheck.verdict(clear) == "Arm moves 70° without hitting anything")
    }

    /// From −20°, "after 110°" reads as the position, which it is not.
    @Test func aRangeThatStartsElsewhereSaysWhereItIs() throws {
        let hit = try MotionCheck.run(arm(), parameter: "Turn", from: "-20", to: "100", steps: 12, pairs: [])
        #expect(MotionCheck.headline(hit).hasPrefix("Arm hits Post at "), "\(MotionCheck.headline(hit))")
        #expect(!MotionCheck.verdict(hit).contains("after"), "\(MotionCheck.verdict(hit))")
        let clear = try MotionCheck.run(arm(), parameter: "Turn", from: "-20", to: "60", steps: 8, pairs: [])
        #expect(MotionCheck.verdict(clear) == "Arm moves from -20° to 60° without hitting anything")
    }

    @Test func aWholeTurnAStepStillCountsAsMoving() throws {
        let o = try MotionCheck.run(arm(post: "80 mm"), parameter: "Turn", from: "0", to: "720", steps: 2, pairs: [])
        #expect(o.moved == ["arm"])
    }

    /// A bought bearing sits tight on the shaft that turns in it; a printed ring there would stick.
    @Test func aBoughtPartThatTurnsMayFitTightly() throws {
        func cylinder(_ id: String, _ diameter: String, _ height: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: height, diameter: diameter)))
        }
        var d = CADDocument()
        d.parameters = [Parameter("Turn", "0 deg", unit: .angle)]
        d.features = [cylinder("ring", "22 mm", "7 mm"), cylinder("bore", "8.1 mm", "7 mm"),
                      Feature(id: "cut", name: "Cut", .combine(CombineFeature(target: "ring", tools: ["bore"], operation: .cut))),
                      cylinder("shaft", "8 mm", "30 mm"),
                      Feature(id: "key", name: "Key", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "4 mm", width: "4 mm", length: "3 mm", height: "30 mm"))),
                      Feature(id: "lift", name: "Lift", .move(MoveFeature(bodies: ["key"], dz: "10 mm"))),
                      Feature(id: "one", name: "One", .combine(CombineFeature(target: "shaft", tools: ["key"], operation: .join))),
                      Feature(id: "spin", name: "Spin", .move(MoveFeature(bodies: ["shaft"], rz: "Turn", rotating: true, pivot: middle)))]
        let printed = try MotionCheck.run(d, parameter: "Turn", from: "0", to: "90", steps: 3, pairs: [])
        #expect(printed.steps.allSatisfy { $0.problems.isEmpty && $0.clashes.isEmpty }, "\(MotionCheck.verdict(printed))")
        #expect(!printed.tight.isEmpty)
        d.referenceBodies = ["ring"]
        #expect(try MotionCheck.run(d, parameter: "Turn", from: "0", to: "90", steps: 3, pairs: []).tight.isEmpty)
    }

    /// A thin overlap that curls round (a thread biting) is as deep as it is thick, not as the whole curl is wide.
    @Test func aCurledOverlapIsAsDeepAsItIsThick() throws {
        func cylinder(_ id: String, _ diameter: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "15 mm", diameter: diameter)))
        }
        var d = CADDocument()
        d.features = [cylinder("ring", "40 mm"), cylinder("bore", "29 mm"),
                      Feature(id: "cut", name: "Cut", .combine(CombineFeature(target: "ring", tools: ["bore"], operation: .cut))), cylinder("pin", "30 mm")]
        let r = Regenerator.regenerate(d)
        let ring = try #require(r.body("ring")), pin = try #require(r.body("pin"))
        let found = try MotionCheck.overlap(ring, pin)
        let hit = try #require(found)
        #expect(hit.depth > 0.3 && hit.depth < 0.7, "half a millimetre a side, not \(hit.depth)")
    }
}

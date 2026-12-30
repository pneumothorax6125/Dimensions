// A rounded inner corner is never judged worse than the sharp one it replaced, and rounded notches break where printed PLA bars really did:
// Ahmed and Susmel 2018, doi:10.1111/ffe.12746, tables 3 to 6 (see `NotchedBarTests`). They judge every notch as far below its surface,
// however round it is, and their bars with 1 and 3 mm rounds held about as much as those with sharp notches.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import CKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct RoundedCornerTests {
    typealias Help = StressRunTests

    /// A U-shaped notch: `round` is the radius at its bottom, and half its width.
    struct Bar: CustomStringConvertible, Sendable {
        var round: Double, deep: Double, wide: Double, thick: Double
        var bent: Bool, load: Double
        var description: String { "\(bent ? "bent" : "pulled"), \(round) mm round notch" }
    }

    static let bars = [
        Bar(round: 1, deep: 4.81, wide: 24.92, thick: 4.18, bent: false, load: 3261),
        Bar(round: 3, deep: 4.97, wide: 25.1, thick: 4.29, bent: false, load: 3144),
        Bar(round: 1, deep: 9.95, wide: 24.95, thick: 4.3, bent: true, load: 928),
        Bar(round: 3, deep: 9.84, wide: 24.91, thick: 4.21, bent: true, load: 985),
    ]

    /// At the load it broke at a bar's margin should be 1, as for the sharp ones: more would be calling a broken bar whole.
    @Test(arguments: bars) func aRoundNotchBreaksWhereItReallyDid(_ bar: Bar) throws {
        let length = 90.0, at = bar.bent ? length - 25 : length / 2, half = bar.wide / 2
        var body = try Help.block("bar", SIMD3(length, bar.wide, bar.thick), at: SIMD3(length / 2, 0, 0)).body
        for side in bar.bent ? [1.0] : [1, -1] {
            let middle = side * (half - bar.deep + bar.round)
            let slot = try Help.block("slot", SIMD3(2 * bar.round, bar.deep, bar.thick + 2), at: SIMD3(at, middle + side * bar.deep / 2, -1)).body
            let hole = try JointStrengthTests.rod("round", 2 * bar.round, from: SIMD3(at, middle, -1), along: SIMD3(0, 0, 1), bar.thick + 2)
            body = try body.boolean(slot, SK_CUT).boolean(hole, SK_CUT)
        }
        let made = BodyResult(id: "bar", name: "Bar", body: body)
        let load = bar.load * PrintMaterial.forFilament(line: nil)!.strength / NotchedBarTests.plain
        let push = StressPush(faces: [try Help.face(made) { $0.x > length - 1e-4 }], amount: bar.bent ? load / 2 : load, unit: .newtons,
                              direction: bar.bent ? .minusY : .plusX)
        let o = try StressRun.run(StressSetup(body: "bar", held: [try Help.face(made) { $0.x < 1e-4 }], pushes: [push]), bodies: [(made, nil)],
                                  layersUp: ["bar": SIMD3(0, 0, 1)])
        print("VERIFY \(bar): margin \(o.margin) at the load it broke at")
        #expect(o.margin < 1.05, "\(o.margin)")
        // Bent bars really hold twice what is read, sharp ones too (0.50 and 0.55): plastic takes more in bending than in a pull.
        #expect(o.margin > (bar.bent ? 0.44 : 0.75), "\(o.margin)")
    }

    /// An arm as wide as the plate it stands out of, its root sharp or rounded above and below.
    static func arm(round: Double, thick: Double, line: String) throws -> StressOutcome {
        let plate = try Help.block("plate", SIMD3(8, 10, 60), at: SIMD3(4, 0, 0)).body
        let arm = try Help.block("arm", SIMD3(5 * thick, 10, thick), at: SIMD3(8 + 2.5 * thick, 0, 30 - thick / 2)).body
        var body = try plate.boolean(arm, SK_FUSE)
        if round > 0 {
            let root = try body.edgeNames.filter {
                let e = try body.edgeSamples($0, count: 3).map(\.point)
                return e.allSatisfy { abs($0.x - 8) < 1e-6 && abs(abs($0.z - 30) - thick / 2) < 1e-6 }
            }
            #expect(root.count == 2)
            body = try body.fillet(edges: root, radius: round, featureID: "round")
        }
        let made = BodyResult(id: "a", name: "A", body: body), end = 8 + 5 * thick
        let setup = StressSetup(body: "a", held: [try Help.face(made) { $0.x < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(made) { $0.x > end - 1e-4 }], amount: 20, unit: .newtons, direction: .down)])
        return try StressRun.run(setup, bodies: [(made, line)], layersUp: ["a": SIMD3(0, 1, 0)])
    }

    /// Half a ring, 6 mm round inside and 6 mm thick, its ends pulled apart by 100 N: a bent hook is no corner, and its peak must be told. By the
    /// curved-beam formula, inside at its middle: M = 100 · 9, rn = 6 / ln 2 = 8.656, e = 0.344, so M (rn - 6) / (A e 6) + 100 / A = 21 MPa.
    @Test func aBentHookIsReadOnItsSurface() throws {
        let ring = try JointStrengthTests.rod("ring", 24, from: SIMD3(0, -5, 0), along: SIMD3(0, 1, 0), 10)
            .boolean(JointStrengthTests.rod("in", 12, from: SIMD3(0, -6, 0), along: SIMD3(0, 1, 0), 12), SK_CUT)
            .boolean(Help.block("low", SIMD3(30, 12, 15), at: SIMD3(0, 0, -15)).body, SK_CUT)
        let made = BodyResult(id: "a", name: "A", body: ring)
        let setup = StressSetup(body: "a", held: [try Help.face(made) { $0.z < 1e-4 && $0.x < 0 }],
                                pushes: [StressPush(faces: [try Help.face(made) { $0.z < 1e-4 && $0.x > 0 }], amount: 100, unit: .newtons, direction: .plusX)])
        let o = try StressRun.run(setup, bodies: [(made, "PLA Basic")], layersUp: ["a": SIMD3(0, 1, 0)])
        let read = o.parts[0].material.strength / o.margin
        print("VERIFY bent hook: \(read) MPa, by hand 21")
        #expect(read > 0.93 * 21 && read < 1.15 * 21, "\(read)")
    }

    @Test(arguments: ["PLA Basic", "PETG Basic"], [2.0, 4, 8]) func aRoundingNeverMakesItWorse(_ line: String, _ thick: Double) throws {
        let sharp = try Self.arm(round: 0, thick: thick, line: line).margin
        var all: [Double] = []
        for r in [0.3, 0.6, 1, 1.6, 3, 5] { all.append(try Self.arm(round: r, thick: thick, line: line).margin) }
        print("VERIFY \(line), arm \(thick) thick: sharp \(sharp), rounded 0.3 to 5 mm \(all)")
        // (Within what two meshes of one part differ by.)
        #expect(all.allSatisfy { $0 > 0.97 * sharp }, "\(sharp) \(all)")
    }
}

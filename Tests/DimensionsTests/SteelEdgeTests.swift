// Bought steel in a strength test: a sharp edge of a nut or washer that rests on plastic has no limit to its stress, and "broke" at a load it
// doesn't feel. Steel that really is overloaded must still be told. Every number is worked out by hand first.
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

@Suite struct SteelEdgeTests {
    typealias Help = StressRunTests
    static let up = SIMD3<Double>(0, 0, 1)
    typealias Bodies = [(body: BodyResult, filament: String?)]

    static func hexagon(_ id: String, acrossFlats: Double, from z: Double, _ height: Double) throws -> KBody {
        let s = try KSketch(frame: Frame(origin: SIMD3(0, 0, z), normal: up, xAxis: SIMD3(1, 0, 0)))
        let r = acrossFlats / 2 / cos(.pi / 6), p = (0..<6).map { SIMD2(r * cos(Double($0) * .pi / 3), r * sin(Double($0) * .pi / 3)) }
        for i in 0..<6 { try s.addLine("\(id)l\(i)", p[i], p[(i + 1) % 6]) }
        return try KBody.extrude([s.profile(try #require(try s.buildRegions().first).index)], direction: up, distance: height, featureID: id)
    }

    /// The stress the steel part is judged by, MPa.
    static func judged(_ o: StressOutcome, _ id: String) throws -> Double {
        let p = try #require(o.parts.first { $0.id == id })
        #expect(p.material == .steel)
        return p.material.strength / p.margin
    }

    /// An M8 nut in the hexagon of a lever, 0.15 mm of play a side, 20 N at 140 mm: 2,800 N·mm. By hand each corner presses with some 65 N on about
    /// 5 mm², 14 MPa, and the ring of the nut is sheared by 6. It read 244 MPa on a coarse mesh and 594 on a finer one, and "broke".
    @Test func aNutInASpannerIsNotBrokenByItsCorners() throws {
        let lever = BodyResult(id: "lever", name: "Lever", body: try Help.block("lever", SIMD3(155, 26, 10), at: SIMD3(62.5, 0, 0)).body
            .boolean(Self.hexagon("hole", acrossFlats: 13.3, from: -1, 12), SK_CUT))
        let nut = BodyResult(id: "nut", name: "M8 nut", body: try Self.hexagon("nut", acrossFlats: 13, from: 1.6, 6.8)
            .boolean(JointStrengthTests.rod("bore", 6.8, from: .zero, along: Self.up, 12), SK_CUT))
        var setup = StressSetup(body: "lever", held: [try Help.face(nut) { simd_length(SIMD2($0.x, $0.y)) < 3.41 }],
                                pushes: [StressPush(faces: [try Help.face(lever) { $0.x > 140 - 1e-4 }], amount: 20, unit: .newtons, direction: .plusY)])
        var read: [Double] = []
        for size in [MeshSizeChoice.coarse, .normal] {
            setup.size = size
            read.append(try Self.judged(try StressRun.run(setup, bodies: [(lever, nil), (nut, nil)], bought: ["nut"]), "nut"))
        }
        print("VERIFY nut in a spanner, coarse and normal: \(read) MPa")
        #expect(read.allSatisfy { $0 > 6 && $0 < 240 / 3 }, "three times from breaking at the least: \(read)")
    }

    /// A steel washer lying on plastic, pressed with 500 N all over: 500 / 113.1 mm² = 4.4 MPa, and about 20 where it dishes on the softer plastic,
    /// which carries more at the rim than in the middle. Right at the rim it reads more on every finer mesh, 480 MPa on the normal one.
    @Test func aWasherIsNotBrokenByItsRim() throws {
        let plate = try Help.block("plate", SIMD3(30, 30, 10), at: .zero)
        let washer = BodyResult(id: "washer", name: "Washer", body: try JointStrengthTests.rod("washer", 12, from: SIMD3(0, 0, 10), along: Self.up, 1.6))
        var setup = StressSetup(body: "plate", held: [try Help.face(plate) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(washer) { $0.z > 11.6 - 1e-4 }], amount: 500, unit: .newtons, direction: .down)])
        var read: [Double] = []
        for size in [MeshSizeChoice.coarse, .normal] {
            setup.size = size
            read.append(try Self.judged(try StressRun.run(setup, bodies: [(plate, nil), (washer, nil)], bought: ["washer"]), "washer"))
        }
        print("VERIFY washer on plastic, coarse and normal: \(read) MPa (hand 4.4, dished about 20)")
        #expect(read.allSatisfy { $0 > 15 && $0 < 240 / 3 }, "three times from breaking at the least: \(read)")
        #expect(read[1] < 1.3 * read[0], "a finer mesh says the same: \(read)")
    }

    /// A 3 mm steel pin that sticks 30 mm out of a printed block, 25 N on its end. By hand 750 N·mm at the block, 283 MPa: past the 240 steel has.
    /// It is worst right where the rim of the hole presses on it, so what is left out there must not hide it.
    @Test(arguments: [0.0, 0.1]) func aSteelPinBentTooFarStillBreaks(play: Double) throws {
        let block = BodyResult(id: "block", name: "Block", body: try Help.block("block", SIMD3(20, 20, 20), at: .zero).body
            .boolean(JointStrengthTests.rod("hole", 3 + 2 * play, from: SIMD3(0, -20, 10), along: SIMD3(0, 1, 0), 40), SK_CUT))
        let pin = BodyResult(id: "pin", name: "Steel pin", body: try JointStrengthTests.rod("pin", 3, from: SIMD3(0, -10, 10), along: SIMD3(0, 1, 0), 50))
        var setup = StressSetup(body: "pin", held: [try Help.face(block) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(pin) { $0.y > 40 - 1e-4 }], amount: 25, unit: .newtons, direction: .down)])
        if play > 0 { setup.held.append(try Help.face(pin) { $0.y < -10 + 1e-4 }) }  // so that it can't slide out
        var read: [Double] = []
        for size in [MeshSizeChoice.coarse, .normal] {
            setup.size = size
            read.append(try Self.judged(try StressRun.run(setup, bodies: [(block, nil), (pin, nil)], bought: ["pin"]), "pin"))
        }
        print("VERIFY pin out of a block, play \(play), coarse and normal: \(read) MPa (hand 283)")
        #expect(read[1] > 0.88 * 283 && read[1] < 1.2 * 283, "\(read)")
        #expect(read[1] > 240, "it breaks")
    }

    /// A steel strip 10 wide and 1 mm thick that sticks 20 mm out of a printed block, 25 N on its end: 500 N·mm, 6 × 500 / (10 × 1²) = 300 MPa.
    /// So thin that a zone as wide as for a thick part would take in all of it.
    @Test func aThinSteelStripBentTooFarStillBreaks() throws {
        let block = BodyResult(id: "block", name: "Block", body: try Help.block("block", SIMD3(20, 20, 20), at: .zero).body
            .boolean(Help.block("slot", SIMD3(10, 40, 1), at: SIMD3(0, 0, 9.5)).body, SK_CUT))
        let strip = BodyResult(id: "strip", name: "Steel strip", body: try Help.block("strip", SIMD3(10, 40, 1), at: SIMD3(0, 10, 9.5)).body)
        var setup = StressSetup(body: "strip", held: [try Help.face(block) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(strip) { $0.y > 30 - 1e-4 }], amount: 25, unit: .newtons, direction: .down)])
        var read: [Double] = []
        for size in [MeshSizeChoice.coarse, .normal] {
            setup.size = size
            read.append(try Self.judged(try StressRun.run(setup, bodies: [(block, nil), (strip, nil)], bought: ["strip"]), "strip"))
        }
        print("VERIFY strip out of a block, coarse and normal: \(read) MPa (hand 300)")
        #expect(read[1] > 0.88 * 300 && read[1] < 1.2 * 300, "\(read)")
        #expect(read[1] > 240, "it breaks")
    }
}

// Joining pieces to the wall of a loft. A duct from a rounded square to a circle came out empty, or without the piece, and every step said "ok".
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CKernel
import Foundation
import simd
import Testing
@testable import CADKernel

@Suite struct LoftJoinTests {
    static func frame(_ z: Double) -> Frame { Frame(origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)) }

    static func profile(_ sketch: KSketch, at p: SIMD2<Double>) throws -> KProfile {
        let region = try #require(try sketch.buildRegions().first { sketch.regionContains($0.index, p) })
        return try sketch.profile(region.index)
    }

    /// A square of 2 × `half` with round corners; a circle when they are all that is left.
    static func section(_ z: Double, half: Double, corner r: Double) throws -> KProfile {
        let s = try KSketch(frame: frame(z)), a = half - r
        if a < 1e-9 {
            try s.addCircle("o", center: .zero, radius: half)
        } else {
            try s.addLine("bottom", SIMD2(-a, -half), SIMD2(a, -half))
            try s.addLine("right", SIMD2(half, -a), SIMD2(half, a))
            try s.addLine("top", SIMD2(a, half), SIMD2(-a, half))
            try s.addLine("left", SIMD2(-half, a), SIMD2(-half, -a))
            for (k, c) in [SIMD2(a, a), SIMD2(-a, a), SIMD2(-a, -a), SIMD2(a, -a)].enumerated() {
                try s.addArc("c\(k)", center: c, radius: r, from: Double(k) * .pi / 2, to: Double(k + 1) * .pi / 2)
            }
        }
        return try profile(s, at: .zero)
    }

    /// The air in the duct, from a 110 mm square to a 100 mm circle in 80 mm, upright at both ends.
    static func duct() throws -> KBody {
        let sections = try [0, 0.25, 0.5, 0.75, 0.93, 1].map { t -> KProfile in
            let s = 3 * t * t - 2 * t * t * t
            return try section(5 + 80 * t, half: 55 - 5 * s, corner: 30 + 20 * s)
        }
        return try KBody.loft(sections, ruled: false, featureID: "duct")
    }

    /// The strip of rim beside the duct, 8 mm across the seam; it ends inside the wall.
    static func strip(_ side: Double) throws -> KBody {
        let s = try KSketch(frame: Frame(origin: SIMD3(0, 4, 0), normal: SIMD3(0, -1, 0), xAxis: SIMD3(1, 0, 0)))
        let p: [SIMD2<Double>] = [SIMD2(60, 5), SIMD2(64.4, 85), SIMD2(51.2, 85), SIMD2(51.98125, 65), SIMD2(53.7, 45), SIMD2(55.41875, 25), SIMD2(56.2, 5)]
        for i in p.indices { try s.addLine("r\(i)", p[i] * SIMD2(side, 1), p[(i + 1) % p.count] * SIMD2(side, 1)) }
        return try KBody.extrude([profile(s, at: SIMD2(side * 58, 45))], direction: SIMD3(0, -1, 0), distance: 8, featureID: side < 0 ? "left" : "right")
    }

    /// A wall whose faces barely meet: the squares end in a 16-sided shape, which nothing matches to them. Joining the strip to it
    /// used to give 65,259 mm³, less than the wall has on its own, without an error.
    static func roughWall() throws -> KBody {
        var sections = try [0, 0.25, 0.5, 0.75, 0.93].map { t -> KProfile in
            let s = 3 * t * t - 2 * t * t * t
            return try section(5 + 80 * t, half: 55 - 5 * s, corner: 30 + 20 * s)
        }
        let s = try KSketch(frame: frame(85)), n = 16
        func corner(_ i: Int) -> SIMD2<Double> {
            let a = 2 * .pi * (Double(i) + 0.5) / Double(n), r = 50 / cos(.pi / Double(n))
            return SIMD2(r * cos(a), r * sin(a))
        }
        for i in 0..<n { try s.addLine("p\(i)", corner(i), corner(i + 1)) }
        sections.append(try profile(s, at: .zero))
        return try KBody.loft(sections, ruled: false, featureID: "duct").shell(removing: ["duct.start", "duct.end"], thickness: 2.4, inside: false, featureID: "wall")
    }

    @Test(arguments: [SK_FUSE, SK_CUT, SK_COMMON]) func aShapeThatGetsLostIsAnErrorOrRight(op: SKBooleanOp) throws {
        let wall = try Self.roughWall(), strip = try Self.strip(-1)
        let result: KBody
        do { result = try wall.boolean(strip, op) } catch {
            #expect("\(error)".contains("got lost"), "\(error)")
            return
        }
        // About 770 mm³ of the strip lie in the wall (the same wall ending in 12 sides: 771).
        let right = op == SK_FUSE ? wall.volume + 5440 - 770 : op == SK_CUT ? wall.volume - 770 : 770
        #expect(abs(result.volume - right) < 30, "\(result.volume), not \(right)")
    }

    @Test func piecesThatOnlyTouchOrLieInsideStillWork() throws {
        func block(_ x: Double, _ size: Double, _ id: String) throws -> KBody {
            let s = try KSketch(frame: Self.frame(x)), h = size / 2
            let p = [SIMD2(-h, -h), SIMD2(h, -h), SIMD2(h, h), SIMD2(-h, h)]
            for i in 0..<4 { try s.addLine("e\(i)", p[i], p[(i + 1) % 4]) }
            return try KBody.extrude([Self.profile(s, at: .zero)], direction: SIMD3(0, 0, 1), distance: size, featureID: id)
        }
        let big = try block(0, 20, "a"), inside = try block(5, 6, "b"), on = try block(20, 10, "c"), away = try block(40, 10, "d"), same = try block(0, 20, "e")
        #expect(abs(try big.boolean(inside, SK_FUSE).volume - 8000) < 1e-6)
        #expect(abs(try inside.boolean(big, SK_FUSE).volume - 8000) < 1e-6)
        #expect(abs(try big.boolean(on, SK_FUSE).volume - 9000) < 1e-6)
        #expect(abs(try big.boolean(away, SK_FUSE).volume - 9000) < 1e-6)
        #expect(abs(try big.boolean(same, SK_FUSE).volume - 8000) < 1e-6)
        #expect(abs(try big.boolean(inside, SK_CUT).volume - (8000 - 216)) < 1e-6)
        // Moved and turned bodies keep their faces where they were drawn, with a move on top.
        let aside = try on.translated(SIMD3(3, 2, -4)), turned = try aside.rotated(about: .zero, axis: SIMD3(0, 0, 1), angle: 0.4)
        #expect(abs(try big.boolean(aside, SK_FUSE).volume - 8600) < 1e-6)
        #expect(abs(try big.boolean(turned, SK_FUSE).volume - 8600) < 1e-6)
        #expect(abs(try turned.boolean(big, SK_CUT).volume - 600) < 1e-6)
        #expect(try big.boolean(same, SK_CUT).isEmpty)
        #expect(try big.boolean(away, SK_COMMON).isEmpty)
    }

    @Test func aLoftToACircleHasOneFaceForEachSide() throws {
        let loft = try Self.duct()
        #expect(loft.faceNames.count == 10, "\(loft.faceNames)")
        #expect(loft.isValid)
        // By hand, from the sections' own areas: 769,760 mm³.
        #expect(abs(loft.volume - 769_760) < 200, "\(loft.volume)")
        for side in ["bottom", "right", "top", "left", "c0", "c1", "c2", "c3"] { #expect(loft.faceNames.contains("duct.side.\(side)"), "\(side)") }
    }

    @Test func stripsJoinTheWallOfALoftThatEndsInACircle() throws {
        let wall = try Self.duct().shell(removing: ["duct.start", "duct.end"], thickness: 2.4, inside: false, featureID: "wall")
        #expect(abs(wall.volume - 69_700) < 100, "\(wall.volume)")
        let left = try Self.strip(-1), right = try Self.strip(1)
        #expect(abs(left.volume - 5440) < 0.01)
        // A strip is 5440 mm³, of which about 769 lie in the wall.
        let one = try wall.boolean(left, SK_FUSE)
        #expect(abs(one.volume - (wall.volume + 5440 - 769)) < 10, "one strip: \(one.volume), the wall alone \(wall.volume)")
        let both = try one.boolean(right, SK_FUSE)
        #expect(abs(both.volume - (wall.volume + 2 * (5440 - 769))) < 20, "both: \(both.volume), the wall alone \(wall.volume)")
        #expect(both.isValid)
    }
}

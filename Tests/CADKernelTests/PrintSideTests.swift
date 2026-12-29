// The side a part is printed on by itself: found by designing real parts, which were stood on their thin edges, on their round ends and on
// gear teeth, and then warned about.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import Testing
import simd
@testable import CADKernel

@Suite struct PrintSideTests {
    private let bed = SIMD3<Double>(256, 256, 256)

    private func box(_ w: Double, _ l: Double, _ h: Double, at origin: SIMD3<Double> = .zero, id: String = "b") throws -> KBody {
        try KBody.primitive(.box(width: w, length: l, height: h), on: Frame(origin: origin, normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: id)
    }
    private func rod(_ r: Double, _ h: Double, at origin: SIMD3<Double> = .zero, axis: SIMD3<Double> = SIMD3(0, 0, 1), id: String) throws -> KBody {
        try KBody.primitive(.cylinder(diameter: 2 * r, height: h), on: Frame(origin: origin, normal: axis, xAxis: axis.x == 0 ? SIMD3(1, 0, 0) : SIMD3(0, 1, 0)), featureID: id)
    }

    /// A stand's deck with a lip underneath: on its edge nothing flat hangs, but it is 220 mm tall and 18 wide.
    @Test func aWideDeckLiesFlat() throws {
        let deck = try box(220, 180, 6).boolean(box(220, 6, 12, at: SIMD3(0, 87, -12), id: "lip"), SK_FUSE)
        #expect(abs(PrintLayout.bestDown(of: deck, bed: bed).z) == 1)
    }

    /// The same deck with hinge eyes on its top too: flat either way it lies on supports, which hold it up all over. It was stood on its
    /// 16 mm edge, 180 mm tall.
    @Test func aDeckThatLiesOnSupportsIsNotStoodOnEdge() throws {
        var deck = try box(220, 180, 6).boolean(box(220, 6, 12, at: SIMD3(0, 87, -12), id: "lip"), SK_FUSE)
        for (i, x) in [-95.0, 75].enumerated() {
            deck = try deck.boolean(rod(8, 20, at: SIMD3(x, -80, 10), axis: SIMD3(1, 0, 0), id: "eye\(i)"), SK_FUSE)
        }
        #expect(abs(PrintLayout.bestDown(of: deck, bed: bed).z) == 1)
    }

    /// A hinge pin with a head and a chamfered tip: lying down, only a line of its round side is on the bed.
    @Test func aPinStandsOnItsHead() throws {
        let pin = try rod(5, 44, id: "pin").boolean(rod(3, 47, id: "tip"), SK_FUSE)
        #expect(PrintLayout.bestDown(of: pin, bed: bed) == SIMD3(0, 0, -1))
    }

    /// A gearbox's lid: seats for screw heads above and a bearing's below, so flat either way a small ring hangs. It was stood on its edge for that.
    @Test func aLidWithSeatsOnBothSidesLiesFlat() throws {
        var lid = try box(150, 84, 8)
        for (i, x) in [-65.0, 65].enumerated() {
            lid = try lid.boolean(rod(1.7, 8, at: SIMD3(x, 0, 0), id: "h\(i)"), SK_CUT).boolean(rod(3.25, 3.5, at: SIMD3(x, 0, 4.5), id: "s\(i)"), SK_CUT)
        }
        lid = try lid.boolean(rod(4, 8, id: "shaft"), SK_CUT).boolean(rod(11.1, 5, id: "bearing"), SK_CUT)
        #expect(abs(PrintLayout.bestDown(of: lid, bed: bed).z) == 1)
    }

    /// A bolt with a socket in its head stands on its head; it was laid down, on a line of its round side.
    @Test func aBoltStandsOnItsHead() throws {
        let bolt = try rod(2.75, 3, id: "head").boolean(rod(1.5, 15, id: "shank"), SK_FUSE).boolean(box(2.5, 2.5, 1.5, id: "socket"), SK_CUT)
        #expect(PrintLayout.bestDown(of: bolt, bed: bed) == SIMD3(0, 0, -1))
    }

    /// Twenty teeth round a disc: whichever tooth it stood on, no flat face hung in the air.
    @Test func aGearLiesFlat() throws {
        var gear = try rod(20, 10, id: "disc")
        for k in 0..<20 {
            let tooth = try box(3, 3, 10, at: SIMD3(20.5, 0, 0), id: "t\(k)").rotated(about: .zero, axis: SIMD3(0, 0, 1), angle: Double(k) * .pi / 10)
            gear = try gear.boolean(tooth, SK_FUSE)
        }
        #expect(abs(PrintLayout.bestDown(of: gear, bed: bed).z) == 1)
    }

    /// An arm with round ends, drawn at the slant it has in the lamp: it lies on its flat side, not on an end.
    @Test func anArmDrawnAtASlantLiesOnItsFlatSide() throws {
        let straight = try box(150, 16, 10).boolean(rod(8, 10, at: SIMD3(-75, 0, 0), id: "l"), SK_FUSE).boolean(rod(8, 10, at: SIMD3(75, 0, 0), id: "r"), SK_FUSE)
        for degrees in [30.0, 70] {
            let arm = try straight.rotated(about: .zero, axis: SIMD3(0, 1, 0), angle: degrees * .pi / 180)
            let laid = try #require(try PrintLayout.laid([arm], bed: bed).first)
            #expect(abs(laid.size.z - 10) < 0.05, "at \(degrees)° it stands \(laid.size.z) mm tall")
            #expect(try PrintLayout.sides(of: laid.body, bed: bed)[0].contact > 2000, "its flat side is on the bed")
        }
    }

    /// A shell open below with a domed top: on its rim, never balanced on the dome.
    @Test func aDomeStandsOnItsRim() throws {
        let outer = try KBody.primitive(.sphere(diameter: 80), on: .xy, featureID: "o"), inner = try KBody.primitive(.sphere(diameter: 76), on: .xy, featureID: "i")
        let half = try box(100, 100, 60, id: "keep")
        let dome = try outer.boolean(inner, SK_CUT).boolean(half, SK_COMMON)
        #expect(PrintLayout.bestDown(of: dome, bed: bed) == SIMD3(0, 0, -1))
        let turned = try dome.rotated(about: .zero, axis: SIMD3(1, 0, 0), angle: .pi)
        #expect(PrintLayout.bestDown(of: turned, bed: bed) == SIMD3(0, 0, 1))
    }

    /// The roofs of screw holes bridge: they are no reason to stand a plate on its edge.
    @Test func smallSidewaysHolesDontCount() throws {
        let plain = try box(60, 40, 12), drilled = try plain.boolean(rod(2, 60, at: SIMD3(-30, 0, 6), axis: SIMD3(1, 0, 0), id: "h"), SK_CUT)
        let way = PrintLayout.sides(of: drilled, bed: bed)[0]
        #expect(way.overhang < 1 && way.steady && way.fits && abs(way.height - 12) < 0.01, "\(way)")
        let big = try box(60, 40, 30).boolean(rod(10, 60, at: SIMD3(-30, 0, 15), axis: SIMD3(1, 0, 0), id: "h"), SK_CUT)
        #expect(PrintLayout.sides(of: big, bed: bed)[0].overhang > 300, "a big one hangs")
    }

    /// Small parts go beside big ones, instead of each run of parts starting a plate of its own.
    @Test func smallPartsFillThePlatesOfTheBigOnes() {
        let dims = [SIMD3(200.0, 200, 10), SIMD3(40, 40, 10), SIMD3(200, 200, 10), SIMD3(40, 40, 10), SIMD3(40, 200, 10)]
        let packed = PrintSplitBuilder.pack(dims, in: bed, gap: 5)
        #expect(packed.plates == 2)
        for i in dims.indices {
            #expect(packed.at[i].x + dims[i].x <= 256 && packed.at[i].y + dims[i].y <= 256)
            for j in dims.indices where j > i && packed.plate[i] == packed.plate[j] {
                let a = packed.at[i], b = packed.at[j]
                #expect(a.x + dims[i].x <= b.x || b.x + dims[j].x <= a.x || a.y + dims[i].y <= b.y || b.y + dims[j].y <= a.y, "\(i) and \(j) overlap")
            }
        }
    }
}

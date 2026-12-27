// The mounts as the kernel builds them: sound solids of the right size, that go together with what they are for, and a reason in words
// where one can't be made.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import Testing
import simd
@testable import CADKernel

@Suite struct PrintMountTests {
    private typealias Style = PrintShapeFeature.Style

    private func box(_ w: Double, _ l: Double, _ h: Double) -> Feature {
        Feature(id: "a", name: "Box", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "\(w) mm", length: "\(l) mm", height: "\(h) mm")))
    }

    private func build(_ features: [Feature]) -> RegenResult { Regenerator.regenerate(CADDocument(features: features)) }

    /// A mount in the middle of the top of a plate, or `off` from there, in one of its ready sizes.
    private func mount(_ style: Style, variant: Int = 0, on size: SIMD3<Double>, off: SIMD2<Double> = .zero, _ change: (inout PrintShapeFeature) -> Void = { _ in }) throws -> [Feature] {
        let plate = box(size.x, size.y, size.z), frame = try #require(build([plate]).body("a")).faceFrame("a.top")
        let p = SIMD3(off.x, off.y, size.z) - frame.origin
        let ready = PrintShapeFeature.variants(of: style)[variant]
        var s = PrintShapeFeature(style: style, face: FaceRef(body: "a", face: "a.top"), u: "\(simd_dot(p, frame.xAxis)) mm", v: "\(simd_dot(p, frame.yAxis)) mm")
        s.variant = ready.name
        for field in PrintShapeFeature.sizes(of: style).map(\.field) { s[field] = "\(ready.values[field] ?? 0.15) mm" }
        change(&s)
        return [plate, Feature(id: "s", name: "Mount", .printShape(s))]
    }

    private func made(_ features: [Feature]) throws -> KBody {
        let r = build(features)
        #expect(r.errors.isEmpty, "\(r.errors)")
        let body = try #require(r.body("a"))
        #expect(body.isValid && r.bodies.count == 1)
        return body
    }

    private func refusal(_ features: [Feature]) -> String { build(features).errors["s"] ?? "" }

    private func prism(_ shape: [SIMD2<Double>], from: Double, to: Double) throws -> KBody {
        try PrintShapeBuilder.solid([shape], on: Frame(origin: SIMD3(0, 0, from), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), along: SIMD3(0, 0, 1), distance: to - from, id: "x")
    }

    private func shared(_ a: KBody, _ b: KBody) -> Double { (try? a.boolean(b, SK_COMMON).volume) ?? 0 }

    /// Every ready size of every mount is one sound solid, and it adds to the part or takes away from it as it should.
    @Test func everyReadySizeIsASoundSolid() throws {
        let cut: Set<Style> = [.dovetailSlot, .keyhole, .motor, .fan, .monitor, .tripod, .usbPort]
        for style in Style.mounts {
            for (k, ready) in PrintShapeFeature.variants(of: style).enumerated() {
                let size = SIMD3(140.0, 140, 10), more = try made(mount(style, variant: k, on: size)).volume - size.x * size.y * size.z
                #expect(cut.contains(style) ? more < -20 : more > 20, "\(style) \(ready.name): \(more)")
            }
        }
    }

    @Test func theHolesAreWhereTheThingsHaveTheirs() throws {
        // A plate of 5 mm: four screw holes and the opening, right through.
        let motor = 60.0 * 60 * 5 - (try made(mount(.motor, on: SIMD3(60, 60, 5))).volume)
        #expect(abs(motor - Double.pi / 4 * (22.5 * 22.5 + 4 * 3.4 * 3.4) * 5) < 0.5, "\(motor)")
        let vesa = try made(mount(.monitor, on: SIMD3(120, 120, 5)))
        for x in [-50.0, 50] {
            for y in [-50.0, 50] {
                let screw = try KBody.primitive(.cylinder(diameter: 4.9, height: 20), on: Frame(origin: SIMD3(x, y, -5), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "x")
                #expect(shared(vesa, screw) < 0.01, "a hole at \(x), \(y)")
            }
        }
    }

    /// The Pi's four holes are 3.5 mm from three of its edges, and 23.5 mm from the fourth.
    @Test func theBoardsHolesAreMeasuredFromItsEdges() {
        let pi = MountBoard.named("Pi 4 and 5")
        #expect(Set(pi.holes.map { SIMD2($0.x + pi.size.x / 2, $0.y + pi.size.y / 2) }) == [SIMD2(3.5, 3.5), SIMD2(61.5, 3.5), SIMD2(3.5, 52.5), SIMD2(61.5, 52.5)])
    }

    /// A rail with the same sizes goes into the slot without touching it, and doesn't come out sideways or straight up.
    @Test func theRailSlidesIntoItsSlotAndIsHeld() throws {
        let slot = try made(mount(.dovetailSlot, on: SIMD3(40, 60, 10)))
        // The rail's own shape, turned over: widest 4 mm into the slot.
        let foot = 7 - 4 * tan(Double.pi / 6)
        func rail(up: Double) throws -> KBody {
            try PrintShapeBuilder.solid([[SIMD2(-foot, 10 + up), SIMD2(-7, 6 + up), SIMD2(7, 6 + up), SIMD2(foot, 10 + up)]],
                                        on: Frame(origin: SIMD3(0, 15, 0), normal: SIMD3(0, -1, 0), xAxis: SIMD3(1, 0, 0)), along: SIMD3(0, -1, 0), distance: 30, id: "x")
        }
        #expect(try shared(slot, rail(up: 0)) < 0.01, "it fits")
        #expect(try shared(slot, rail(up: 1)) > 1, "it can't be pulled out")
    }

    @Test func theDovetailSlotIsOpenAtTheTopOnly() throws {
        let slot = try made(mount(.dovetailSlot, on: SIMD3(40, 60, 10)))
        #expect(try shared(slot, prism([SIMD2(-1, 28), SIMD2(1, 28), SIMD2(1, 30), SIMD2(-1, 30)], from: 7, to: 10)) < 0.01)
        #expect(try shared(slot, prism([SIMD2(-1, -30), SIMD2(1, -30), SIMD2(1, -28), SIMD2(-1, -28)], from: 7, to: 10)) > 11.9)
    }

    /// The screw's head goes in at the clicked point, and further up only its shank has room to come out.
    @Test func theScrewsHeadIsHeldInTheKeyhole() throws {
        let body = try made(mount(.keyhole, on: SIMD3(40, 60, 10)))
        func head(_ y: Double, from: Double, to: Double) throws -> KBody {
            try KBody.primitive(.cylinder(diameter: 8, height: to - from), on: Frame(origin: SIMD3(0, y, from), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "x")
        }
        #expect(try shared(body, head(0, from: 4.1, to: 10)) < 0.01, "it goes in")
        #expect(try shared(body, head(10, from: 4.1, to: 7.5)) < 0.01, "it slides up")
        #expect(try shared(body, head(10, from: 7.7, to: 10)) > 20, "it can't come out there")
    }

    /// The hooks go through slots of 5 x 15 mm, 40 mm apart, and hold behind a board of 5 mm.
    @Test func theHooksGoThroughTheBoardAndHoldBehindIt() throws {
        let body = try made(mount(.pegboardHook, on: SIMD3(80, 60, 4)))
        func board(down: Double, at z: Double) throws -> KBody {
            var b = try prism([SIMD2(-60, -40), SIMD2(60, -40), SIMD2(60, 40), SIMD2(-60, 40)], from: z, to: z + 5)
            for x in [-20.0, 20] {
                let middle = -0.5 - down  // the hook is 11 mm high, from 6 mm under the clicked point to 5 mm over it
                b = try b.boolean(prism([SIMD2(x - 2.5, middle - 5), SIMD2(x + 2.5, middle - 5), SIMD2(x + 2.5, middle + 5), SIMD2(x - 2.5, middle + 5)], from: z - 1, to: z + 6), SK_CUT)
                for end in [middle - 5, middle + 5] {
                    b = try b.boolean(KBody.primitive(.cylinder(diameter: 5, height: 7), on: Frame(origin: SIMD3(x, end, z - 1), normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)), featureID: "x"), SK_CUT)
                }
            }
            return b
        }
        #expect(try shared(body, board(down: 0, at: 9.5)) < 0.01, "the hooks go through the slots")
        // Pushed home and let down until the bars sit in the slots' round lower ends: their square corners touch 1.4 mm over the bottom.
        #expect(try shared(body, board(down: -6.5, at: 4.2)) < 0.01, "it sits on the board")
        #expect(try shared(body, board(down: -6.5, at: 7)) > 1, "it can't come off")
    }

    /// The plug's body goes through the hole of 20 mm; only the catches are wider, behind the ledge 5 mm in.
    @Test func thePlugGoesIntoTheHoneycombWall() throws {
        let body = try made(mount(.honeycombWall, on: SIMD3(60, 60, 4)))
        func hex(_ across: Double) -> [SIMD2<Double>] { (0..<6).map { across / 3.0.squareRoot() * SIMD2(cos(Double($0) * .pi / 3), sin(Double($0) * .pi / 3)) } }
        let plate = try prism([SIMD2(-30, -30), SIMD2(30, -30), SIMD2(30, 30), SIMD2(-30, 30)], from: 4, to: 12)
        // 20 mm wide for 5 mm, then wider over 1 mm (in small steps here), and 21.8 mm for the last 2.
        var wall = try plate.boolean(prism(hex(20), from: 3, to: 13), SK_CUT)
        for k in 1...10 { wall = try wall.boolean(prism(hex(20 + 0.18 * Double(k)), from: 9 + 0.1 * Double(k), to: 13), SK_CUT) }
        #expect(shared(body, wall) < 1, "in place it hardly touches the wall: \(shared(body, wall))")
        #expect(try shared(body, plate.boolean(prism(hex(20), from: 3, to: 13), SK_CUT)) > 1, "the catches hold behind the ledge")
    }

    /// In place the snap stays clear of the narrow ring of the opening, and its catches are wider than it.
    @Test func theSnapGoesIntoAnOpenGridBoard() throws {
        let body = try made(mount(.openGrid, on: SIMD3(60, 60, 4)))
        let plate = try prism([SIMD2(-14, -14), SIMD2(14, -14), SIMD2(14, 14), SIMD2(-14, 14)], from: 4, to: 8)
        let ring = try plate.boolean(prism([SIMD2(-12.5, -12.5), SIMD2(12.5, -12.5), SIMD2(12.5, 12.5), SIMD2(-12.5, 12.5)], from: 3, to: 9), SK_CUT)
        #expect(try shared(body, ring.boolean(prism([SIMD2(-14, -14), SIMD2(14, -14), SIMD2(14, 14), SIMD2(-14, 14)], from: 4.4, to: 5.4), SK_COMMON)) < 0.01, "it fits the narrow part")
        #expect(shared(body, ring) > 1, "the catches are wider")
    }

    /// Two prongs of one half go between three of the other, round one bolt.
    @Test func theProngsGoIntoEachOther() throws {
        let three = try made(mount(.actionCamera, on: SIMD3(40, 40, 4)))
        for x in [-3.1, 3.1] {
            let prong = try prism([SIMD2(x - 1.5, -7.5), SIMD2(x + 1.5, -7.5), SIMD2(x + 1.5, 7.5), SIMD2(x - 1.5, 7.5)], from: 6, to: 21)
            #expect(shared(three, prong) < 0.01)
        }
        let bolt = try KBody.primitive(.cylinder(diameter: 5, height: 40), on: Frame(origin: SIMD3(-20, 0, 13.5), normal: SIMD3(1, 0, 0), xAxis: SIMD3(0, 1, 0)), featureID: "x")
        #expect(shared(three, bolt) < 0.01)
    }

    @Test func theyAreRefusedWithAReason() throws {
        #expect(try refusal(mount(.motor, on: SIMD3(30, 30, 5))).contains("edge"))
        #expect(try refusal(mount(.fan, on: SIMD3(60, 60, 5), off: SIMD2(15, 0))).contains("edge"))
        #expect(try refusal(mount(.keyhole, on: SIMD3(40, 60, 4))).contains("4 mm thick"))
        #expect(try refusal(mount(.snapClip, on: SIMD3(40, 40, 5)) { $0.size = "4 mm" }).contains("snap off"))
        #expect(try refusal(mount(.tripod, on: SIMD3(40, 40, 6))).contains("thick"))
        #expect(try refusal(mount(.dovetailRail, on: SIMD3(40, 60, 5)) { $0.size = "5 mm" }).contains("narrow"))
        #expect(try refusal(mount(.pegboardHook, on: SIMD3(80, 60, 5)) { $0.size = "6 mm" }).contains("slots"))
    }

    /// What is screwed on is on the shopping list.
    @Test func theMountsScrewsAreOnTheShoppingList() throws {
        let features = try mount(.fan, on: SIMD3(60, 60, 5)), r = build(features)
        let list = r.hardware(of: CADDocument(features: features))
        #expect(list.contains { $0.name == "M3 screw" && $0.count == 4 }, "\(list)")
    }
}

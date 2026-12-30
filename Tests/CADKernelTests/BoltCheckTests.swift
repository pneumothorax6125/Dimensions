// The bolt check: each thing it looks for is found when it is there, and a sound bolt has nothing said about it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

@Suite struct BoltCheckTests {
    typealias Base = NewFeatureTests
    typealias B = BoltTests

    static func fits(_ features: [Feature]) throws -> [BoltFit] { BoltCheck.run(try Base.regen(features)) }

    static func fit(_ features: [Feature]) throws -> BoltFit {
        let all = try fits(features)
        #expect(all.count == 1)
        return try #require(all.first)
    }

    static func codes(_ fit: BoltFit) -> [BoltFit.Code] { fit.issues.map(\.code) }

    /// A box standing at (x, y) from the middle of the block, from `z` up.
    static func lump(_ id: FeatureID, x: Double, y: Double = 0, z: Double, _ w: Double, _ h: Double) -> [Feature] {
        [Base.box(id, u: "\(x) mm", v: "\(y) mm", "\(w) mm", "\(w) mm", "\(h) mm"),
         Feature(id: id + "up", name: "up", .move(MoveFeature(bodies: [id], dx: "0 mm", dy: "0 mm", dz: "\(z) mm")))]
    }

    // MARK: A sound bolt

    @Test func everySizeAndHeadAsItIsAddedIsFine() throws {
        for size in BoltSize.all {
            for head in BoltHead.allCases where size.heads[head] != nil {
                for nut in [nil, NutPlace.surface, .hexPocket, .squareSlot] {
                    let fit = try Self.fit([B.block(24), B.bolt { $0.size = size.name; $0.head = head; $0.nut = nut; $0.washer = true }])
                    // An M2 bolt is sold up to 20 mm, an M2.5 up to 25: too short for a 24 mm block, which the check has to say.
                    let reach = size.lengths.last! >= 24 + size.diameter + (nut == .surface ? size.nutHeight + size.washerHeight : 0)
                    if reach { #expect(fit.issues.isEmpty, "\(size.name) \(head) \(String(describing: nut)): \(fit.issues)") }
                }
            }
        }
    }

    @Test func everyWayOfHoldingIsFine() throws {
        for hold in BoltHold.allCases {
            for head in [BoltHead.socket, .flat] {
                let fit = try Self.fit(B.lidAndBox + [B.bolt(on: "lid") { $0.hold = hold; $0.head = head }])
                #expect(fit.issues.isEmpty, "\(hold) \(head): \(fit.issues)")
            }
        }
        #expect(try Self.fit([B.block(10), B.hole("3.4 mm"), B.inHole()]).issues.isEmpty)
        #expect(try Self.fit([B.block(20), B.hole("2.6 mm", depth: "12.7 mm"), B.inHole()]).issues.isEmpty)
        #expect(try Self.fit([B.block(10), B.hole("3.4 mm", kind: .counterbore), B.inHole { $0.nut = .surface }]).issues.isEmpty)
    }

    // MARK: How the head sits

    @Test func itSaysHowFarTheHeadStandsOut() throws {
        func stands(_ features: [Feature]) throws -> Double { try #require(try Self.fit(features).stands) }
        #expect(abs(try stands([B.block(10), B.bolt()]) - 3) < 0.02)
        #expect(abs(try stands([B.block(10), B.bolt { $0.washer = true }]) - 3.5) < 0.02)
        #expect(abs(try stands([B.block(10), B.bolt { $0.sunk = true }]) + 0.5) < 0.02, "half a millimetre below")
        let flat = try stands([B.block(10), B.bolt { $0.head = .flat }])
        #expect(flat <= 0 && flat > -0.5)
        // At the edge of the block, and with a wall beside it, it is still the surface it stands on that counts.
        #expect(abs(try stands([B.block(10), B.bolt { $0.u = "17 mm" }]) - 3) < 0.02)
        #expect(abs(try stands([B.block(10), B.bolt()] + Self.lump("w", x: 9, z: 10, 10, 20)) - 3) < 0.02)
    }

    @Test func aHeadThatDoesNotSinkFarEnoughIsSaid() throws {
        // A recess 2 mm deep for a 3 mm head.
        var hole = B.hole("3.4 mm", kind: .counterbore)
        if case .hole(var h) = hole.kind { h.headDepth = "2 mm"; hole.kind = .hole(h) }
        let fit = try Self.fit([B.block(10), hole, B.inHole()])
        let stands = try #require(fit.stands)
        #expect(Self.codes(fit) == [.standsOut] && abs(stands - 1) < 0.02, "\(fit)")
        // A flat head on a hole without a countersink.
        #expect(Self.codes(try Self.fit([B.block(10), B.hole("3.4 mm"), B.inHole { $0.head = .flat }])) == [.standsOut])
    }

    @Test func aHeadWithNothingUnderItIsSaid() throws {
        // The part is moved away from its bolt.
        let away = Feature(id: "m", name: "m", .move(MoveFeature(bodies: ["b"], dx: "0 mm", dy: "0 mm", dz: "0 mm - 2 mm")))
        #expect(Self.codes(try Self.fit([B.block(10), B.bolt(), away])).contains(.headLoose))
    }

    // MARK: Length

    @Test func aBoltTooShortForItsNutIsSaid() throws {
        let short = try Self.fit([B.block(10), B.bolt { $0.nut = .surface; $0.length = "10 mm" }])
        #expect(Self.codes(short) == [.short], "\(short)")
        #expect(try Self.fit([B.block(10), B.bolt { $0.nut = .surface; $0.length = "12.5 mm" }]).issues.isEmpty)
    }

    @Test func aBoltTooShortToHoldInThePartUnderItIsSaid() throws {
        for hold in [BoltHold.plastic, .insert] {
            let fit = try Self.fit(B.lidAndBox + [B.bolt(on: "lid") { $0.hold = hold; $0.length = "5 mm" }])
            #expect(Self.codes(fit) == [.short], "\(hold): \(fit)")
        }
        let stub = try Self.fit([B.block(20), B.bolt { $0.length = "10 mm" }])
        #expect(Self.codes(stub) == [.short], "it ends inside a hole that goes through")
    }

    /// The holes are there already: a wide one in the lid, one for an insert or for the thread in the box.
    @Test func inHolesDrilledBeforeItKnowsWhatHoldsTheBolt() throws {
        for (diameter, enough) in [("4 mm", "10 mm"), ("2.6 mm", "10 mm")] {
            var low = B.hole(diameter, depth: "12 mm"), high = B.hole("3.4 mm")
            low.id = "low"
            if case .hole(var h) = high.kind { h.face = FaceRef(body: "lid", face: "lid.top"); high.kind = .hole(h) }
            func bolt(_ length: String) -> Feature { B.inHole { $0.face = FaceRef(body: "lid", face: "h.hole.wall"); $0.length = length } }
            let features = [B.block(20), low] + B.lidAndBox.dropFirst() + [high]
            #expect(try Self.fit(features + [bolt(enough)]).issues.isEmpty, "\(diameter)")
            #expect(Self.codes(try Self.fit(features + [bolt("5 mm")])) == [.short], "\(diameter)")
        }
    }

    /// A cap screwed to the end of a long bar, in a blind hole made before or drilled with it, with another part against the bar's far end:
    /// the screw doesn't get near that one, and was called too short for it and too wide for the bar.
    @Test(arguments: [true, false]) func aPartBeyondTheTipIsNotTheOneThatHolds(ready: Bool) throws {
        var features = B.longBar(cap: true)
        if ready {
            func on(_ body: FeatureID, _ id: FeatureID, _ hole: Feature) -> Feature {
                var hole = hole
                hole.id = id
                if case .hole(var h) = hole.kind { h.face = FaceRef(body: body, face: "\(body).top"); hole.kind = .hole(h) }
                return hole
            }
            features.insert(on("bar", "low", B.hole("3.5 mm", depth: "15 mm")), at: 1)
            features += [on("b", "h", B.hole("4.5 mm")), B.inHole { $0.size = "M4"; $0.length = "20 mm" }]
        } else {
            features.append(B.bolt { $0.size = "M4"; $0.hold = .plastic; $0.length = "20 mm" })
        }
        let fit = try Self.fit(features)
        #expect(fit.issues.isEmpty, "\(fit.issues)")
    }

    @Test func aBoltLongerThanItsHoleIsSaid() throws {
        let fit = try Self.fit([B.block(20), B.hole("3.4 mm", depth: "10 mm"), B.inHole { $0.length = "12 mm" }])
        #expect(Self.codes(fit) == [.bottoms], "\(fit)")
    }

    // MARK: In the way

    @Test func aHoleFilledLaterIsSaid() throws {
        let plug = Base.box("p", "10 mm", "10 mm", "4 mm", .join)
        #expect(Self.codes(try Self.fit([B.block(10), B.bolt(), plug])) == [.blocked])
    }

    @Test func aHoleOutOfLineIsSaid() throws {
        let aside = Feature(id: "m", name: "m", .move(MoveFeature(bodies: ["b"], dx: "0.8 mm", dy: "0 mm", dz: "0 mm")))
        #expect(Self.codes(try Self.fit(B.lidAndBox + [B.bolt(on: "lid") { $0.nut = .surface }, aside])).contains(.tightHole))
    }

    @Test func somethingInTheWayOfTheHeadOrNutIsSaid() throws {
        let head = try Self.fit([B.block(10), B.bolt()] + Self.lump("w", x: 6, z: 10, 8, 10))
        #expect(Self.codes(head) == [.inTheWay] && head.issues.first?.bodies.contains("w") == true, "\(head)")
        let nut = try Self.fit([B.block(10), B.bolt { $0.nut = .surface }] + Self.lump("w", x: 6, z: -10, 8, 10))
        #expect(Self.codes(nut) == [.inTheWay] && nut.issues.first?.message.contains("nut") == true, "\(nut)")
        // Beside it, not in it.
        #expect(try Self.fit([B.block(10), B.bolt()] + Self.lump("w", x: 8, z: 10, 8, 10)).issues.isEmpty)
    }

    /// A roof over the head (or under the nut) of the very part the bolt holds: no straight tool gets there. A part of its own there can be
    /// put on afterwards, and a hole in the roof lets the tool through.
    @Test func aBoltNoToolReachesIsSaid() throws {
        func roofed(_ z: Double, _ roof: Double, joined: Bool, nut: NutPlace? = nil) -> [Feature] {
            [B.block(10), B.bolt { $0.nut = nut }] + Self.lump("post", x: 16, z: z, 6, 20) + Self.lump("roof", x: 0, z: roof, 38, 4)
                + (joined ? [Feature(id: "one", name: "one", .combine(CombineFeature(target: "b", tools: ["post", "roof"], operation: .join)))] : [])
        }
        let head = try Self.fit(roofed(10, 30, joined: true))
        #expect(Self.codes(head) == [.noTool] && head.issues.first?.message.contains("17 mm") == true, "20 mm less the head: \(head)")
        #expect(try Self.fit(roofed(10, 30, joined: false)).issues.isEmpty)
        // A nut goes on with the fingers and a spanner from the side: it needs its own height and a little more, not a tool's length.
        #expect(try Self.fit(roofed(-20, -24, joined: true, nut: .surface)).issues.isEmpty)
        let nut = try Self.fit(roofed(-20, -10, joined: true, nut: .surface))
        #expect(Self.codes(nut) == [.noTool] && nut.issues.first?.message.contains("nut") == true, "\(nut)")
        let door = Feature(id: "door", name: "door", .combine(CombineFeature(target: "b", tools: ["key"], operation: .cut)))
        #expect(try Self.fit(roofed(10, 30, joined: true) + Self.lump("key", x: 0, z: 29, 7, 6) + [door]).issues.isEmpty)
    }

    @Test func twoBoltsTooCloseAreSaid() throws {
        var second = B.bolt { $0.u = "5 mm" }
        second.id = "s2"
        let both = try Self.fits([B.block(10), B.bolt(), second])
        #expect(both.count == 2 && both.allSatisfy { Self.codes($0) == [.inTheWay] }, "\(both)")
    }

    // MARK: Copies and changed bolts

    @Test func copiesAreCheckedWhereTheyStand() throws {
        let pattern = Feature(id: "p", name: "p", .pattern(PatternFeature(kind: .linear, bodies: [], axis: .x, count: "3", spacing: "10 mm", features: ["s"])))
        let bolt = B.bolt { $0.u = "-12 mm"; $0.nut = .surface }
        let fine = try Self.fits([B.block(10), bolt, pattern])
        #expect(fine.map(\.body) == ["s", "p~s~1", "p~s~2"] && fine.allSatisfy(\.issues.isEmpty), "\(fine)")
        let one = try Self.fits([B.block(10), bolt, pattern] + Self.lump("w", x: 14, z: 10, 8, 10))
        #expect(one.filter { !$0.issues.isEmpty }.map(\.body) == ["p~s~2"], "\(one)")
        let mirror = Feature(id: "m", name: "m", .mirror(MirrorFeature(bodies: ["b", "s", "s~nut~1"], plane: .xy, operation: .newBody)))
        let under = try Self.fits([B.block(10), bolt, mirror])
        #expect(under.map(\.body).contains("m~s~1"))
    }

    @Test func boltAndNutMirroredByThemselvesAreCheckedToo() throws {
        // One body made of both; the plate has no hole on that side.
        let mirror = Feature(id: "m", name: "m", .mirror(MirrorFeature(bodies: ["s", "s~nut~1"], plane: .yz, operation: .newBody)))
        let all = try Self.fits([B.block(10), B.bolt { $0.u = "-12 mm"; $0.nut = .surface }, mirror])
        #expect(all.map(\.body) == ["s", "m"])
        #expect(all[0].issues.isEmpty && Self.codes(all[1]).contains(.blocked), "\(all)")
        #expect(!Self.codes(all[1]).contains(.noNut))
    }

    @Test func aCopyWithoutItsNutIsSaid() throws {
        let mirror = Feature(id: "m", name: "m", .mirror(MirrorFeature(bodies: ["b", "s"], plane: .yz, operation: .newBody)))
        let all = try Self.fits([B.block(10), B.bolt { $0.u = "5 mm"; $0.nut = .surface }, mirror])
        #expect(Self.codes(try #require(all.first { $0.body == "m~s~1" })).contains(.noNut))
    }

    @Test func aBoltChangedAfterwardsIsNotCalledFine() throws {
        let cut = Feature(id: "c", name: "c", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "5 mm",
                                                                          operation: .cut, target: "s")))
        let through = B.bolt()
        let lower = Feature(id: "m", name: "m", .move(MoveFeature(bodies: ["b", "s"], dx: "0 mm", dy: "0 mm", dz: "5 mm")))
        #expect(Self.codes(try Self.fit([B.block(10), through, lower, cut])) == [.unchecked])
        // Moved together with its part it is as good as before.
        #expect(try Self.fit([B.block(10), through, lower]).issues.isEmpty)
    }
}

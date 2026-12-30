// Bolts through the regenerator: the holes and nut pockets they cut, where the bought parts land, and that later steps leave them alone.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

@Suite struct BoltTests {
    typealias Base = NewFeatureTests

    /// A 40 × 40 block, `h` thick, standing on the floor (middle of its top at the face's 0, 0).
    static func block(_ h: Double, id: FeatureID = "b") -> Feature { Base.box(id, "40 mm", "40 mm", "\(h) mm") }

    static func bolt(on body: FeatureID = "b", _ change: (inout BoltFeature) -> Void = { _ in }) -> Feature {
        var f = BoltFeature(face: FaceRef(body: body, face: "\(body).top"), u: "0 mm", v: "0 mm")
        change(&f)
        // A box's face is measured from its corner: these are from its middle.
        f.u = "20 mm + \(f.u)"; f.v = "20 mm + \(f.v)"
        return Feature(id: "s", name: "Bolt", .bolt(f))
    }

    /// A lid lying on a block: the block is 20 thick, the lid 4.
    static var lidAndBox: [Feature] {
        [block(20), Feature(id: "p", name: "p", .plane(PlaneFeature(base: .face(FaceRef(body: "b", face: "b.top")), offset: "0 mm"))),
         Base.box("lid", on: .plane("p"), u: "20 mm", v: "20 mm", "40 mm", "40 mm", "4 mm")]
    }

    static func z(_ r: RegenResult, _ id: FeatureID) throws -> (lo: Double, hi: Double) {
        let b = try #require(r.body(id)?.bounds)
        return (b.min.z, b.max.z)
    }

    static func area(_ d: Double) -> Double { .pi * d * d / 4 }

    static func hexagon(_ width: Double) -> Double { width * width * 3.0.squareRoot() / 2 }

    @Test func aBoltOnAPlateDrillsItAndStandsInIt() throws {
        let r = try Base.regen([Self.block(10), Self.bolt()])
        let plate = try #require(r.body("b")), bolt = try #require(r.body("s"))
        #expect(plate.isValid && bolt.isValid)
        #expect(Base.close(plate.volume, 16000 - Self.area(3.4) * 10), "a 3.4 mm hole right through")
        // 16 is the first length that comes out by the bolt's own width.
        #expect(r.bolts["s"]?.length == 16 && r.bolts["s"]?.note == nil)
        let z = try Self.z(r, "s")
        #expect(Base.close(z.hi, 13) && Base.close(z.lo, -6), "the head on top, the tip 6 mm out below")
        #expect(r.bodies.map(\.name) == ["Body1", "M3 × 16 bolt"])
    }

    @Test func aLidAndTheBoxUnderItAreDrilledInLine() throws {
        let r = try Base.regen(Self.lidAndBox + [Self.bolt(on: "lid") { $0.hold = .plastic }])
        #expect(Base.close(try #require(r.body("lid")).volume, 6400 - Self.area(3.4) * 4), "it slips through the lid")
        // Into the box: 2.5 times its width (7.5) past the lid's 4 is 11.5, so a 12, and its 2.6 hole goes 1 mm deeper than the tip.
        #expect(r.bolts["s"]?.length == 12)
        let box = try #require(r.body("b")), taken = 32000 - box.volume
        #expect(Base.close(taken, Self.area(2.6) * 9), "and cuts into the box: \(taken) \(box.faceNames)")
    }

    @Test func aHeatSetInsertGetsItsPocketInTheLastPart() throws {
        let r = try Base.regen(Self.lidAndBox + [Self.bolt(on: "lid") { $0.hold = .insert }])
        #expect(Base.close(try #require(r.body("lid")).volume, 6400 - Self.area(3.4) * 4))
        let length = try #require(r.bolts["s"]?.length)
        let past = max(0, length + 1 - 4 - 6.7)
        #expect(Base.close(try #require(r.body("b")).volume, 32000 - Self.area(4) * 6.7 - Self.area(3.4) * past))
    }

    @Test func aGapUnderThePartIsNotDrilledAcross() throws {
        // A shelf 10 mm under the plate is not part of what is bolted, until the bolt is long enough to reach it.
        let far = Self.block(5, id: "far")
        let up = Feature(id: "m", name: "m", .move(MoveFeature(bodies: ["b"], dx: "0 mm", dy: "0 mm", dz: "15 mm")))
        let short = try Base.regen([far, Self.block(5), up, Self.bolt()])
        #expect(Base.close(try #require(short.body("far")).volume, 8000, 1e-9))
        let long = try Base.regen([far, Self.block(5), up, Self.bolt { $0.length = "30 mm" }])
        #expect(Base.close(try #require(long.body("far")).volume, 8000 - Self.area(3.4) * 5))
    }

    @Test(arguments: BoltSize.all, BoltHead.allCases)
    func everySizeAndHeadIsASoundBolt(_ size: BoltSize, _ head: BoltHead) throws {
        let feature = Self.bolt { $0.size = size.name; $0.head = head; $0.nut = .surface; $0.washer = true }
        var doc = CADDocument()
        doc.features = [Self.block(6), feature]
        let r = Regenerator.regenerate(doc)
        guard size.heads[head] != nil else {
            #expect(r.errors["s"]?.contains("don't come with") == true)
            return
        }
        #expect(r.errors.isEmpty, "\(r.errors)")
        for b in r.bodies { #expect(b.body.isValid && !b.body.isEmpty, "\(b.name)") }
        #expect(r.bodies.count == (head == .flat ? 4 : 5), "the plate, the bolt, the nut and its washer, and one under the head")
        #expect(r.bolts["s"]?.note == nil, "long enough for a 6 mm plate")
        #expect(size.lengths.contains(try #require(r.bolts["s"]?.length)))
    }

    @Test func aFlatHeadSinksLevel() throws {
        let r = try Base.regen([Self.block(10), Self.bolt { $0.head = .flat }])
        let (tip, top) = try Self.z(r, "s")
        #expect(top <= 10 && top > 9.5, "just below the surface: \(top)")
        #expect(Base.close(top - tip, 16), "its length is measured over all")
    }

    @Test func aSunkSocketHeadIsBelowTheSurface() throws {
        let r = try Base.regen([Self.block(10), Self.bolt { $0.sunk = true }])
        #expect(Base.close(try Self.z(r, "s").hi, 9.5))
        #expect(Base.close(try #require(r.body("b")).volume, 16000 - Self.area(6.5) * 3.5 - Self.area(3.4) * 6.5))
    }

    @Test func aThinPartSaysTheHeadCantBeSunk() throws {
        var doc = CADDocument()
        doc.features = [Self.block(3), Self.bolt { $0.sunk = true }]
        let r = Regenerator.regenerate(doc)
        #expect(r.errors["s"]?.contains("too thin to sink the head") == true)
        #expect(r.bodies.count == 1)
        #expect(Base.close(try #require(r.body("b")).volume, 4800, 1e-9), "nothing is cut")
    }

    @Test func aNutInAHexPocketPressOrSlip() throws {
        let press = try Base.regen([Self.block(10), Self.bolt { $0.nut = .hexPocket }])
        let slip = try Base.regen([Self.block(10), Self.bolt { $0.nut = .hexPocket; $0.fit = .slip; $0.slipGap = "0.25 mm" }])
        for (r, width) in [(press, 5.6), (slip, 6.0)] {
            #expect(Base.close(try #require(r.body("b")).volume, 16000 - Self.area(3.4) * 7.3 - Self.hexagon(width) * 2.7))
            let nut = try Self.z(r, "s~nut~1")
            #expect(Base.close(nut.hi, 2.7) && Base.close(nut.lo, 0.3), "in the pocket, just inside the far face")
            #expect(try Self.z(r, "s").lo <= nut.lo, "the bolt reaches through its nut")
        }
    }

    @Test func aSquareNutSlidesInFromTheNearestSide() throws {
        // 12 mm from the right-hand side.
        let r = try Base.regen([Self.block(20), Self.bolt { $0.nut = .squareSlot; $0.u = "8 mm" }])
        let part = try #require(r.body("b")), nut = try #require(r.body("s~nut~1")?.bounds)
        #expect(part.isValid)
        let nutX = (nut.min.x + nut.max.x) / 2
        let side = [abs(20 - nutX), abs(-20 - nutX)].min()!
        #expect(Base.close(side, 12), "the nut is on the bolt's axis")
        // The slot, 5.6 wide and 1.9 high, from behind the nut to the side; what it shares with the hole counts once.
        let end = 20 - 3 - 1.9
        let bolt = try #require(r.bolts["s"]?.length)
        #expect(Base.close(part.volume, 32000 - 5.6 * 1.9 * (12 + 2.8) - Self.area(3.4) * (bolt + 1 - 1.9), 2e-3), "\(part.volume) \(end)")
        #expect(Base.close(nut.max.z - nut.min.z, 1.8))
    }

    @Test func theSlotStopsAtTheFirstOutside() throws {
        // A U: the slot leaves the wall the bolt is in, and the wall across the gap stays whole.
        let u: [Feature] = [Self.block(20), Base.box("gap", "10 mm", "50 mm", "50 mm", .cut)]
        let whole = try Base.regen(u)
        let r = try Base.regen(u + [Self.bolt { $0.nut = .squareSlot; $0.u = "12 mm"; $0.slotSide = 2 }])
        let left = 5.6 * 1.9 * (7 + 2.8) + Self.area(3.4) * (try #require(r.bolts["s"]?.length) + 1 - 1.9)
        let taken = try #require(whole.body("b")).volume - #require(r.body("b")).volume
        #expect(Base.close(taken, left, 5e-3), "\(taken) \(left)")
    }

    static func hole(_ d: String, depth: String? = nil, kind: HoleKind = .simple) -> Feature {
        var h = HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "20 mm", v: "20 mm", kind: kind)
        h.diameter = d; h.depth = depth; h.tipAngle = "0 deg"
        if kind == .counterbore { h.headDiameter = "6.5 mm"; h.headDepth = "3.5 mm" }
        if kind == .countersink { h.headDiameter = "6.6 mm"; h.headAngle = "90 deg" }
        return Feature(id: "h", name: "h", .hole(h))
    }

    static func inHole(_ change: (inout BoltFeature) -> Void = { _ in }) -> Feature {
        bolt { $0.face.face = "h.hole.wall"; $0.inHole = true; change(&$0) }
    }

    @Test func aBoltInAHoleLeavesTheHoleAlone() throws {
        let before = try Base.regen([Self.block(10), Self.hole("3.4 mm")])
        let r = try Base.regen([Self.block(10), Self.hole("3.4 mm"), Self.inHole()])
        let now = try #require(r.body("b")).volume, was = try #require(before.body("b")).volume
        #expect(now == was)
        #expect(Base.close(try Self.z(r, "s").hi, 13))
        let turned = try Base.regen([Self.block(10), Self.hole("3.4 mm"), Self.inHole { $0.flipped = true }])
        #expect(Base.close(try Self.z(turned, "s").lo, -3), "the head at the other end")
    }

    @Test func inASunkHoleTheHeadSitsAtTheBottomOfItsRecess() throws {
        let r = try Base.regen([Self.block(10), Self.hole("3.4 mm", kind: .counterbore), Self.inHole()])
        #expect(Base.close(try Self.z(r, "s").hi, 9.5))
        let flat = try Base.regen([Self.block(10), Self.hole("3.4 mm", kind: .countersink), Self.inHole { $0.head = .flat; $0.flipped = true }])
        let top = try Self.z(flat, "s").hi
        #expect(Base.close(top, 9.7), "the cone rests in the cone: \(top)")
    }

    @Test func aBlindHoleGetsABoltThatFitsIt() throws {
        for flipped in [false, true] {  // the head can only be at the open end
            let r = try Base.regen([Self.block(20), Self.hole("2.6 mm", depth: "12.7 mm"), Self.inHole { $0.flipped = flipped }])
            #expect(r.bolts["s"]?.length == 12)
            #expect(Base.close(try Self.z(r, "s").hi, 23))
        }
        var doc = CADDocument()
        doc.features = [Self.block(20), Self.hole("3.4 mm", depth: "12 mm"), Self.inHole { $0.nut = .surface }]
        #expect(Regenerator.regenerate(doc).errors["s"]?.contains("closed at the far end") == true)
    }

    @Test func laterStepsLeaveTheBoltAlone() throws {
        let features = [Self.block(10), Self.bolt()]
        let before = try #require(try Base.regen(features).body("s")).volume
        // A cut that picks its own bodies, right over the bolt, and a join that takes the newest body.
        let r = try Base.regen(features + [Base.box("c", "10 mm", "10 mm", "10 mm", .cut), Base.box("j", u: "15 mm", "5 mm", "5 mm", "30 mm", .join),
                                           Self.block(5, id: "n")])
        let now = try #require(r.body("s")).volume
        #expect(now == before)
        #expect(Base.close(try Self.z(r, "b").hi, 30), "joined to the plate")
        #expect(r.bodies.last?.name == "Body2", "bolts don't use up a number")
    }

    @Test func aSecondBoltDoesNotDrillTheFirst() throws {
        var second = Self.bolt { $0.u = "1 mm" }
        second.id = "s2"
        let r = try Base.regen([Self.block(10), Self.bolt(), second])
        let alone = try Base.regen([Self.block(10), Self.bolt()])
        let now = try #require(r.body("s")).volume, was = try #require(alone.body("s")).volume
        #expect(now == was)
    }

    @Test func aPatternRepeatsTheBoltWithItsHole() throws {
        let pattern = Feature(id: "p", name: "p", .pattern(PatternFeature(kind: .linear, bodies: [], axis: .x, count: "3", spacing: "6 mm", features: ["s"])))
        let r = try Base.regen([Self.block(10), Self.bolt { $0.u = "-12 mm"; $0.nut = .surface }, pattern])
        #expect(r.bodies.map(\.id) == ["b", "s", "s~nut~1", "p~s~1", "p~s~1~nut~1", "p~s~2", "p~s~2~nut~1"])
        #expect(Base.close(try #require(r.body("b")).volume, 16000 - 3 * Self.area(3.4) * 10))
        // In a hole there already there is no cut to repeat, just the bolt.
        let inHole = try Base.regen([Self.block(10), Self.hole("3.4 mm"), Self.inHole(), pattern])
        #expect(inHole.bodies.map(\.id) == ["b", "s", "p~s~1", "p~s~2"])
    }

    /// Four quarters of a shelf on a disc are four parts: a bolt through the first and the disc, repeated in the others, has to drill those too.
    /// What is bought there, and a part it doesn't reach, stay whole.
    @Test(arguments: [NutPlace.surface, nil]) func aPatternDrillsThePartsItsCopiesGoThrough(nut: NutPlace?) throws {
        func plane(_ id: FeatureID, _ z: Double) -> Feature { Feature(id: id, name: id, .plane(PlaneFeature(base: .xy, offset: "\(z) mm"))) }
        var doc = CADDocument()
        doc.features = [Base.box("base", u: "60 mm", v: "0 mm", "160 mm", "40 mm", "10 mm"), plane("p", 10), plane("q", 60)]
        for (k, id) in ["q0", "q1", "q2"].enumerated() { doc.features.append(Base.box(id, on: .plane("p"), u: "\(40 * k) mm", v: "0 mm", "38 mm", "40 mm", "5 mm")) }
        doc.features += [Base.box("ware", on: .plane("p"), u: "120 mm", v: "0 mm", "38 mm", "40 mm", "5 mm"),
                         Base.box("far", on: .plane("q"), u: "40 mm", v: "0 mm", "38 mm", "40 mm", "5 mm")]
        var f = BoltFeature(face: FaceRef(body: "q0", face: "q0.top"), u: "19 mm", v: "20 mm", nut: nut)
        if nut == nil { f.hold = .plastic }
        doc.features += [Feature(id: "s", name: "Bolt", .bolt(f)),
                         Feature(id: "c", name: "c", .pattern(PatternFeature(kind: .linear, bodies: [], axis: .x, count: "4", spacing: "40 mm", features: ["s"])))]
        doc.referenceBodies = ["ware"]
        let r = Regenerator.regenerate(doc)
        #expect(r.errors.isEmpty, "\(r.errors)")
        let first = try #require(r.body("q0")).volume
        #expect(first < 7600 - 5, "drilled")
        for id in ["q1", "q2"] { #expect(Base.close(try #require(r.body(id)).volume, first, 1e-6), "\(id) is drilled") }
        for id in ["ware", "far"] { #expect(Base.close(try #require(r.body(id)).volume, 7600, 1e-9), "\(id) stays whole") }
        #expect(r.fastened("c~s~1", "q1") && !r.fastened("c~s~1", "far"))
    }

    /// A new body made of copies is one body, but the bolts among them stay bolts: fused in, they would fill the hole and be printed.
    @Test func aPartCopiedWithItsBoltKeepsAnOpenHole() throws {
        let made = [Self.block(10), Self.bolt { $0.u = "5 mm"; $0.nut = .surface }]
        let open = 16000 - Self.area(3.4) * 10
        for bodies in [["b", "s", "s~nut~1"], ["s", "s~nut~1", "b"]] {
            let mirror = Feature(id: "m", name: "m", .mirror(MirrorFeature(bodies: bodies, plane: .yz, operation: .newBody)))
            let r = try Base.regen(made + [mirror])
            #expect(Base.close(try #require(r.body("m")).volume, open), "the copy's hole is open")
            #expect(Set(r.bodies.map(\.id)) == ["b", "s", "s~nut~1", "m", "m~s~1", "m~s~nut~1~1"])
            #expect(r.boltBodies == ["s", "s~nut~1", "m~s~1", "m~s~nut~1~1"])
            for (copy, of) in [("m~s~1", "s"), ("m~s~nut~1~1", "s~nut~1")] {
                let a = try #require(r.body(copy)), b = try #require(r.body(of))
                let there = try #require(a.bounds), here = try #require(b.bounds)
                #expect(Base.close(a.volume, b.volume) && abs(there.min.x + here.max.x) < 0.01, "\(copy) is on the other side")
            }
        }
        let pattern = Feature(id: "p", name: "p", .pattern(PatternFeature(kind: .linear, bodies: ["b", "s"], axis: .x, count: "3", spacing: "50 mm", operation: .newBody)))
        let r = try Base.regen(made + [pattern])
        #expect(Base.close(try #require(r.body("p")).volume, 2 * open))
        #expect(r.bodies.map(\.id) == ["b", "s", "s~nut~1", "p", "p~s~1", "p~s~2"])
    }

    /// A block with a bought bearing against its underside, 5 thick with a 3 mm hole (`solid`: none), and below that another block.
    static func bearing(solid: Bool = false, below: Bool = false, _ change: @escaping (inout BoltFeature) -> Void) throws -> RegenResult {
        func plane(_ id: FeatureID, _ z: Double) -> Feature { Feature(id: id, name: id, .plane(PlaneFeature(base: .xy, offset: "\(z) mm"))) }
        var doc = CADDocument()
        doc.features = [block(10), plane("p", -5), Base.box("ring", on: .plane("p"), "16 mm", "16 mm", "5 mm")]
        if !solid {
            doc.features.append(Feature(id: "bore", name: "bore", .hole(HoleFeature(face: FaceRef(body: "ring", face: "ring.top"), u: "8 mm", v: "8 mm", diameter: "3 mm", depth: nil))))
        }
        if below { doc.features += [plane("q", -15), Base.box("c", on: .plane("q"), "40 mm", "40 mm", "10 mm")] }
        doc.features.append(bolt(change))
        doc.referenceBodies = ["ring"]
        let r = Regenerator.regenerate(doc)
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(close(try #require(r.body("ring")).volume, 1280 - (solid ? 0 : area(3) * 5)), "what is bought is not drilled")
        return r
    }

    static func close(_ a: Double, _ b: Double) -> Bool { Base.close(a, b) }

    @Test func aBoltGoesThroughABearingItFits() throws {
        // The nut goes on under the bearing, not in it.
        let r = try Self.bearing { $0.nut = .surface }
        #expect(Base.close(try Self.z(r, "s~nut~1").hi, -5))
        #expect(Base.close(try #require(r.body("b")).volume, 16000 - Self.area(3.4) * 10))
        // The part on the other side of the bearing is held too, without having to say how long the bolt is.
        let through = try Self.bearing(below: true) { $0.nut = .surface }
        #expect(Base.close(try Self.z(through, "s~nut~1").hi, -15))
        #expect(Base.close(try #require(through.body("c")).volume, 16000 - Self.area(3.4) * 10))
        // A nut's pocket goes in the last printed part, never in a bearing.
        let pocket = try Self.bearing { $0.nut = .hexPocket }
        #expect(Base.close(try Self.z(pocket, "s~nut~1").lo, 0.3))
        // Something solid, there to see that it fits, is still no part of it.
        let solid = try Self.bearing(solid: true) { $0.nut = .surface }
        #expect(Base.close(try Self.z(solid, "s~nut~1").hi, 0))
    }

    @Test func aTypedLengthLeavesAPartBeyondTheTipAlone() throws {
        // Half a millimetre below the block turns another part. A 10 mm bolt ends in the block: its nut goes there.
        let parts = [Self.block(10), Feature(id: "p", name: "p", .plane(PlaneFeature(base: .xy, offset: "-10.5 mm"))),
                     Base.box("c", on: .plane("p"), "40 mm", "40 mm", "10 mm")]
        let r = try Base.regen(parts + [Self.bolt { $0.nut = .hexPocket; $0.length = "10 mm" }])
        #expect(Base.close(try #require(r.body("c")).volume, 16000), "the part under it stays whole")
        #expect(Base.close(try Self.z(r, "s~nut~1").lo, 0.3))
    }

    /// A 10 mm cap (if any) on a bar 130 long, with another part against the bar's far end.
    static func longBar(cap: Bool) -> [Feature] {
        func plane(_ id: FeatureID, _ z: Double) -> Feature { Feature(id: id, name: id, .plane(PlaneFeature(base: .xy, offset: "\(z) mm"))) }
        return [block(130, id: cap ? "bar" : "b"), plane("p", -10), Base.box("far", on: .plane("p"), "40 mm", "40 mm", "10 mm")]
            + (cap ? [plane("q", 130), Base.box("b", on: .plane("q"), "40 mm", "40 mm", "10 mm")] : [])
    }

    /// A screw into the end of a long part stops in it. It took the part against the far end for the one to hold in: the bar got a 4.5 mm
    /// hole right through, and the screw held nothing.
    @Test(arguments: [true, false], ["20 mm", nil]) func aScrewIntoALongPartStopsInIt(cap: Bool, length: String?) throws {
        let r = try Base.regen(Self.longBar(cap: cap) + [Self.bolt { $0.size = "M4"; $0.hold = .plastic; $0.length = length }])
        #expect(Base.close(try #require(r.body("far")).volume, 16000), "the far part stays whole")
        let info = try #require(r.bolts["s"]), size = try #require(BoltSize.all.first { $0.name == "M4" })
        #expect(info.length <= 25)
        let deep = info.length + 1 - (cap ? 10 : 0)
        #expect(Base.close(try #require(r.body(cap ? "bar" : "b")).volume, 208_000 - Self.area(size.pilot) * deep), "a pilot hole 1 mm deeper than the screw, no more")
        if cap { #expect(Base.close(try #require(r.body("b")).volume, 16000 - Self.area(size.clearance) * 10)) }
        #expect((info.note == nil) == cap, "on the bar alone it joins nothing, which is said: \(info.note ?? "")")
    }

    @Test func aScrewTooShortForItsLidIsStillMeantForTheBox() throws {
        // 4 mm into a 4 mm lid is no hold: the lid keeps its wide hole, and the check says that the screw is too short.
        let fits = BoltCheck.run(try Base.regen(Self.lidAndBox + [Self.bolt(on: "lid") { $0.hold = .plastic; $0.length = "4 mm" }]))
        #expect(fits.first?.issues.map(\.code) == [.short], "\(fits)")
    }

    @Test func aTooLongJobSaysSo() throws {
        let r = try Base.regen([Self.block(60), Self.bolt { $0.nut = .surface }])
        #expect(r.bolts["s"]?.length == 30 && r.bolts["s"]?.note?.contains("too short") == true)
    }
}

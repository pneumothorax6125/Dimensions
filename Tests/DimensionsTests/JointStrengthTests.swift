// Parts that hang together by pins, stops, bolts and threads, and loads that turn, squeeze or go by a distance, each against statics or a
// textbook formula.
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

@Suite struct JointStrengthTests {
    typealias Help = StressRunTests

    static func rod(_ id: String, _ diameter: Double, from: SIMD3<Double>, along: SIMD3<Double>, _ length: Double) throws -> KBody {
        let across = abs(along.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3(0, 1, 0)
        return try KBody.primitive(.cylinder(diameter: diameter, height: length), on: Frame(origin: from, normal: along, xAxis: across), featureID: id)
    }

    /// A bar 100 × 10 × 10 with a 6.4 mm hole at x = 10, on a 6 mm pin held at both ends, its far end over a block at `stop` below it.
    static func hinge(stop: Double?) throws -> (bodies: [(body: BodyResult, filament: String?)], setup: StressSetup) {
        let bar = try Help.block("bar", SIMD3(100, 10, 10), at: SIMD3(50, 0, 0)).body.boolean(rod("hole", 6.4, from: SIMD3(10, -10, 5), along: SIMD3(0, 1, 0), 20), SK_CUT)
        let barBody = BodyResult(id: "bar", name: "Bar", body: bar)
        let pin = BodyResult(id: "pin", name: "Pin", body: try rod("pin", 6, from: SIMD3(10, -8, 5), along: SIMD3(0, 1, 0), 16))
        var bodies = [barBody, pin]
        var held = [try Help.face(pin) { $0.y < -8 + 1e-4 }, try Help.face(pin) { $0.y > 8 - 1e-4 }]
        if let stop {
            let block = try Help.block("stop", SIMD3(10, 10, 20), at: SIMD3(95, 0, -20 - stop))
            bodies.append(block)
            held.append(try Help.face(block) { $0.z < -20 - stop + 1e-4 })
        }
        var setup = StressSetup(body: "bar", held: held,
                                pushes: [StressPush(faces: [try Help.face(barBody) { $0.z > 10 - 1e-4 }], amount: 10, unit: .newtons, direction: .down)])
        setup.size = .coarse
        return (bodies.map { ($0, nil) }, setup)
    }

    /// Statics: 10 N over the bar's whole top acts at x = 50, 40 mm from the pin; the stop answers 80 to 90 mm from it (a bar that bends
    /// leans on its near edge), so it takes 4.4 to 5 N and the pin the rest. Glued on, as every joint once was, the stop took nearly all.
    @Test(arguments: [0.0, 0.2]) func aHingedBarIsSharedByItsPinAndItsStop(gap: Double) throws {
        let (bodies, setup) = try Self.hinge(stop: gap)
        let o = try StressRun.run(setup, bodies: bodies)
        let pin = o.parts.first { $0.id == "pin" }?.carried?.z ?? 0, stop = o.parts.first { $0.id == "stop" }?.carried?.z ?? 0
        print("VERIFY hinged bar, gap \(gap): pin \(pin) N, stop \(stop) N (hand 5 to 5.6 and 4.4 to 5)")
        #expect(abs(pin + stop - 10) < 0.05)
        #expect(stop > 4.3 && stop < 5.1, "\(stop)")
        #expect(o.jointed)
    }

    /// The same bar turned by as little as a rounding error, as a part that was tilted into place is: its stop was taken for a joint that
    /// holds nothing, and the bar for one that swings.
    @Test(arguments: [5e-8, -5e-8]) func aRoundingErrorInTheTiltChangesNothing(angle: Double) throws {
        let (bodies, setup) = try Self.hinge(stop: 0.2)
        let tilted = try bodies.map { b in
            (body: BodyResult(id: b.body.id, name: b.body.name, body: try b.body.body.rotated(about: .zero, axis: SIMD3(0, 1, 0), angle: angle)), filament: b.filament)
        }
        let o = try StressRun.run(setup, bodies: tilted)
        let stop = o.parts.first { $0.id == "stop" }?.carried?.z ?? 0
        #expect(stop > 4.3 && stop < 5.1, "\(stop)")
    }

    /// With nothing under its end the bar swings down, and so it does off its stop when lifted.
    @Test func aBarFreeToSwingIsRefused() throws {
        let (bodies, setup) = try Self.hinge(stop: nil)
        #expect(throws: StressError.swings("Bar")) { try StressRun.run(setup, bodies: bodies) }
        var (more, lifted) = try Self.hinge(stop: 0.2)
        lifted.pushes[0].direction = .up
        more = more.map { $0 }
        #expect(throws: StressError.swings("Bar")) { try StressRun.run(lifted, bodies: more) }
    }

    /// A long bar that bends a lot, with a strip pinned along it that slides on it as it does: the traces of hold between them add up to a
    /// few parts in a hundred of the load, and the lamp that hung together like this was said to swing.
    @Test func aPartThatBendsALotDoesNotSwing() throws {
        let long = 500.0
        var bar = try Help.block("bar", SIMD3(long, 10, 4), at: SIMD3(long / 2, 0, 0)).body
        var strip = try Help.block("strip", SIMD3(long - 20, 10, 2), at: SIMD3(long / 2 + 10, 0, 4)).body
        var pins: [BodyResult] = []
        for (k, x) in [60.0, 250, 440].enumerated() {
            let hole = try Self.rod("hole\(k)", 5.2, from: SIMD3(x, 0, -5), along: SIMD3(0, 0, 1), 20)
            bar = try bar.boolean(hole, SK_CUT)
            strip = try strip.boolean(hole, SK_CUT)
            pins.append(BodyResult(id: "pin\(k)", name: "Pin", body: try Self.rod("pin\(k)", 5, from: SIMD3(x, 0, 0), along: SIMD3(0, 0, 1), 6)))
        }
        let barBody = BodyResult(id: "bar", name: "Bar", body: bar)
        var setup = StressSetup(body: "bar", held: [try Help.face(barBody) { $0.x < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(barBody) { $0.x > long - 1e-4 }], amount: 1, unit: .newtons, direction: .down)])
        setup.size = .coarse
        let o = try StressRun.run(setup, bodies: ([barBody, BodyResult(id: "strip", name: "Strip", body: strip)] + pins).map { ($0, nil) })
        print("VERIFY strip on a bending bar moves \(o.result.maxDisplacement) mm")
        #expect(o.result.maxDisplacement > 5 && o.result.maxDisplacement < 500)
    }

    /// A bolt and its nut on the end of a bar, out past the load: they tilt with the bar and carry nothing. Tied across the clearance of
    /// their thread as if there were none, they were forced against each other by the tilt alone, to 3200 MPa on a lamp with 1 kg on it.
    @Test func aNutThatOnlyTiltsIsNotStressed() throws {
        let hole = try Self.rod("hole", 4.5, from: SIMD3(280, 0, -5), along: SIMD3(0, 0, 1), 20)
        let left = try Help.block("left", SIMD3(150, 14, 6), at: SIMD3(75, 0, 0)).body, right = try Help.block("right", SIMD3(150, 14, 6), at: SIMD3(225, 0, 0)).body
        let bar = BodyResult(id: "bar", name: "Bar", body: try left.boolean(right, SK_FUSE).boolean(hole, SK_CUT))
        let step = try Help.block("step", SIMD3(10, 14, 6), at: SIMD3(150, 0, 6))
        let loaded = BodyResult(id: "bar", name: "Bar", body: try bar.body.boolean(step.body, SK_FUSE))
        let bolt = BodyResult(id: "bolt", name: "Bolt", body: try Self.rod("bolt", 4, from: SIMD3(280, 0, -4), along: SIMD3(0, 0, 1), 14)
            .boolean(Self.rod("head", 7, from: SIMD3(280, 0, 6), along: SIMD3(0, 0, 1), 4), SK_FUSE))
        let nut = BodyResult(id: "nut", name: "Nut", body: try Self.rod("nut", 7, from: SIMD3(280, 0, -3), along: SIMD3(0, 0, 1), 3)
            .boolean(Self.rod("bore", 4.1, from: SIMD3(280, 0, -5), along: SIMD3(0, 0, 1), 8), SK_CUT))
        var setup = StressSetup(body: "bar", held: [try Help.face(loaded) { $0.x < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(loaded) { $0.z > 12 - 1e-4 }], amount: 10, unit: .newtons, direction: .down)])
        setup.size = .coarse
        let o = try StressRun.run(setup, bodies: [loaded, bolt, nut].map { ($0, nil) }, bought: ["bolt", "nut"])
        func most(_ id: String) -> Double { o.parts.first { $0.id == id }?.nodes.reduce(0) { max($0, o.result.nodeStress[$1].vonMises) } ?? .infinity }
        print("VERIFY nut past the load: bar \(most("bar")) MPa, bolt \(most("bolt")), nut \(most("nut")), moves \(o.result.maxDisplacement) mm")
        #expect(most("bolt") < 1 && most("nut") < 1)
    }

    /// A lamp's elbow: a tongue in a fork with 0.2 mm on each side, and a steel bolt with its nut done up through both. The bolt squeezes the
    /// fork onto the tongue, so the arm holds; left as a plain pin, it was free to swing.
    @Test func aTightBoltThroughAForkHoldsItsTongue() throws {
        let hole = try Self.rod("hole", 6.5, from: SIMD3(50, -20, 10), along: SIMD3(0, 1, 0), 40)
        let fork = try Help.block("fork", SIMD3(60, 22.4, 20), at: SIMD3(30, 0, 0)).body
            .boolean(Help.block("room", SIMD3(25, 10.4, 30), at: SIMD3(50, 0, -5)).body, SK_CUT).boolean(hole, SK_CUT)
        let tongue = try Help.block("tongue", SIMD3(100, 10, 19), at: SIMD3(92, 0, 0.5)).body.boolean(hole, SK_CUT)
        let bolt = try Self.rod("bolt", 6, from: SIMD3(50, -16, 10), along: SIMD3(0, 1, 0), 27.2)
            .boolean(Self.rod("head", 10, from: SIMD3(50, 11.2, 10), along: SIMD3(0, 1, 0), 5), SK_FUSE)
        let nut = try Self.rod("nut", 10, from: SIMD3(50, -16.2, 10), along: SIMD3(0, 1, 0), 5)
            .boolean(Self.rod("bore", 6.1, from: SIMD3(50, -20, 10), along: SIMD3(0, 1, 0), 10), SK_CUT)
        let bodies = [("fork", fork), ("tongue", tongue), ("bolt", bolt), ("nut", nut)].map { BodyResult(id: $0.0, name: $0.0, body: $0.1) }
        var setup = StressSetup(body: "tongue", held: [try Help.face(bodies[0]) { $0.x < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(bodies[1]) { $0.x > 142 - 1e-4 }], amount: 10, unit: .newtons, direction: .down)])
        setup.size = .coarse
        let o = try StressRun.run(setup, bodies: bodies.map { ($0, nil) }, bought: ["bolt", "nut"])
        print("VERIFY bolted fork moves \(o.result.maxDisplacement) mm, holds \(o.result.reaction.z) N")
        #expect(abs(o.result.reaction.z - 10) < 0.1 && o.result.maxDisplacement < 2)
        // Without its nut and head on the fork it is a plain pin, and the arm swings.
        let pin = BodyResult(id: "bolt", name: "bolt", body: try Self.rod("bolt", 6, from: SIMD3(50, -11, 10), along: SIMD3(0, 1, 0), 22))
        #expect(throws: StressError.self) { try StressRun.run(setup, bodies: [bodies[0], bodies[1], pin].map { ($0, nil) }, bought: ["bolt"]) }
    }

    /// Two plates bolted together and the upper one pulled up: the bolt and its nut squeeze them, so nothing comes apart. Without the nut
    /// the upper plate comes off with the bolt in it, and that is still said.
    @Test(arguments: [true, false]) func whatATightBoltSqueezesIsNotPulledApart(nutted: Bool) throws {
        let up = SIMD3<Double>(0, 0, 1)
        let hole = try Self.rod("hole", 5.4, from: SIMD3(0, 0, -5), along: up, 30)
        let lower = BodyResult(id: "lower", name: "Lower", body: try Help.block("lower", SIMD3(60, 20, 5), at: .zero).body.boolean(hole, SK_CUT))
        let upper = BodyResult(id: "upper", name: "Upper", body: try Help.block("upper", SIMD3(20, 20, 5), at: SIMD3(0, 0, 5)).body.boolean(hole, SK_CUT))
        let bolt = BodyResult(id: "bolt", name: "Bolt", body: try Self.rod("bolt", 5, from: SIMD3(0, 0, -4), along: up, 14)
            .boolean(Self.rod("head", 9, from: SIMD3(0, 0, 10), along: up, 4), SK_FUSE))
        let nut = BodyResult(id: "nut", name: "Nut", body: try Self.rod("nut", 9, from: SIMD3(0, 0, -4), along: up, 4)
            .boolean(Self.rod("bore", 5.1, from: SIMD3(0, 0, -6), along: up, 8), SK_CUT))
        var setup = StressSetup(body: "lower", held: [try Help.face(lower) { $0.x < -30 + 1e-4 }, try Help.face(lower) { $0.x > 30 - 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(upper) { $0.x > 10 - 1e-4 }], amount: 50, unit: .newtons, direction: .up)])
        setup.size = .coarse
        let bodies = nutted ? [lower, upper, bolt, nut] : [lower, upper, bolt]
        let o = try StressRun.run(setup, bodies: bodies.map { ($0, nil) }, bought: ["bolt", "nut"])
        print("VERIFY bolted plates, nut \(nutted): \(o.pulledApart.map { "\($0.a)–\($0.b) \($0.newtons) N" })")
        #expect(o.pulledApart.isEmpty == nutted)
    }

    /// A loose ring on a beam carries nothing and never quite settles against it while the beam bends: the vise that carried its jaw and
    /// screw like this was refused, though all of its load went straight to the hold.
    @Test(arguments: [35.0, 50, 60, 70, 80]) func aLooseRiderDoesNotStopTheTest(at x: Double) throws {
        // A small vise: a base with a post at each end and a slot along it, a jaw with a tongue in the slot, and a rod out of one post that
        // ends in the jaw. The other post is pushed away.
        let base = try Help.block("frame", SIMD3(140, 50, 16), at: SIMD3(70, 0, 0)).body
            .boolean(Help.block("post1", SIMD3(20, 50, 36), at: SIMD3(130, 0, 15)).body, SK_FUSE)
            .boolean(Help.block("post2", SIMD3(15, 50, 36), at: SIMD3(7.5, 0, 15)).body, SK_FUSE)
            .boolean(Help.block("slot", SIMD3(105, 12.6, 8), at: SIMD3(67.5, 0, 10)).body, SK_CUT)
        let jaw = try Help.block("jaw", SIMD3(25, 50, 34), at: SIMD3(x, 0, 16.3)).body
            .boolean(Help.block("tongue", SIMD3(25, 12, 8), at: SIMD3(x, 0, 10.3)).body, SK_FUSE)
            .boolean(Self.rod("bore", 12.6, from: SIMD3(x - 3, 0, 36), along: SIMD3(1, 0, 0), 20), SK_CUT)
        let frame = BodyResult(id: "frame", name: "Frame", body: base)
        let rod = BodyResult(id: "rod", name: "Rod", body: try Self.rod("rod", 12, from: SIMD3(x - 2.7, 0, 36), along: SIMD3(1, 0, 0), 122.7 - x))
        var setup = StressSetup(body: "frame", held: [try Help.face(frame) { $0.x > 140 - 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(frame) { $0.x > 15 - 1e-4 && $0.x < 15 + 1e-4 }], amount: 500, unit: .newtons, direction: .intoFace)])
        setup.size = .coarse
        let o = try StressRun.run(setup, bodies: [frame, BodyResult(id: "jaw", name: "Jaw", body: jaw), rod].map { ($0, nil) }, fill: PrintFill(nil))
        print("VERIFY loose riders: moves \(o.result.maxDisplacement) mm, holds \(o.result.reaction)")
        #expect(abs(o.result.reaction.x - 500) < 5)
    }

    /// 1 N·m on the end of a 10 mm shaft held at the other: τ = 16 T / π d³ = 5.09 MPa at its skin, 8.8 MPa von Mises.
    @Test func aTurnedShaftIsShearedAsTheFormulaSays() throws {
        let body = BodyResult(id: "shaft", name: "Shaft", body: try Self.rod("shaft", 10, from: .zero, along: SIMD3(0, 0, 1), 60)
            .boolean(Self.rod("grip", 14, from: SIMD3(0, 0, 60), along: SIMD3(0, 0, 1), 15), SK_FUSE))
        let end = try Help.face(body) { $0.z < 1e-4 }
        let m = try body.body.tessellate()
        let grip = try #require(m.faceNames.first { (try? body.body.faceCylinder($0))?.radius == 7 })
        for (direction, sign) in [(StressPush.Direction.turn, 1.0), (.turnBack, -1.0)] {
            var push = StressPush(faces: [FaceRef(body: "shaft", face: grip)], amount: 1, unit: .newtons, direction: .down)
            push.aim(direction)
            #expect(push.unit == .newtonMeters)
            let o = try StressRun.run(StressSetup(body: "shaft", held: [end], pushes: [push], size: .fine), bodies: [(body, nil)])
            #expect(simd_length(o.result.applied) < 1e-6, "a turn pushes nowhere")
            #expect(abs(o.result.holdMoments[0].z + sign * 1000) < 5, "\(o.result.holdMoments)")
            let skin = o.mesh.nodes.indices.filter { abs(o.mesh.nodes[$0].z - 15) < 5 && simd_length(SIMD2(o.mesh.nodes[$0].x, o.mesh.nodes[$0].y)) > 4.9 }
                .map { o.result.nodeStress[$0].vonMises }
            let mean = skin.reduce(0, +) / Double(max(skin.count, 1))
            print("VERIFY turned shaft: \(mean) MPa at the skin near the hold (hand 8.8)")
            #expect(mean > 7.5 && mean < 10, "\(mean)")
        }
        #expect(throws: StressError.nothingToTurn) {
            let block = try Help.block("a", SIMD3(20, 20, 20), at: .zero)
            var push = StressPush(faces: [try Help.face(block) { $0.z > 20 - 1e-4 }], amount: 1, unit: .newtons, direction: .turn)
            push.aim(.turn)
            _ = try StressRun.run(StressSetup(body: "a", held: [try Help.face(block) { $0.z < 1e-4 }], pushes: [push], size: .coarse), bodies: [(block, nil)])
        }
    }

    /// A clip 50 × 10 × 2 bent 3 mm at its tip: 3 E I δ / L³ = 1.24 N (E 2580), and 3 E t δ / 2 L² = 9.3 MPa at its root.
    @Test func aClipIsBentByADistance() throws {
        let clip = try Help.block("clip", SIMD3(50, 10, 2), at: SIMD3(25, 0, 0))
        // The load on a face of its own at the tip.
        let tip = try Help.face(clip) { $0.x > 50 - 1e-4 }
        var setup = StressSetup(body: "clip", held: [try Help.face(clip) { $0.x < 1e-4 }],
                                pushes: [StressPush(faces: [tip], amount: 3, unit: .millimeters, direction: .down)])
        let o = try StressRun.run(setup, bodies: [(clip, nil)])
        let force = try #require(o.neededForce)
        print("VERIFY clip bent 3 mm: \(force) N (hand 1.24), bend \(o.result.maxDisplacement)")
        #expect(abs(force / 1.24 - 1) < 0.05)
        #expect(abs(o.result.maxDisplacement - 3) < 0.05)
        let near = o.mesh.nodes.indices.filter { abs(o.mesh.nodes[$0].x - 5) < 1 && o.mesh.nodes[$0].z > 1.99 }.map { o.result.nodeStress[$0].xx }
        #expect(abs((near.max() ?? 0) / (9.3 * 0.9) - 1) < 0.12, "\(near.max() ?? 0), hand 8.4 at 45 mm from the tip")
        setup.ownWeight = true
        #expect(throws: StressError.distanceNotAlone) { try StressRun.run(setup, bodies: [(clip, nil)]) }
    }

    /// 100 N of a clamp on both ends of a 20 × 20 × 40 block with nothing fixed: 0.25 MPa all through, 0.0039 mm shorter.
    @Test func aSqueezedBlockNeedsNothingFixed() throws {
        let block = try Help.block("a", SIMD3(20, 20, 40), at: .zero)
        let ends = [try Help.face(block) { $0.z < 1e-4 }, try Help.face(block) { $0.z > 40 - 1e-4 }]
        for onDesk in [false, true] {
            let setup = StressSetup(body: "a", held: [], pushes: [StressPush(faces: ends, amount: 100, unit: .newtons, direction: .squeeze)], size: .coarse)
            let o = try StressRun.run(setup, bodies: [(block, nil)], onDesk: onDesk)
            #expect(o.balanced)
            let z = o.result.nodeStress.map(\.zz)
            #expect(abs(z.min()! + 0.25) < 0.01 && abs(z.max()! + 0.25) < 0.01, "\(z.min()!) \(z.max()!)")
            #expect(simd_length(o.result.reaction) < 1e-3, "nothing is needed to hold it")
        }
        // One end alone pushes it away.
        let one = StressSetup(body: "a", held: [], pushes: [StressPush(faces: [ends[1]], amount: 100, unit: .newtons, direction: .squeeze)], size: .coarse)
        #expect(throws: StressError.notHeld) { try StressRun.run(one, bodies: [(block, nil)]) }
    }

    /// Two boxes one above the other with 2 mm of air between: the upper one can't stand there.
    @Test func aPartInMidAirIsNotOnTheDesk() throws {
        let base = try Help.block("base", SIMD3(40, 40, 10), at: .zero), head = try Help.block("head", SIMD3(20, 20, 10), at: SIMD3(0, 0, 12))
        let setup = StressSetup(body: "head", held: [try Help.face(head) { $0.z < 12 + 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(head) { $0.z > 22 - 1e-4 }], amount: 1, unit: .kilograms, direction: .down)], size: .coarse)
        #expect(throws: StressError.midAir("Head", "Base")) { try StressRun.run(setup, bodies: [(base, nil), (head, nil)], onDesk: true) }
    }

    /// Bolted through: the head 60 mm out on an arm carries 1 kg to a base that stands on the desk, and so the lot is weighed for tipping.
    @Test func aBoltJoinsTwoPartsAndIsSteel() throws {
        let across = SIMD3<Double>(0, 0, 1)
        let hole = try Self.rod("h", 5.4, from: SIMD3(0, 0, -1), along: across, 40)
        let base = BodyResult(id: "base", name: "Base", body: try Help.block("base", SIMD3(40, 40, 10), at: .zero).body.boolean(hole, SK_CUT))
        let arm = BodyResult(id: "arm", name: "Arm", body: try Help.block("arm", SIMD3(100, 20, 8), at: SIMD3(35, 0, 10.2)).body.boolean(hole, SK_CUT))
        let bolt = BodyResult(id: "bolt", name: "M5 bolt", body: try Self.rod("bolt", 5, from: SIMD3(0, 0, 0), along: across, 18.2)
            .boolean(Self.rod("bolthead", 9, from: SIMD3(0, 0, 18.2), along: across, 4), SK_FUSE))
        let nut = BodyResult(id: "nut", name: "M5 nut", body: try Self.rod("nut", 9, from: SIMD3(0, 0, 0), along: across, -0.0 + 4)
            .translated(SIMD3(0, 0, -4)).boolean(Self.rod("nuthole", 5, from: SIMD3(0, 0, -5), along: across, 6), SK_CUT))
        _ = nut
        let load = try Help.face(arm) { $0.x > 85 - 1e-4 }
        let setup = StressSetup(body: "arm", held: [try Help.face(base) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [load], amount: 5, unit: .newtons, direction: .down)], size: .coarse)
        let o = try StressRun.run(setup, bodies: [(base, nil), (arm, nil), (bolt, nil)], bought: ["bolt"])
        #expect(Set(o.parts.map(\.id)) == ["base", "arm", "bolt"])
        #expect(o.steel == ["M5 bolt"])
        #expect(o.parts.first { $0.id == "bolt" }?.material.youngsModulus == 210_000)
        #expect(abs((o.parts.first { $0.id == "base" }?.carried?.z ?? 0) - 5) < 0.05)
    }

    /// Two legs on their edges: no flat face touches the desk, and it stands.
    @Test func aPartStandsOnTwoEdges() throws {
        // A bridge whose feet are cut to a slant, so each stands on one edge.
        let slab = try Help.block("a", SIMD3(80, 30, 10), at: SIMD3(0, 0, 20)).body
        func wedge(_ x: Double) throws -> KBody {
            let s = try KSketch(frame: Frame(origin: SIMD3(0, 15, 0), normal: SIMD3(0, -1, 0), xAxis: SIMD3(1, 0, 0)))
            let inward = x < 0 ? 1.0 : -1.0
            let p = [SIMD2(x, 0), SIMD2(x + 12 * inward, 6), SIMD2(x + 12 * inward, 21), SIMD2(x, 21)]
            for i in p.indices { try s.addLine("w\(x)l\(i)", p[i], p[(i + 1) % 4]) }
            return try KBody.extrude([s.profile(try s.buildRegions()[0].index)], direction: SIMD3(0, -1, 0), distance: 30, featureID: "w\(x)")
        }
        let body = BodyResult(id: "a", name: "Bridge", body: try slab.boolean(wedge(-40), SK_FUSE).boolean(wedge(40), SK_FUSE))
        let mesh = try body.body.tessellate()
        #expect(DeskHold.faces([("a", mesh)], down: SIMD3(0, 0, -1)).isEmpty)
        #expect(DeskHold.standsOnEdges([mesh], down: SIMD3(0, 0, -1)))
        #expect(!DeskHold.standsOnEdges([try KBody.primitive(.sphere(diameter: 40), on: .xy, featureID: "s").tessellate()], down: SIMD3(0, 0, -1)))
        let setup = StressSetup(body: "a", held: [], pushes: [StressPush(faces: [try Help.face(body) { $0.z > 30 - 1e-4 }], amount: 20, unit: .newtons, direction: .down)],
                                size: .coarse)
        let o = try StressRun.run(setup, bodies: [(body, nil)], onDesk: true)
        #expect(abs(o.result.reaction.z - 20) < 0.05)
        #expect(o.deskRoom == nil, "wide legs don't tip: \(String(describing: o.deskRoom))")
    }

    /// The flat ends of a swept thread face to face are not a screw in its nut.
    @Test func onlyAThreadsSidesHold() {
        #expect(StressRun.isFlank("t.side.c1", of: ["t"]))
        for name in ["t.start", "t.end", "t.outside.side", "x.side"] { #expect(!StressRun.isFlank(name, of: ["t"]), "\(name)") }
    }

    /// A real M16 × 2 thread is far too fine to mesh: it is tested as a rod at its root in a hole at its major diameter, screwed fast.
    @Test func aModeledThreadIsTestedAsARodAtItsRoot() throws {
        var d = CADDocument()
        d.bodyNames = ["rod": "Rod", "block": "Block"]
        func cylinder(_ id: String, _ diameter: String, _ height: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: height, diameter: diameter, operation: .newBody)))
        }
        d.features = [cylinder("rod", "16 mm", "60 mm"),
                      Feature(id: "block", name: "block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "20 mm", operation: .newBody)))]
        var built = Regenerator.regenerate(d)
        #expect(built.errors.isEmpty, "\(built.errors)")
        let side = try #require(built.bodies[0].body.faceNames.first { (try? built.bodies[0].body.faceCylinder($0)) != nil })
        let hole = PrimitiveFeature(kind: .cylinder, plane: .xy, height: "20 mm", diameter: "14 mm", operation: .cut, target: "block")
        d.features.append(Feature(id: "bore", name: "bore", .primitive(hole)))
        built = Regenerator.regenerate(d)
        let block = try #require(built.bodies.first { $0.id == "block" })
        let bore = try #require(block.body.faceNames.first { (try? block.body.faceCylinder($0))?.isHole == true })
        d.features.append(Feature(id: "t1", name: "t1", .thread(ThreadFeature(face: FaceRef(body: "rod", face: side), size: "M16x2"))))
        d.features.append(Feature(id: "t2", name: "t2", .thread(ThreadFeature(face: FaceRef(body: "block", face: bore), size: "M16x2"))))
        let plain = Regenerator.regenerate(try #require(StressRun.straightThreads(d)))
        #expect(plain.errors.isEmpty, "\(plain.errors)")
        let root = plain.bodies.first { $0.id == "rod" }!
        let radius = root.body.faceNames.compactMap { try? root.body.faceCylinder($0) }.map(\.radius).min()
        #expect(abs((radius ?? 0) - 6.773) < 0.01, "\(String(describing: radius))")
        let nut = plain.bodies.first { $0.id == "block" }!
        #expect(abs((nut.body.faceNames.compactMap { try? nut.body.faceCylinder($0) }.map(\.radius).max() ?? 0) - 8) < 0.01)

        let real = Regenerator.regenerate(d)
        let rodTop = try Help.face(root) { $0.z > 60 - 1e-4 }, under = try Help.face(nut) { abs(abs($0.x) - 20) < 1e-4 && $0.x > 0 }
        let setup = StressSetup(body: "rod", held: [under], pushes: [StressPush(faces: [rodTop], amount: 100, unit: .newtons, direction: .up)], size: .coarse)
        let o = try StressRun.run(setup, document: d, bodies: real.bodies.map { ($0, nil) })
        #expect(o.threadsStraight)
        #expect(abs(simd_length(o.parts.first { $0.id == "block" }?.carried ?? .zero) - 100) < 1)
        // Pulled, the rod's root carries 100 N over 144 mm²: 0.69 MPa.
        let middle = o.mesh.nodes.indices.filter { abs(o.mesh.nodes[$0].z - 42) < 4 }.map { o.result.nodeStress[$0].zz }
        let mean = middle.reduce(0, +) / Double(max(middle.count, 1))
        #expect(abs(mean / 0.694 - 1) < 0.08, "\(mean)")
    }
}

@MainActor @Suite struct HiddenAndBoughtTests {
    /// A hidden cover glued on the tested block stays out of the test, and the result says so.
    @Test func aHiddenBodyIsLeftOutAndNamed() async throws {
        func box(_ id: String, u: String, height: String) -> Feature {
            Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, height: height, operation: .newBody)))
        }
        var d = CADDocument()
        d.features = [box("a", u: "0 mm", height: "20 mm"), box("cover", u: "20 mm", height: "20 mm")]
        d.bodyNames = ["cover": "Cover"]
        let model = DocumentModel(document: d)
        model.printSettings = { BambuStudioProcess(name: "Solid", layerHeight: 0.2, lineWidth: 0.42, infill: 1) }
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.setWorkspace(.test)
        let m = model.meshes[0].mesh
        let top = (0..<m.triangleFace.count).first { t in (0..<3).allSatisfy { k in m.positions[Int(m.indices[3 * t + k]) * 3 + 2] > 20 - 1e-3 } }!
        model.click(PickID(body: 0, face: Int(m.triangleFace[top])), additive: false)
        model.pushOnSelectedFaces(amount: 2, unit: .kilograms, direction: .down)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        for hidden in [false, true] {
            model.setHidden(["cover"], hidden)
            model.runStressTest()
            await model.stressTask?.value
            let o = try #require(model.stressOutcome, "\(model.stressMessage ?? "")")
            #expect(o.parts.map(\.id) == (hidden ? ["a"] : ["a", "cover"]))
            #expect(o.leftOut == (hidden ? ["Cover"] : []))
        }
    }

    @Test func boughtPartsAreKnownByName() {
        var d = CADDocument()
        d.referenceBodies = ["1", "2", "3", "4"]
        #expect(d.isHardware("1", named: "608 bearing"))
        #expect(d.isHardware("2", named: "SteelRod2"))
        #expect(!d.isHardware("3", named: "Pencil"))
        #expect(!d.isHardware("4", named: "Spinner"))
        #expect(!d.isHardware("5", named: "Bolt cover"), "printed")
    }
}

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

    /// A see-saw on its pin with balanced weights: nothing sets its angle, and what a mesh rounds off once turned it by centimetres, up to a
    /// metre in a nutcracker's handles. It bends by hundredths of a millimetre, and its pin takes both weights.
    @Test func aBalancedSeesawStaysWhereItIs() throws {
        let bar = try Help.block("bar", SIMD3(100, 10, 10), at: SIMD3(50, 0, 0)).body.boolean(Self.rod("hole", 6.4, from: SIMD3(30, -10, 5), along: SIMD3(0, 1, 0), 20), SK_CUT)
        let barBody = BodyResult(id: "bar", name: "Bar", body: bar)
        let pin = BodyResult(id: "pin", name: "Pin", body: try Self.rod("pin", 6, from: SIMD3(30, -8, 5), along: SIMD3(0, 1, 0), 16))
        let top = try Help.face(barBody) { $0.z > 10 - 1e-4 }
        func weight(_ x: Double, _ n: Double) -> StressPush {
            var p = StressPush(faces: [top], amount: n, unit: .newtons, direction: .down)
            (p.spread, p.at, p.width) = (.spot, SIMD3(x, 0, 10), 4)
            return p
        }
        let setup = StressSetup(body: "bar", held: [try Help.face(pin) { $0.y < -8 + 1e-4 }, try Help.face(pin) { $0.y > 8 - 1e-4 }],
                                pushes: [weight(10, 35), weight(90, 35.0 / 3)], size: .coarse)
        let o = try StressRun.run(setup, bodies: [(barBody, nil), (pin, nil)])
        let onPin = o.forces.first { $0.onto != nil }?.newtons ?? []
        print("VERIFY see-saw moves \(o.result.maxDisplacement) mm, friction \(o.byFriction), on its pin \(onPin) N (hand 46.67)")
        #expect(o.result.maxDisplacement < 1 && !o.bendsTooFar && o.keptStill)
        #expect(onPin.count == 1 && abs(onPin[0] - 46.67) < 0.5)
        // Out of balance it swings, and is said to.
        var uneven = setup
        uneven.pushes[1].amount = 30
        #expect(throws: StressError.self) { try StressRun.run(uneven, bodies: [(barBody, nil), (pin, nil)]) }
    }

    /// The hinged bar with its far end over a roller across it at x = 90, `gap` below it, or in a shallow round notch of the roller's own size.
    /// Statics: 10 N at 40 mm from the pin, answered at 80 mm: 5 N each. A scissor lift's sleeves sit in their slots like this: glued there,
    /// they took the push its rod has to take, and with a little play in the slot they were not seen at all and the top was said to swing.
    @Test(arguments: [0.0, 0.2, -1.0]) func aBarOnARollerRestsOnIt(gap: Double) throws {
        var (bodies, setup) = try Self.hinge(stop: nil)
        let roller = BodyResult(id: "roller", name: "Roller", body: try Self.rod("roller", 10, from: SIMD3(90, -8, -5 - gap), along: SIMD3(0, 1, 0), 16))
        if gap < 0 {
            let notched = try bodies[0].body.body.boolean(Self.rod("notch", 10, from: SIMD3(90, -10, -5 - gap), along: SIMD3(0, 1, 0), 20), SK_CUT)
            bodies[0].body = BodyResult(id: "bar", name: "Bar", body: notched)
            setup.pushes[0].faces = [try Help.face(bodies[0].body) { $0.z > 10 - 1e-4 }]
        }
        bodies.append((roller, nil))
        setup.held += [try Help.face(roller) { $0.y < -8 + 1e-4 }, try Help.face(roller) { $0.y > 8 - 1e-4 }]
        let o = try StressRun.run(setup, bodies: bodies)
        let pin = o.parts.first { $0.id == "pin" }?.carried?.z ?? 0, on = o.parts.first { $0.id == "roller" }?.carried?.z ?? 0
        print("VERIFY bar on a roller, gap \(gap): pin \(pin) N, roller \(on) N (hand 5 and 5)")
        #expect(abs(pin + on - 10) < 0.05)
        // In the notch it may lean on either flank, 37° from upright, whose push goes through the roller's middle 9 mm under the pin: 400 N mm
        // over 80 ± 9 tan 37° mm, 4.67 to 5.46 N. Glued it took 5.64.
        #expect(gap < 0 ? on > 4.65 && on < 5.48 : on > 4.8 && on < 5.2, "\(on)")
    }

    /// A plate with a 608 pressed into it, an 8 mm steel shaft in that, and on the shaft a wheel with a tooth on each side: 10 N on the one
    /// tooth, a stop 0.2 mm off the other. `flush`: the wheel lies against the plate and the bearing's side, else it is 1 mm clear of them.
    static func bearing(flush: Bool, stop: Bool) throws -> (bodies: [(body: BodyResult, filament: String?)], setup: StressSetup) {
        let up = SIMD3<Double>(0, 0, 1), low = flush ? 7.0 : 8.0
        let plate = BodyResult(id: "plate", name: "Plate", body: try Help.block("plate", SIMD3(60, 60, 7), at: .zero).body
            .boolean(rod("seat", 22, from: SIMD3(0, 0, -1), along: up, 9), SK_CUT))
        let ring = BodyResult(id: "608", name: "608 bearing", body: try rod("608", 22, from: .zero, along: up, 7)
            .boolean(rod("bore", 8, from: SIMD3(0, 0, -1), along: up, 9), SK_CUT))
        let shaft = BodyResult(id: "shaft", name: "Shaft", body: try rod("shaft", 8, from: .zero, along: up, low + 10))
        let wheel = BodyResult(id: "wheel", name: "Wheel", body: try rod("wheel", 40, from: SIMD3(0, 0, low), along: up, 10)
            .boolean(Help.block("teeth", SIMD3(50, 10, 10), at: SIMD3(0, 0, low)).body, SK_FUSE)
            .boolean(rod("eye", 8, from: SIMD3(0, 0, low - 1), along: up, 12), SK_CUT))
        var bodies = [plate, ring, shaft, wheel]
        var held = [try Help.face(plate) { $0.x < -30 + 1e-4 }]
        if stop {
            // Clear of the plate, or it would be glued to that.
            let block = try Help.block("stop", SIMD3(1, 10, 8), at: SIMD3(-22.5, 10.2, low + 1))
            bodies.append(block)
            held.append(try Help.face(block) { $0.y > 15.2 - 1e-4 })
        }
        var setup = StressSetup(body: "wheel", held: held,
                                pushes: [StressPush(faces: [try Help.face(wheel) { $0.x > 15 && $0.y > 5 - 1e-4 }], amount: 10, unit: .newtons, direction: .minusY)])
        setup.size = .coarse
        return (bodies.map { ($0, nil) }, setup)
    }

    /// Statics: 10 N at 22.2 mm from the axis is answered 22 to 23 mm on the other side, 9.6 to 10.1 N, and the bearing carries both, 19.6 to
    /// 20.1 N. Glued to its bearing, the shaft held the wheel still: the stop got nearly nothing and the plate half of what it carries.
    @Test(arguments: [false, true]) func aShaftTurnsInItsBearing(flush: Bool) throws {
        let (bodies, setup) = try Self.bearing(flush: flush, stop: true)
        let o = try StressRun.run(setup, bodies: bodies, bought: ["608", "shaft"], bearings: ["608"])
        let plate = o.parts.first { $0.id == "plate" }?.carried?.y ?? 0, stop = o.parts.first { $0.id == "stop" }?.carried?.y ?? 0
        print("VERIFY shaft in a 608, flush \(flush): plate \(plate) N (hand 19.6 to 20.1), stop \(stop) N (hand -9.6 to -10.1)")
        #expect(abs(plate + stop - 10) < 0.05)
        #expect(stop < -9.5 && stop > -10.2, "\(stop)")
        // A steel ring that is no bearing holds its shaft, as a nut its bolt.
        guard !flush else { return }
        let ring = try StressRun.run(setup, bodies: bodies, bought: ["608", "shaft"]).parts.first { $0.id == "stop" }?.carried?.y ?? 0
        print("VERIFY the same ring as no bearing: stop \(ring) N")
        #expect(ring > -5, "\(ring)")
    }

    static func ball(_ id: String, _ diameter: Double, at: SIMD3<Double>) throws -> BodyResult {
        BodyResult(id: id, name: "Steel ball \(id)", body: try KBody.primitive(.sphere(diameter: diameter), on: Frame(origin: at, normal: SIMD3(0, 0, 1), xAxis: SIMD3(1, 0, 0)),
                                                                                featureID: id))
    }

    /// A plate lying on three balls, each on its own block: two at y = -15 and one at y = 20. 30 N over the whole plate acts at y = 0, so by
    /// statics the two take 60/7 = 8.57 N each and the third 90/7 = 12.86 N. The balls touch at a point, and were not seen at all.
    @Test(arguments: [6.0, 20]) func aPlateOnThreeBallsRestsOnEach(diameter: Double) throws {
        let places = [SIMD2(-20.0, -15.0), SIMD2(20, -15), SIMD2(0, 20)]
        let plate = try Help.block("plate", SIMD3(60, 60, 5), at: SIMD3(0, 0, diameter))
        var bodies = [plate], held: [FaceRef] = []
        for (k, p) in places.enumerated() {
            let block = try Help.block("block\(k)", SIMD3(10, 10, 10), at: SIMD3(p.x, p.y, -10))
            bodies += [block, try Self.ball("ball\(k)", diameter, at: SIMD3(p.x, p.y, diameter / 2))]
            held.append(try Help.face(block) { $0.z < -10 + 1e-4 })
        }
        let setup = StressSetup(body: "plate", held: held, pushes: [StressPush(faces: [try Help.face(plate) { $0.z > diameter + 5 - 1e-4 }], amount: 30, unit: .newtons,
                                                                               direction: .down)], size: .coarse)
        let o = try StressRun.run(setup, bodies: bodies.map { ($0, nil) }, bought: ["ball0", "ball1", "ball2"])
        let on = (0..<3).map { k in o.parts.first { $0.id == "block\(k)" }?.carried?.z ?? 0 }
        print("VERIFY plate on three \(diameter) mm balls: \(on) N (hand 8.57, 8.57, 12.86)")
        for (n, hand) in zip(on, [60.0 / 7, 60.0 / 7, 90.0 / 7]) { #expect(abs(n - hand) < 0.02 * hand, "\(on)") }
    }

    /// Two discs 80 mm across on eight 6 mm balls in round grooves 0.1 mm wider than the balls, 30 mm from the middle: 40 N on the upper disc's top,
    /// or on a peg on it `out` mm from the middle. `post`: a post through the middle also joins the two, as a carousel's rod does.
    static func turntable(peg out: Double?, post: Bool = false) throws -> (bodies: [(body: BodyResult, filament: String?)], setup: StressSetup, balls: Set<FeatureID>) {
        let up = SIMD3<Double>(0, 0, 1), across = SIMD3<Double>(1, 0, 0)
        func groove(_ z: Double) throws -> KBody { try KBody.primitive(.torus(diameter: 60, tube: 6.2), on: Frame(origin: SIMD3(0, 0, z), normal: up, xAxis: across), featureID: "groove") }
        let low = BodyResult(id: "low", name: "Low", body: try rod("low", 80, from: SIMD3(0, 0, -9), along: up, 8).boolean(groove(0.1), SK_CUT))
        var top = try rod("top", 80, from: SIMD3(0, 0, 1), along: up, 8).boolean(groove(-0.1), SK_CUT)
        if let out { top = try top.boolean(rod("peg", 6, from: SIMD3(out, 0, 8), along: up, 6), SK_FUSE) }
        let high = BodyResult(id: "high", name: "High", body: top)
        var bodies = [low, high]
        if post { bodies.append(BodyResult(id: "post", name: "Post", body: try rod("post", 6, from: SIMD3(0, 0, -1), along: up, 2))) }
        let balls = (0..<8).map { "ball\($0)" }
        for (k, id) in balls.enumerated() { bodies.append(try ball(id, 6, at: SIMD3(30 * cos(Double(k) * .pi / 4), 30 * sin(Double(k) * .pi / 4), 0))) }
        let above = out == nil ? 9.0 : 14.0
        let setup = StressSetup(body: "high", held: [try Help.face(low) { $0.z < -9 + 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(high) { $0.z > above - 1e-4 }], amount: 40, unit: .newtons, direction: .down)], size: .coarse)
        return (bodies.map { ($0, nil) }, setup, Set(balls))
    }

    /// The push of the balls on the upper disc, by ball.
    static func onBalls(_ o: StressOutcome, _ balls: Set<FeatureID>) -> [FeatureID: Double] {
        var out: [FeatureID: Double] = [:]
        for forces in o.result.tieForces {
            for (node, f) in forces where o.mesh.nodes[Int(node)].z > 0 {
                if let p = o.part(ofNode: Int(node)), balls.contains(p.id) { out[p.id, default: 0] -= f.z }
            }
        }
        return out
    }

    /// Balls in a groove carry what lies on them: 40 N in the middle is 5 N each. Off the middle by 10 mm, the balls on that side carry more: stiff
    /// discs give 5 × (1 + 2 × 10 / 30 × cos) N, 8.33 on the near one and 1.67 on the far one.
    @Test(arguments: [nil, 10.0]) func aTurntableRestsOnItsBalls(out: Double?) throws {
        let (bodies, setup, balls) = try Self.turntable(peg: out)
        let o = try StressRun.run(setup, bodies: bodies, bought: balls)
        let on = Self.onBalls(o, balls), all = on.values.reduce(0, +), turn = on.reduce(0) { $0 + $1.value * 30 * cos(Double($1.key.dropFirst(4))! * .pi / 4) }
        print("VERIFY turntable, 40 N at \(out ?? 0): balls \(on.sorted { $0.key < $1.key }.map(\.value)) N, middle of them at \(turn / all), moves \(o.result.maxDisplacement) mm")
        #expect(abs((o.parts.first { $0.id == "low" }?.carried?.z ?? 0) - 40) < 0.2)
        #expect(abs(all - 40) < 0.4 && abs(turn / all - (out ?? 0)) < 0.5, "\(all) N at \(turn / all)")
        if out == nil { for n in on.values { #expect(abs(n - 5) < 0.5, "\(on)") } } else { #expect(on["ball0"]! > 7 && on["ball4"]! < 3, "\(on)") }
        #expect(o.unjoined == [])
    }

    /// Joined in the middle as well, by a thin post, the balls still count: without them the top would hang on the post alone.
    @Test func ballsBesideAPostAreTakenIn() throws {
        let (bodies, setup, balls) = try Self.turntable(peg: 20, post: true)
        let o = try StressRun.run(setup, bodies: bodies, bought: balls)
        print("VERIFY turntable with a post: \(Self.onBalls(o, balls).sorted { $0.key < $1.key }.map(\.value)) N, moves \(o.result.maxDisplacement) mm")
        #expect(balls.isSubset(of: o.parts.map(\.id)))
        #expect(o.result.maxDisplacement < 0.1, "\(o.result.maxDisplacement)")
    }

    /// Balls only push. A load outside their circle tips the top off them, and one that turns it finds nothing to hold it.
    @Test func ballsNeitherPullNorHoldATurn() throws {
        var (bodies, setup, balls) = try Self.turntable(peg: 36)
        #expect(throws: StressError.swings("High")) { try StressRun.run(setup, bodies: bodies, bought: balls) }
        (bodies, setup, balls) = try Self.turntable(peg: 25)
        setup.pushes.append(StressPush(faces: setup.pushes[0].faces, amount: 10, unit: .newtons, direction: .plusY))
        #expect(throws: StressError.swings("High")) { try StressRun.run(setup, bodies: bodies, bought: balls) }
    }

    /// A cage round the balls, touching neither them nor the discs, carries nothing. It stays out, and that is said.
    @Test func aCageThatHoldsNothingIsNamed() throws {
        var (bodies, setup, balls) = try Self.turntable(peg: nil)
        let up = SIMD3<Double>(0, 0, 1)
        var cage = try Self.rod("cage", 72, from: SIMD3(0, 0, -0.5), along: up, 1).boolean(Self.rod("eye", 48, from: SIMD3(0, 0, -1), along: up, 2), SK_CUT)
        for k in 0..<8 {
            cage = try cage.boolean(Self.rod("eye\(k)", 6.4, from: SIMD3(30 * cos(Double(k) * .pi / 4), 30 * sin(Double(k) * .pi / 4), -1), along: up, 2), SK_CUT)
        }
        bodies.append((BodyResult(id: "cage", name: "Ball cage", body: cage), nil))
        let o = try StressRun.run(setup, bodies: bodies, bought: balls)
        #expect(!o.parts.contains { $0.id == "cage" })
        #expect(o.unjoined == ["Ball cage"])
        #expect(StressPanel.jointLines(o).contains { $0.contains("Ball cage") })
    }

    /// With nothing at its other tooth the wheel just turns, and that is said.
    @Test func aWheelOnABearingIsFreeToTurn() throws {
        let (bodies, setup) = try Self.bearing(flush: false, stop: false)
        #expect(throws: StressError.swings("Wheel")) { try StressRun.run(setup, bodies: bodies, bought: ["608", "shaft"], bearings: ["608"]) }
    }

    /// A body there only for looks, named in a test and with nothing in its name that says steel: tested as plastic, and said.
    @Test func aReferenceBodyTestedAsPlasticIsSaid() throws {
        let block = try Help.block("a", SIMD3(20, 20, 40), at: .zero)
        let setup = StressSetup(body: "a", held: [try Help.face(block) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(block) { $0.z > 40 - 1e-4 }], amount: 10, unit: .newtons, direction: .down)], size: .coarse)
        for (name, reference, said) in [("Body7", true, true), ("Steel block", true, false), ("Body7", false, false)] {
            var d = CADDocument()
            d.referenceBodies = reference ? ["a"] : []
            let o = try StressRun.run(setup, document: d, bodies: [(BodyResult(id: "a", name: name, body: block.body), nil)])
            #expect(StressPanel.jointLines(o).contains { $0.hasPrefix("Body7 is for reference only") } == said, "\(name) \(StressPanel.jointLines(o))")
        }
    }

    /// A crank tested in its gearbox took every gear with it: 10 GB and no end, as only each body alone was held to the limit.
    @Test func tooManyJoinedBodiesAreRefused() throws {
        let (bodies, setup) = try Self.hinge(stop: 0)
        #expect(throws: StressError.tooManyJoined(bodies: 2)) { _ = try StressRun.prepare(setup, bodies: bodies, atMost: 50) }
        #expect(throws: Never.self) { _ = try StressRun.prepare(setup, bodies: bodies) }
        #expect(StressPanel.message(for: StressError.tooManyJoined(bodies: 2)).contains("Join bodies where they touch"))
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

    /// A tongue in a fork with 0.2 mm on each side, and an M6 steel bolt with its nut through both; the fork is held at its far end.
    static func boltedFork() throws -> (bodies: [BodyResult], held: FaceRef, end: FaceRef) {
        let hole = try Self.rod("hole", 6.5, from: SIMD3(50, -20, 10), along: SIMD3(0, 1, 0), 40)
        let fork = try Help.block("fork", SIMD3(60, 22.4, 20), at: SIMD3(30, 0, 0)).body
            .boolean(Help.block("room", SIMD3(25, 10.4, 30), at: SIMD3(50, 0, -5)).body, SK_CUT).boolean(hole, SK_CUT)
        let tongue = try Help.block("tongue", SIMD3(100, 10, 19), at: SIMD3(92, 0, 0.5)).body.boolean(hole, SK_CUT)
        let bolt = try Self.rod("bolt", 6, from: SIMD3(50, -16, 10), along: SIMD3(0, 1, 0), 27.2)
            .boolean(Self.rod("head", 10, from: SIMD3(50, 11.2, 10), along: SIMD3(0, 1, 0), 5), SK_FUSE)
        let nut = try Self.rod("nut", 10, from: SIMD3(50, -16.2, 10), along: SIMD3(0, 1, 0), 5)
            .boolean(Self.rod("bore", 6.1, from: SIMD3(50, -20, 10), along: SIMD3(0, 1, 0), 10), SK_CUT)
        let bodies = [("fork", fork), ("tongue", tongue), ("bolt", bolt), ("nut", nut)].map { BodyResult(id: $0.0, name: $0.0, body: $0.1) }
        return (bodies, try Help.face(bodies[0]) { $0.x < 1e-4 }, try Help.face(bodies[1]) { $0.x > 142 - 1e-4 })
    }

    /// The same bolt set to turn: 200 N along the tongue goes through it, 100 N at each ear, and pushed down the tongue swings. Done up tight
    /// the fork's own sides carry nearly all of it.
    @Test(arguments: [true, false]) func aBoltSetToTurnCarriesTheLoadAndLetsTheTongueSwing(turns: Bool) throws {
        let (bodies, held, end) = try Self.boltedFork()
        let pivots: [FeatureID: FeatureID] = turns ? ["bolt": "bolt", "nut": "bolt"] : [:]
        func run(_ way: StressPush.Direction, _ newtons: Double) throws -> StressOutcome {
            let setup = StressSetup(body: "tongue", held: [held], pushes: [StressPush(faces: [end], amount: newtons, unit: .newtons, direction: way)], size: .coarse)
            return try StressRun.run(setup, bodies: bodies.map { ($0, nil) }, bought: ["bolt", "nut"], pivots: pivots)
        }
        let o = try run(.plusX, 200)
        func force(_ a: String, _ b: String) -> [Double] { o.forces.first { Set([$0.part, $0.onto]) == [a, b] }?.newtons ?? [] }
        let onTongue = force("bolt", "tongue"), onFork = force("bolt", "fork")
        print("VERIFY bolt turns \(turns): on the tongue \(onTongue), on the fork \(onFork), fixed \(o.forces.filter { $0.onto == nil }), moves \(o.result.maxDisplacement) mm")
        if turns {
            #expect(onTongue.count == 1 && abs(onTongue[0] - 200) < 2, "\(onTongue)")
            #expect(onFork.count == 2 && onFork.allSatisfy { abs($0 - 100) < 8 }, "\(onFork)")
            #expect(o.result.maxDisplacement < 1 && o.turnsOnBolts, "\(o.result.maxDisplacement) mm")
            #expect(throws: StressError.self) { try run(.down, 10) }
        } else {
            #expect((onTongue.first ?? 0) < 60, "\(onTongue)")
            #expect(try run(.down, 10).result.maxDisplacement < 2)
        }
        #expect(abs((o.forces.first { $0.onto == nil }?.newtons.first ?? 0) - 200) < 0.5)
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

    /// A 4 mm steel pin through a handle's leg, its ends in the two sides of a fork, 20 N on the leg. By hand it bends by at most
    /// 10 N × 7.75 mm = 77 N·mm, 12 MPa. The rim of its end, pressing on the rigid joint at a node or two, once read far more.
    @Test func aPinIsJudgedByItsBendingNotByTheRimOfItsEnd() throws {
        let along = SIMD3<Double>(1, 0, 0)
        let fork = try Help.block("fork", SIMD3(27, 20, 20), at: SIMD3(0, 0, -10)).body
            .boolean(Help.block("slot", SIMD3(11, 30, 30), at: SIMD3(0, 0, -5)).body, SK_CUT)
            .boolean(Self.rod("seat", 4.1, from: SIMD3(-20, 0, 3), along: along, 32.2), SK_CUT)
        let leg = try Help.block("leg", SIMD3(10, 8, 40), at: SIMD3(0, 0, -2)).body
            .boolean(Self.rod("eye", 4.4, from: SIMD3(-20, 0, 3), along: along, 40), SK_CUT)
        let pin = BodyResult(id: "pin", name: "Pin", body: try Self.rod("pin", 4, from: SIMD3(-12, 0, 3), along: along, 24))
        let f = BodyResult(id: "fork", name: "Fork", body: fork), l = BodyResult(id: "leg", name: "Leg", body: leg)
        var setup = StressSetup(body: "leg", held: [try Help.face(f) { $0.z < -10 + 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(l) { $0.z > 38 - 1e-4 }], amount: 20, unit: .newtons, direction: .up)])
        for (size, off) in [(MeshSizeChoice.coarse, 0.0), (.coarse, 2.5), (.coarse, 10)] {
            setup.size = size
            let foot = try Help.block("foot", SIMD3(10 + 2 * off, 8, 10), at: SIMD3(off, 0, 38)).body
            let hook = BodyResult(id: "leg", name: "Leg", body: try leg.boolean(foot, SK_FUSE))
            setup.pushes[0].faces = [try Help.face(hook) { off == 0 ? $0.z > 48 - 1e-4 : $0.x > 5 + 2 * off - 1e-4 }]
            let began = ContinuousClock.now
            let o = try StressRun.run(setup, bodies: [(f, nil), (hook, nil), (pin, nil)], bought: ["pin"])
            let p = try #require(o.parts.first { $0.id == "pin" })
            let stress = p.material.strength / p.margin
            let k = p.nodes.max { o.result.nodeStress[$0].vonMises < o.result.nodeStress[$1].vonMises }!
            let middle = p.nodes.filter { abs(o.mesh.nodes[$0].x) < 10.5 }.map { o.result.nodeStress[$0].vonMises }.max()!
            print("VERIFY pin in a fork, \(size) \(off): \(stress) MPa, between its ends \(middle), most at \(o.mesh.nodes[k]), \(ContinuousClock.now - began)")
            #expect(abs(stress - middle) < 0.01 * middle, "\(size) \(off): \(stress), between its ends \(middle)")
            if off == 0 { #expect(stress > 4 && stress < 14, "\(size): \(stress)") }
        }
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

    /// A ball for reference only that isn't called steel stays out like any such body, but it may well be what the part rests on: that is said.
    @Test func aReferenceBallNotCalledSteelIsNamed() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "a", .primitive(PrimitiveFeature(kind: .box, plane: .xy, height: "20 mm", operation: .newBody))),
                      Feature(id: "ball", name: "ball", .primitive(PrimitiveFeature(kind: .sphere, plane: .xy, u: "0 mm", operation: .newBody))),
                      Feature(id: "m", name: "m", .move(MoveFeature(bodies: ["ball"], dx: "0 mm", dy: "0 mm", dz: "30 mm")))]
        d.bodyNames = ["ball": "Ball 1"]
        d.referenceBodies = ["ball"]
        let model = DocumentModel(document: d)
        model.printSettings = { BambuStudioProcess(name: "Solid", layerHeight: 0.2, lineWidth: 0.42, infill: 1) }
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.setWorkspace(.test)
        let k = try #require(model.meshes.firstIndex { $0.id == "a" }), m = model.meshes[k].mesh
        let top = (0..<m.triangleFace.count).first { t in (0..<3).allSatisfy { k in m.positions[Int(m.indices[3 * t + k]) * 3 + 2] > 20 - 1e-3 } }!
        model.click(PickID(body: k, face: Int(m.triangleFace[top])), additive: false)
        model.pushOnSelectedFaces(amount: 2, unit: .kilograms, direction: .down)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse }
        model.runStressTest()
        await model.stressTask?.value
        let o = try #require(model.stressOutcome, "\(model.stressMessage ?? "")")
        #expect(o.parts.map(\.id) == ["a"])
        #expect(StressPanel.jointLines(o).contains { $0.contains("Ball 1") && $0.contains("Steel Ball 1") }, "\(StressPanel.jointLines(o))")
    }

    @Test func boughtPartsAreKnownByName() {
        var d = CADDocument()
        d.referenceBodies = ["1", "2", "3", "4"]
        #expect(d.isHardware("1", named: "608 bearing"))
        #expect(d.isHardware("2", named: "SteelRod2"))
        #expect(!d.isHardware("3", named: "Pencil"))
        #expect(!d.isHardware("4", named: "Spinner"))
        #expect(!d.isHardware("5", named: "Bolt cover"), "printed")
        #expect(d.isBearing("1", named: "608 bearing") && d.isBearing("1", named: "Bearings"))
        #expect(!d.isBearing("2", named: "SteelRod2") && !d.isBearing("5", named: "608 bearing"), "the last is printed")
    }
}

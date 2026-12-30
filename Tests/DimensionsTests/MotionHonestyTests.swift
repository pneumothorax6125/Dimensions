// What Test ▸ Motion must not call clear: nothing moved, a body left out, an overlap that failed, a clash between two steps, no
// room to print, a latch that never catches or never lets go. And a reference body stays one in every piece and copy.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct MotionHonestyTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func block(_ id: String, _ name: String, u: String = "0 mm", w: String = "10 mm", l: String = "10 mm", height: String) -> Feature {
        Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: w, length: l, height: height, operation: .newBody)))
    }

    /// A 10 mm button that ButtonPressed lifts, a pencil 5 mm above it, and a wall beside it (`wall`: its middle; 5 mm half width).
    private func button(wall: String = "12 mm") -> CADDocument {
        var d = CADDocument()
        d.parameters = [Parameter("ButtonPressed", "0 mm"), Parameter("Unused", "0 mm")]
        d.features = [block("button", "Button", height: "10 mm"), block("pencil", "Pencil", height: "10 mm"),
                      block("wall", "Wall", u: wall, height: "40 mm"),
                      Feature(id: "up", name: "Move1", .move(MoveFeature(bodies: ["pencil"], dz: "15 mm"))),
                      Feature(id: "press", name: "Move2", .move(MoveFeature(bodies: ["button"], dz: "ButtonPressed")))]
        d.bodyNames = ["button": "Button", "pencil": "Pencil", "wall": "Wall"]
        d.referenceBodies = ["pencil"]
        return d
    }

    // MARK: the move check

    /// A parameter that moves nothing checks nothing, and says so.
    @Test func nothingMovedIsNotClear() throws {
        let o = try MotionCheck.run(button(), parameter: "Unused", from: "0", to: "8", steps: 4, pairs: [])
        #expect(MotionCheck.verdict(o).hasPrefix("Unused doesn't move any piece"), "\(MotionCheck.verdict(o))")
        #expect(!MotionCheck.isClear(o))
    }

    @Test func hiddenBodiesLeftOutAreNamed() throws {
        var doc = button()
        doc.referenceBodies = []; doc.hidden = ["pencil"]
        let o = try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "8", steps: 8, pairs: [])
        #expect(MotionCheck.verdict(o).contains("the pieces you can see"), "\(MotionCheck.verdict(o))")
        #expect(o.skipped == ["pencil"])
    }

    /// An overlap the kernel could not work out is not "apart".
    @Test func anOverlapThatFailsIsSaid() throws {
        struct Broken: Error {}
        let o = try MotionCheck.run(button(), parameter: "ButtonPressed", from: "0", to: "4", steps: 4, pairs: [],
                                    overlap: { _, _ in throw Broken() })
        #expect(!MotionCheck.isClear(o))
        #expect(MotionCheck.problemLine(o)?.contains("Button") == true, "\(MotionCheck.problemLine(o) ?? "nil")")
    }

    /// Two thin ribs pass through each other between two steps: found all the same.
    @Test func aClashBetweenStepsIsFound() throws {
        var d = CADDocument()
        d.parameters = [Parameter("Up", "0 mm")]
        d.features = [block("a", "A", height: "2 mm"), block("b", "B", height: "2 mm"),
                      Feature(id: "m", name: "Move1", .move(MoveFeature(bodies: ["b"], dz: "12.5 mm"))),
                      Feature(id: "p", name: "Move2", .move(MoveFeature(bodies: ["a"], dz: "Up")))]
        let o = try MotionCheck.run(d, parameter: "Up", from: "0", to: "100", steps: 20, pairs: [])
        #expect(o.clashes, "\(MotionCheck.verdict(o))")
        #expect(abs((o.runs.first.map { o.steps[$0.worst].value } ?? 0) - 12.5) < 2)
    }

    /// A moving piece with almost no room beside it would rub once printed.
    @Test func tooLittleRoomIsNotClear() throws {
        let o = try MotionCheck.run(button(wall: "10.05 mm"), parameter: "ButtonPressed", from: "0", to: "4", steps: 4, pairs: [])
        #expect(!o.clashes && !MotionCheck.isClear(o))
        #expect(MotionCheck.tightLine(o)?.contains("0.05 mm") == true, "\(MotionCheck.tightLine(o) ?? "nil")")
        #expect(MotionCheck.isClear(try MotionCheck.run(button(), parameter: "ButtonPressed", from: "0", to: "4", steps: 4, pairs: [])))
    }

    /// Gears drawn with the 0.2 mm of play the app advises are 0.174 mm apart across their slanted teeth: that is no warning. 0.16 is.
    @Test(arguments: [("10.174 mm", true), ("10.16 mm", false)]) func theRoomOfAGearWithTheAdvisedPlayIsEnough(wall: String, clear: Bool) throws {
        let o = try MotionCheck.run(button(wall: wall), parameter: "ButtonPressed", from: "0", to: "4", steps: 4, pairs: [])
        #expect(!o.clashes && MotionCheck.isClear(o) == clear, "\(MotionCheck.verdict(o)) \(MotionCheck.tightLine(o) ?? "")")
    }

    /// A bought nut keeps its true size and only the hole round it is printed: 0.15 mm a side is enough, 0.05 is not.
    @Test(arguments: [("10.15 mm", true), ("10.05 mm", false)]) func aBoughtPieceNeedsHalfTheRoom(wall: String, clear: Bool) throws {
        var doc = button(wall: wall)
        doc.referenceBodies = ["button"]
        let o = try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "4", steps: 4, pairs: [])
        #expect(!o.clashes && MotionCheck.isClear(o) == clear, "\(MotionCheck.verdict(o)) \(MotionCheck.tightLine(o) ?? "")")
    }

    /// A bought piece that moves into one that stands still is the one that hits.
    @Test func aReferenceThatMovesIsNamedAsTheOneThatHits() throws {
        var doc = button()
        doc.features[4] = Feature(id: "press", name: "Move2", .move(MoveFeature(bodies: ["pencil"], dz: "-ButtonPressed")))
        let o = try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "8", steps: 8, pairs: [])
        #expect(o.moved == ["pencil"])
        #expect(MotionCheck.verdict(o).hasPrefix("Pencil (reference) hits Button after "), "\(MotionCheck.verdict(o))")
        #expect(MotionCheck.headline(o).hasPrefix("Pencil (reference) hits Button after "), "\(MotionCheck.headline(o))")
    }

    /// A slider as wide as its slot can't slide once printed; one that just rests on something can.
    @Test func aSlotWithNoRoomIsNotClearButRestingIs() throws {
        func slide(_ walls: [Double]) throws -> MotionOutcome {
            var d = CADDocument()
            d.parameters = [Parameter("Slide", "0 mm")]
            d.features = [block("slider", "Slider", w: "10 mm", l: "10 mm", height: "10 mm")]
            for (k, y) in walls.enumerated() {
                d.features += [block("w\(k)", "Wall\(k)", w: "60 mm", l: "10 mm", height: "10 mm"),
                               Feature(id: "mw\(k)", name: "MoveW\(k)", .move(MoveFeature(bodies: ["w\(k)"], dy: "\(y) mm")))]
            }
            if walls.count == 2 { d.features.append(Feature(id: "join", name: "Combine1", .combine(CombineFeature(target: "w0", tools: ["w1"], operation: .join)))) }
            d.features.append(Feature(id: "m", name: "Move1", .move(MoveFeature(bodies: ["slider"], dx: "Slide"))))
            return try MotionCheck.run(d, parameter: "Slide", from: "0", to: "8", steps: 4, pairs: [])
        }
        let slot = try slide([10, -10]), rest = try slide([10])
        #expect(!slot.clashes && !MotionCheck.isClear(slot), "\(MotionCheck.verdict(slot))")
        #expect(MotionCheck.tightLine(slot)?.contains("no room") == true, "\(MotionCheck.tightLine(slot) ?? "nil")")
        #expect(MotionCheck.isClear(rest) && MotionCheck.tightLine(rest) == nil, "\(MotionCheck.tightLine(rest) ?? "nil")")
    }

    /// A handle folding up against its stop right beside its pivot: its far end sweeps past, but the spot that meets the stop closes in on it.
    /// One that keeps scraping along beside it is still told.
    /// (At 0.82 mm the spot closes in by a fifth of what it moves, as a nutcracker's opening stop does; at 0.25 mm by a sixteenth.)
    @Test(arguments: [("2.5 mm", true), ("0.82 mm", true), ("0.25 mm", false), ("0 mm", false)]) func anArmComingToRestBesideItsPivotIsNotStuck(from: String, clear: Bool) throws {
        var d = CADDocument()
        d.parameters = [Parameter("Up", "0 deg", unit: .angle), Parameter("From", from)]
        // 8 mm thick, reaching 48 mm from the pivot at 0; upright its upper side lies against the wall at 4 mm.
        d.features = [block("arm", "Arm", w: "48 mm - From", l: "10 mm", height: "8 mm"),
                      Feature(id: "lay", name: "Lay", .move(MoveFeature(bodies: ["arm"], dx: "-(48 mm + From) / 2", dz: "-4 mm"))),
                      block("wall", "Wall", w: "4 mm", l: "30 mm", height: "5 mm"),
                      Feature(id: "stand", name: "Stand", .move(MoveFeature(bodies: ["wall"], dx: "6 mm"))),
                      Feature(id: "fold", name: "Fold", .move(MoveFeature(bodies: ["arm"], ry: "Up", pivot: ["0 mm", "0 mm", "0 mm"])))]
        let o = try MotionCheck.run(d, parameter: "Up", from: "0", to: "90", steps: 30, pairs: [])
        #expect(!o.clashes && !o.moved.isEmpty, "\(MotionCheck.verdict(o))")
        #expect((MotionCheck.tightLine(o) == nil) == clear, "\(MotionCheck.tightLine(o) ?? "nil")")
    }

    /// A lid resting on its shoulder touches it until it is lifted: what counts is the room round the neck on the way up.
    @Test(arguments: [("10.6 mm", nil), ("10.2 mm", "0.1 mm")]) func aLidLeavingItsSeatIsJudgedByTheRoomItSlidesIn(hole: String, said: String?) throws {
        var d = CADDocument()
        d.parameters = [Parameter("Lift", "0 mm")]
        d.features = [block("jar", "Jar", w: "30 mm", l: "30 mm", height: "10 mm"),
                      block("neck", "Neck", height: "30 mm"),
                      Feature(id: "one", name: "Combine1", .combine(CombineFeature(target: "jar", tools: ["neck"], operation: .join))),
                      block("lid", "Lid", w: "30 mm", l: "30 mm", height: "10 mm"), block("hole", "Hole", w: hole, l: hole, height: "10 mm"),
                      Feature(id: "cut", name: "Combine2", .combine(CombineFeature(target: "lid", tools: ["hole"], operation: .cut))),
                      Feature(id: "on", name: "Move1", .move(MoveFeature(bodies: ["lid"], dz: "10 mm + Lift")))]
        let o = try MotionCheck.run(d, parameter: "Lift", from: "0", to: "8", steps: 4, pairs: [])
        #expect(!o.clashes && !o.moved.isEmpty)
        if let said { #expect(MotionCheck.tightLine(o)?.contains(said) == true, "\(MotionCheck.tightLine(o) ?? "nil")") }
        else { #expect(MotionCheck.isClear(o), "\(MotionCheck.verdict(o)) \(MotionCheck.tightLine(o) ?? "")") }
    }

    /// With everything else hidden there is nothing to bump into, which is not the same as clear.
    @Test func nothingToCompareIsNotClear() throws {
        var doc = button()
        doc.referenceBodies = []; doc.hidden = ["pencil", "wall"]
        let o = try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "8", steps: 4, pairs: [])
        #expect(!MotionCheck.isClear(o) && MotionCheck.verdict(o).hasPrefix("Nothing to check Button against"), "\(MotionCheck.verdict(o))")
        doc.hidden = ["pencil"]
        #expect(!MotionCheck.isClear(try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "4", steps: 4, pairs: [])), "one was left out")
    }

    /// A body that was left out because it was hidden is shown by hand: the result no longer holds.
    @Test func showingALeftOutBodyMakesTheResultOld() async throws {
        var doc = button()
        doc.referenceBodies = []; doc.hidden = ["pencil"]
        let model = DocumentModel(document: doc)
        try await settle(model)
        model.openTest(.motion)
        model.editMotion("Motion") { $0.parameter = "ButtonPressed"; $0.to = "4" }
        model.runMotionCheck()
        await model.motion.task?.value
        #expect(!model.motionStale)
        model.setHidden(["wall"], true)
        #expect(!model.motionStale, "hiding one to look inside changes nothing")
        model.setHidden(["pencil"], false)
        #expect(model.motionStale)
    }

    // MARK: the track check

    /// Up a ramp and over a ledge: every release stops at the ledge, so it never comes free.
    @Test func aLatchThatNeverLetsGoIsSaid() throws {
        let ledge = [SIMD2(0.0, 0.0), SIMD2(6, 0), SIMD2(12, 4), SIMD2(20, 4), SIMD2(20, 7), SIMD2(5, 7), SIMD2(5, 2), SIMD2(0, 2)]
        let o = try TrackCheck.run(TrackGroove(outlines: [ledge]), pinDiameter: 1, travel: 15, cycles: 2)
        #expect(o.locks && !TrackCheck.works(o))
        #expect(TrackCheck.verdict(o).contains("never lets go"), "\(TrackCheck.verdict(o))")
        let once = try TrackCheck.run(TrackGroove(outlines: [ledge]), pinDiameter: 1, travel: 15, cycles: 1)
        #expect(!TrackCheck.works(once) && TrackCheck.verdict(once).contains("2 presses"), "\(TrackCheck.verdict(once))")
    }

    @Test func aStraightSlotNeverCatches() throws {
        let slot = TrackGroove(outlines: [[SIMD2(0.0, 0.0), SIMD2(20, 0), SIMD2(20, 2), SIMD2(0, 2)]])
        let o = try TrackCheck.run(slot, pinDiameter: 1, travel: 15, cycles: 2)
        #expect(!TrackCheck.works(o) && TrackCheck.verdict(o).contains("never catches"), "\(TrackCheck.verdict(o))")
        // Pressed further than the groove is long: it reaches the end, which is no jam.
        let far = try TrackCheck.run(slot, pinDiameter: 1, travel: 25, cycles: 2)
        #expect(!far.jammed && !TrackCheck.works(far))
        #expect(TrackCheck.verdict(far).contains("end of the groove at 19 mm"), "\(TrackCheck.verdict(far))")
    }

    /// Halfway between two steps the overlap can't be worked out: said, not dropped.
    @Test func aFailureBetweenStepsIsSaid() throws {
        var d = CADDocument()
        d.parameters = [Parameter("Up", "0 mm")]
        d.features = [block("a", "A", height: "2 mm"), block("b", "B", height: "2 mm"),
                      Feature(id: "m", name: "Move1", .move(MoveFeature(bodies: ["b"], dz: "12.5 mm"))),
                      Feature(id: "p", name: "Move2", .move(MoveFeature(bodies: ["a"], dz: "Up")))]
        let o = try MotionCheck.run(d, parameter: "Up", from: "0", to: "100", steps: 20, pairs: [], overlap: { a, b in
            guard let x = a.bounds, let y = b.bounds, abs(x.min.z - y.min.z) < 1 else { return nil }
            throw MotionCheck.OverlapFailed()
        })
        #expect(!MotionCheck.isClear(o) && MotionCheck.problemLine(o)?.contains("12.5 mm") == true, "\(MotionCheck.problemLine(o) ?? "nil")")
    }

    // MARK: a measurement that fails

    private struct Broken: Error {}

    /// Two boxes 5 mm into each other, whose overlap can't be measured: a failure, not "apart".
    @Test func anOverlapThatCannotBeMeasuredIsNotApart() throws {
        var d = CADDocument()
        d.features = [block("a", "A", height: "10 mm"), block("b", "B", u: "5 mm", height: "10 mm")]
        let r = Regenerator.regenerate(d)
        let a = try #require(r.body("a")), b = try #require(r.body("b"))
        #expect(abs((try MotionCheck.overlap(a, b)?.depth ?? 0) - 5) < 1e-3)
        #expect(throws: (any Error).self) { try MotionCheck.overlap(a, b, volume: { _ in throw Broken() }) }
        #expect(throws: (any Error).self) { try MotionCheck.overlap(a, b, volume: { _ in .nan }) }
    }

    /// Two blocks 0.1 mm into each other, turned together a little out of square: it said 0.27 mm at half a degree.
    @Test func theDepthIsTheSameHoweverTheTwoAreTurned() throws {
        var d = CADDocument()
        d.features = [block("a", "A", l: "20 mm", height: "2 mm"), block("b", "B", u: "9.9 mm", l: "20 mm", height: "2 mm")]
        let r = Regenerator.regenerate(d)
        let a = try #require(r.body("a")), b = try #require(r.body("b"))
        for degrees in [0, 0.1, 0.5, 1, 2.5, 10, 45] {
            func turned(_ k: KBody) throws -> KBody { try k.rotated(about: .zero, axis: SIMD3(0, 0, 1), angle: degrees * .pi / 180) }
            let depth = try MotionCheck.overlap(turned(a), turned(b))?.depth ?? 0
            #expect(abs(depth - 0.1) < 0.006, "\(depth) mm at \(degrees)°")
        }
    }

    /// Two ribs that pass through each other between two steps, and how close they come can't be measured: said, not called clear.
    @Test func aDistanceThatFailsBetweenStepsIsSaid() throws {
        var d = CADDocument()
        d.parameters = [Parameter("Up", "0 mm")]
        // (0.2 mm apart at the nearest steps: further apart than they need, what is drawn is good enough.)
        d.features = [block("a", "A", height: "2.3 mm"), block("b", "B", height: "2.3 mm"),
                      Feature(id: "m", name: "Move1", .move(MoveFeature(bodies: ["b"], dz: "12.5 mm"))),
                      Feature(id: "p", name: "Move2", .move(MoveFeature(bodies: ["a"], dz: "Up")))]
        d.bodyNames = ["a": "A", "b": "B"]
        let o = try MotionCheck.run(d, parameter: "Up", from: "0", to: "100", steps: 20, pairs: [], apart: { _, _ in throw Broken() })
        #expect(!MotionCheck.isClear(o) && MotionCheck.verdict(o).contains("some positions couldn't be checked"), "\(MotionCheck.verdict(o))")
        #expect(MotionCheck.problemLine(o)?.contains("How close A and B come couldn't be measured") == true, "\(MotionCheck.problemLine(o) ?? "nil")")
    }

    /// Whether a slider has room in its slot can't be worked out: said, not taken for enough.
    @Test func aRoomTestThatFailsIsSaid() throws {
        var d = CADDocument()
        d.parameters = [Parameter("Slide", "0 mm")]
        d.features = [block("slider", "Slider", height: "10 mm")]
        for (k, y) in [10, -10].enumerated() {
            d.features += [block("w\(k)", "Wall\(k)", w: "60 mm", height: "10 mm"),
                           Feature(id: "mw\(k)", name: "MoveW\(k)", .move(MoveFeature(bodies: ["w\(k)"], dy: "\(y) mm")))]
        }
        d.features += [Feature(id: "join", name: "Combine1", .combine(CombineFeature(target: "w0", tools: ["w1"], operation: .join))),
                       Feature(id: "m", name: "Move1", .move(MoveFeature(bodies: ["slider"], dx: "Slide")))]
        let o = try MotionCheck.run(d, parameter: "Slide", from: "0", to: "8", steps: 4, pairs: [], overlap: { a, b in
            // Only the room test nudges a body off the 5 mm everything here stands on.
            for low in [a, b].compactMap({ $0.bounds?.min }) where abs(low.z) > 0.1 || abs((low.y / 5).rounded() * 5 - low.y) > 0.1 { throw Broken() }
            return try MotionCheck.overlap(a, b)
        })
        #expect(!o.clashes && !MotionCheck.isClear(o), "\(MotionCheck.verdict(o))")
        #expect(MotionCheck.problemLine(o)?.contains("couldn't be measured") == true, "\(MotionCheck.problemLine(o) ?? "nil")")
    }

    /// A gap the user asked to watch is never just missing from the answer.
    @Test func aWatchedGapThatCannotBeMeasuredIsSaid() throws {
        let o = try MotionCheck.run(button(wall: "60 mm"), parameter: "ButtonPressed", from: "0", to: "4", steps: 4,
                                    pairs: [.init("button", "wall")], apart: { _, _ in throw Broken() })
        #expect(o.closest.isEmpty && !MotionCheck.isClear(o))
        #expect(MotionCheck.problemLine(o)?.contains("Wall") == true, "\(MotionCheck.problemLine(o) ?? "nil")")
    }

    /// Caught at the last press, it was never seen to let go from there.
    @Test func aLatchSeenOnlyToCatchIsNotCalledWorking() {
        func stroke(_ n: Int, _ press: Bool, _ end: TrackOutcome.End) -> TrackOutcome.Stroke { .init(number: n, press: press, at: 5, end: end, point: .zero) }
        let strokes = [stroke(1, true, .travelEnd), stroke(1, false, .released), stroke(2, true, .travelEnd), stroke(2, false, .locks)]
        #expect(!TrackCheck.works(TrackOutcome(strokes: strokes, steepest: 0, travel: 10)))
        #expect(TrackCheck.works(TrackOutcome(strokes: strokes + [stroke(3, true, .travelEnd), stroke(3, false, .released)], steepest: 0, travel: 10)))
    }

    /// A slot with a round end, the pin riding along one wall of it: the end is the end, not a jam.
    @Test func aRoundEndIsNoJam() throws {
        var outline: [SIMD2<Double>] = [SIMD2(0.0, 0.0), SIMD2(20, 0)]
        for a in stride(from: -80.0, through: 80, by: 10) {
            let t = a * Double.pi / 180
            outline.append(SIMD2<Double>(20 + 1.2 * cos(t), 1.2 + 1.2 * sin(t)))
        }
        outline += [SIMD2(20, 2.4), SIMD2(6, 2.4), SIMD2(5, 2.1), SIMD2(0, 2.1)]
        let o = try TrackCheck.run(TrackGroove(outlines: [outline]), pinDiameter: 2, travel: 30, cycles: 1)
        #expect(o.strokes.first?.end == TrackOutcome.End.grooveEnd, "\(TrackCheck.verdict(o))")
    }

    /// The pencil dock's latch works with a 1.4 mm pin, but not once the groove prints a little tight.
    @Test func aLatchThatOnlyJustWorksIsSaid() throws {
        let latch: [[SIMD2<Double>]] = [
            [(0.65, 2.75), (-12.454, 2.75), (-13.704, 1.25), (-14.6, 1.25), (-14.6, -0.45), (-12.6, 0.05), (-14.0, -2.35), (-14.6, -2.35),
             (-14.6, -4.35), (-3.08, -4.35), (0.65, 0.8)],
            [(-3.446, -0.2), (-4.9, 1.15), (-11.3, 1.15), (-9.2, -1.2), (-11.65, -1.3), (-11.65, -2.45), (-4.6, -2.45)],
        ].map { $0.map { SIMD2(-$0.0, $0.1) } }
        let groove = TrackGroove(outlines: latch)
        let o = try TrackCheck.run(groove, pinDiameter: 1.4, travel: 13.65, cycles: 2)
        #expect(!o.jammed && o.locks)
        let line = TrackCheck.onlyJust(groove, o, pinDiameter: 1.4, travel: 13.65, cycles: 2)
        #expect(line?.contains("tighter") == true, "\(line ?? "nil")")
    }

    // MARK: the panel

    /// The menu puts the parameters that move a piece first, also through another parameter.
    @Test func theMenuKnowsWhatMovesThePart() {
        var doc = button()
        doc.parameters = [Parameter("Wall", "2 mm"), Parameter("Pressed", "1 mm", comment: "How far it is pressed."), Parameter("ButtonPressed", "Pressed * 2"),
                          Parameter("Height", "10 mm")]
        // A size that also places something is no movement.
        doc.features += [block("lid", "Lid", height: "Height"), Feature(id: "put", name: "Move3", .move(MoveFeature(bodies: ["lid"], dz: "Height + 90")))]
        let model = DocumentModel(document: doc)
        #expect(model.movingParameters.map(\.name) == ["Pressed", "ButtonPressed"])
        #expect(model.motionParameterLine("Pressed") == "Now 1 mm. How far it is pressed.")
    }

    /// A clash clicked: the other bodies go faint until something else is picked. Two stretches of one pair are one line.
    @Test func aClickedClashStandsOut() async throws {
        let model = DocumentModel(document: button())
        try await settle(model)
        model.openTest(.motion)
        model.editMotion("Motion") { $0.parameter = "ButtonPressed"; $0.to = "30"; $0.steps = 30 }
        model.runMotionCheck()
        await model.motion.task?.value
        model.stopMotionPlay()
        let o = try #require(model.motion.outcome, "\(model.motion.message ?? "")")
        #expect(o.hits.count == 1 && MotionCheck.headline(o).hasPrefix("Button hits Pencil (reference) after ") && model.motion.step == o.hits[0].worst)
        #expect(o.steps[o.hits[0].worst].value == 15, "level with it")
        model.selectClash(o.hits[0].pair, step: o.hits[0].worst)
        #expect(model.displayOpacity(of: "wall") == 0.2 && model.displayOpacity(of: "button") == 1)
        model.selection = []
        #expect(model.displayOpacity(of: "wall") == 1)
    }

    // MARK: references and files

    /// Every piece of a split reference, a pasted copy and a mirrored one stand for the same real thing.
    @Test func piecesAndCopiesOfAReferenceAreReferences() async throws {
        var doc = button()
        doc.features += [Feature(id: "cut", name: "Split1", .split(SplitFeature(bodies: ["pencil"], tool: .plane(.yz)))),
                         Feature(id: "twin", name: "Mirror1", .mirror(MirrorFeature(bodies: ["pencil"], plane: .xz, operation: .newBody)))]
        let model = DocumentModel(document: doc)
        try await settle(model)
        #expect(model.bodies.count == 5, "\(model.bodies.map(\.id)) \(model.result?.errors ?? [:])")
        #expect(model.bodiesToExport(nil).map(\.id) == ["button", "wall"], "\(model.bodiesToExport(nil).map(\.id))")
        let board = NSPasteboard(name: NSPasteboard.Name("dimensions.test.\(UUID().uuidString)"))
        model.selection = [PickID(wholeBody: try #require(model.meshes.firstIndex { $0.id == "pencil" }))]
        #expect(model.copyBodies(to: board) && model.pasteBodies(from: board))
        try await settle(model)
        #expect(model.bodies.count == 6 && model.bodiesToExport(nil).map(\.id) == ["button", "wall"], "\(model.bodiesToExport(nil).map(\.id))")
        let piece = try #require(model.bodies.first { $0.id.hasPrefix("pencil~") })
        model.setReference([piece.id], false)
        #expect(model.isReference("pencil") && !model.isReference(piece.id), "only the piece that was turned back")
    }

    /// A pencil and its holder in one body, split apart: marking the piece that kept the body's id leaves the other one in the print.
    @Test func markingOnePieceLeavesTheOthersInThePrint() async throws {
        var doc = button()
        doc.referenceBodies = []
        doc.features.append(Feature(id: "cut", name: "Split1", .split(SplitFeature(bodies: ["pencil"], tool: .plane(.yz)))))
        let model = DocumentModel(document: doc)
        try await settle(model)
        let piece = try #require(model.bodies.first { $0.id.hasPrefix("pencil~") }).id
        model.setReference(["pencil"], true)
        #expect(model.isReference("pencil") && !model.isReference(piece))
        #expect(model.bodiesToExport(nil).map(\.id).contains(piece))
        #expect(try CADDocument.decode(model.document.encoded()).isReference(piece) == false, "also from the file")
        model.setReference(["pencil"], false)
        model.setReference([piece], true)
        #expect(!model.isReference("pencil") && model.isReference(piece))
        #expect(model.isReference("\(piece)~again~1"), "split once more, it is still the real thing")
    }

    /// A file written as modelled says so when the strength test takes the part to be printed another way up.
    @Test func anExportThatStandsAnotherWaySaysSo() async throws {
        let rig = AIServiceTests.Rig()
        var doc = CADDocument()
        doc.features = [block("slab", "Slab", w: "5 mm", l: "60 mm", height: "60 mm")]
        let (id, model) = await rig.open(doc)
        try await settle(model)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let untested = try await rig.service.exportFile(documentID: id, bodyIDs: nil, format: "stl", fileName: "a", folder: folder)
        #expect(!untested.message.contains("strength test"), "this part has none: \(untested.message)")
        #expect(untested.message.contains("Laid out for printing"), "the choice's own name: \(untested.message)")
        model.mutate("Add Test") { $0.stressTests = [StressSetup(body: "slab")] }
        let stl = try await rig.service.exportFile(documentID: id, bodyIDs: nil, format: "stl", fileName: "a", folder: folder)
        #expect(stl.message.contains("strength test"), "\(stl.message)")
        let step = try await rig.service.exportFile(documentID: id, bodyIDs: nil, format: "step", fileName: "a", folder: folder)
        #expect(!step.message.contains("strength test"))
    }
}

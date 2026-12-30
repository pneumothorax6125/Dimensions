// What the strength test says of its own doubts: a second level of detail and the range between the two, joints that only friction holds, and thin
// parts that bend far or fold.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import CADStress
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite struct StrengthDoubtTests {
    typealias Help = StressRunTests

    // MARK: two levels of detail

    @Test func aSteadyPartShowsARangeAndNoWarning() throws {
        let (body, held, pushed) = try Help.bar(100, 10, 10)
        let bar = BodyResult(id: "bar", name: "Bar", body: body)
        let o = try StressRun.run(Help.setup(held, pushed, kg: 1), bodies: [(bar, "PLA Basic")], check: true)
        let check = try #require(o.check)
        print("VERIFY bar at two levels of detail: \(o.margin(longTerm: false)) and \(check.short)")
        #expect(!o.unsteady)
        #expect(StressPanel.unsteadyLine(o, longTerm: false, face: nil) == nil)
        #expect(StressPanel.checkLine(o).contains("which agree"))
        #expect(o.safeMargin(longTerm: false) == min(o.margin(longTerm: false), check.short))
        // Asked for no check, or on Coarse, there is none, and the result owns up to it.
        let single = try StressRun.run(Help.setup(held, pushed, kg: 1), bodies: [(bar, "PLA Basic")])
        #expect(single.check == nil && StressPanel.checkLine(single).contains("one level of detail only"))
    }

    /// An answer that moves with the detail: what is said of it. (The second answer is put in by hand; no real part here moves that much.)
    @Test func anAnswerThatMovesWithDetailIsWarnedOf() throws {
        let (body, held, pushed) = try Help.bar(100, 10, 10)
        var o = try StressRun.run(Help.setup(held, pushed, kg: 1), body: body, filament: "PLA Basic")
        o.folds = nil
        o.parts[0].margin = 2.3
        o.parts[0].layerMargin = 9
        o.check = .init(short: 2.0, long: 2.0 * o.material.heldFraction, face: o.weakestFace)
        var answer = StressPanel.answer(o, longTerm: false)
        #expect(answer.verdict == "Tight" && answer.value == "2.0–2.3×", "\(answer)")
        #expect(answer.line.contains("2.0 to 2.3 times"))
        #expect(StressPanel.unsteadyLine(o, longTerm: false, face: "Top face") == nil)

        o.check?.short = 1.2
        answer = StressPanel.answer(o, longTerm: false)
        #expect(answer.verdict == "Can't tell yet" && answer.tone == .bad && answer.value == "1.2–2.3×", "it goes by the lower end: \(answer)")
        let line = try #require(StressPanel.unsteadyLine(o, longTerm: false, face: "Top face of Bar"))
        #expect(line.contains("can't be trusted") && line.contains("Top face of Bar"))
        #expect(o.weakestFace?.body == "bar")
    }

    // MARK: friction

    /// A block with a flat top on a slope, pushed straight down: it takes a friction of tan(slope).
    static func block(on slope: Double, friction: Double = StressSetup.usualFriction) throws -> StressOutcome {
        func made(_ id: String, _ points: [SIMD2<Double>]) throws -> BodyResult {
            let s = try KSketch(frame: Frame(origin: SIMD3(0, 10, 0), normal: SIMD3(0, -1, 0), xAxis: SIMD3(1, 0, 0)))
            for i in points.indices { try s.addLine("l\(i)", points[i], points[(i + 1) % points.count]) }
            let region = try #require(try s.buildRegions().first)
            return BodyResult(id: id, name: id.capitalized, body: try KBody.extrude([s.profile(region.index)], direction: SIMD3(0, -1, 0), distance: 20, featureID: id))
        }
        let t = tan(slope * .pi / 180)
        func top(_ x: Double) -> Double { 20 + t * x }
        let base = try made("base", [SIMD2(-30, 0), SIMD2(30, 0), SIMD2(30, top(30)), SIMD2(-30, top(-30))])
        let block = try made("block", [SIMD2(-10, top(-10) + 0.2), SIMD2(10, top(10) + 0.2), SIMD2(10, 40), SIMD2(-10, 40)])
        var setup = StressSetup(body: "block", held: [try Help.face(base) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(block) { $0.z > 40 - 1e-4 }], amount: 20, unit: .newtons, direction: .down)], size: .coarse)
        setup.friction = friction
        return try StressRun.run(setup, bodies: [(block, nil), (base, nil)])
    }

    @Test func aJointThatSlipsAtLowFrictionSaysSo() throws {
        // 8° takes 0.14: held at 0.2, not at half of it.
        let steep = try Self.block(on: 8)
        print("VERIFY block on 8°: takes a friction of \(steep.needsFriction ?? -1) (formula \(tan(8 * Double.pi / 180)))")
        #expect(abs((steep.needsFriction ?? 0) - 0.1405) < 0.01)
        #expect(steep.maySlip)
        #expect(StressPanel.answer(steep, longTerm: false).verdict == "May slip")
        #expect(StressPanel.frictionLine(steep, allowed: 0.2)?.contains("then they slip") == true)
        // 3° takes 0.05, which half of it gives too.
        let gentle = try Self.block(on: 3)
        #expect(gentle.byFriction && !gentle.maySlip)
        #expect(StressPanel.frictionLine(gentle, allowed: 0.2) == StressPanel.byFrictionLine)
    }

    @Test func theFrictionCanBeChanged() throws {
        #expect(throws: StressError.swings("Block")) { try Self.block(on: 8, friction: 0.1) }
        #expect(throws: StressError.swings("Block")) { try Self.block(on: 20) }
        #expect(try Self.block(on: 20, friction: 0.4).maySlip)
    }

    /// A bar held fast at one end carries its weight whatever the friction.
    @Test func aPartThatNeedsNoFrictionIsTheSameAtAny() throws {
        let (body, held, pushed) = try Help.bar(100, 10, 10)
        let margins = try [0.1, 0.2, 0.4].map { friction in
            var setup = Help.setup(held, pushed, kg: 1)
            setup.friction = friction
            let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
            #expect(!o.byFriction && !o.maySlip && StressPanel.frictionLine(o, allowed: friction) == nil)
            return o.margin
        }
        // The solve runs on all cores, so the last few digits differ from one run to the next.
        #expect(margins.allSatisfy { abs($0 - margins[0]) < 1e-9 * margins[0] }, "\(margins)")
    }

    @Test func theFrictionIsKeptAndOlderFilesHaveTheUsualOne() throws {
        var setup = StressSetup(body: "bar")
        setup.friction = 0.4
        let data = try JSONEncoder().encode(setup)
        #expect(try JSONDecoder().decode(StressSetup.self, from: data).friction == 0.4)
        var old = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["friction"] = nil
        #expect(try JSONDecoder().decode(StressSetup.self, from: JSONSerialization.data(withJSONObject: old)).friction == StressSetup.usualFriction)
    }

    // MARK: bending far and folding

    /// 100 × 6 × 2 with F L² / (E I) = 2: the elastica says 49.35 mm down, the straight line 66.
    @Test func anArmThatBendsFarIsFollowed() throws {
        let (body, held, pushed) = try Help.bar(100, 6, 2)
        let o = try StressRun.run(Help.setup(held, pushed, kg: 2.064 / StressPush.gravity), body: body, filament: "PLA Basic")
        #expect(o.bendsTooFar && o.bendFollowed)
        #expect(abs(Help.tip(o, atX: 50) - 49.35) < 0.03 * 49.35, "\(Help.tip(o, atX: 50))")
    }

    /// A strip 60 × 10 × 2 squeezed end to end folds at 11.79 N (Euler), far below what its plastic takes.
    @Test func aSqueezedStripFoldsBeforeItBreaks() throws {
        let (body, held, pushed) = try Help.bar(60, 10, 2)
        func run(_ newtons: Double, _ way: StressPush.Direction) throws -> StressOutcome {
            var setup = Help.setup(held, pushed, kg: 1)
            setup.pushes = [StressPush(faces: setup.pushes[0].faces, amount: newtons, unit: .newtons, direction: way)]
            return try StressRun.run(setup, body: body, filament: "PLA Basic")
        }
        let o = try run(20, .minusX), folds = try #require(o.folds)
        #expect(abs(folds - 11.79 / 20) < 0.04 * 11.79 / 20, "\(folds)")
        #expect(o.leastPartMargin > 10, "the plastic itself is hardly worked")
        let answer = StressPanel.answer(o, longTerm: false)
        #expect(answer.verdict == "May fold" && answer.tone == .bad, "\(answer)")
        // Pulled it can't.
        #expect(try run(20, .plusX).folds == nil)
    }

    /// A post 100 × 10 × 8 with its load 10 mm off its middle. Followed load by load it reached its strength at 2.8 times 51 N and at 1.75 times 82 N,
    /// where bending alone says 8.3 and 5.2 and folding alone 4.7 and 2.96.
    @Test(arguments: [(8.3, 4.7, 2.8), (5.2, 2.96, 1.75)]) func bendingAndFoldingAddUp(_ strength: Double, _ folds: Double, _ really: Double) throws {
        let (body, held, pushed) = try Help.bar(100, 10, 10)
        var o = try StressRun.run(Help.setup(held, pushed, kg: 1), body: body, filament: "PLA Basic")
        o.parts[0].margin = strength
        o.parts[0].layerMargin = .infinity
        o.folds = folds
        #expect(abs(o.margin(longTerm: false) - really) < 0.03 * really, "\(o.margin(longTerm: false))")
        // Followed as it bent, the stress has grown already: at its strength under this very load, it has nothing left and nothing is taken off twice.
        o.bendFollowed = true
        o.parts[0].margin = 1
        #expect(abs(o.margin(longTerm: false) - 1) < 1e-6)
        // Where nothing folds, bending is all there is.
        o.folds = nil
        o.parts[0].margin = strength
        #expect(o.margin(longTerm: false) == strength)
    }

    // MARK: several materials

    /// Steel keeps its strength under a weight that stays on, plastic only a share: the plastic gives way, though the steel reads less at first.
    @Test func steelDoesNotHideThePlasticUnderALastingWeight() throws {
        let (body, held, pushed) = try Help.bar(100, 10, 10)
        var o = try StressRun.run(Help.setup(held, pushed, kg: 1), body: body, filament: "PLA Basic")
        let kept = o.material.heldFraction
        o.folds = nil
        o.parts[0].margin = 5
        o.parts[0].layerMargin = .infinity
        var rod = o.parts[0]
        rod.id = "rod"; rod.name = "Rod"; rod.material = .steel; rod.margin = 4
        o.parts.append(rod)
        #expect(o.margin(longTerm: false) == 4)
        #expect(abs(o.margin(longTerm: true) - 5 * kept) < 1e-9, "\(o.margin(longTerm: true))")
        // Folding is cut by what the plastic keeps, too.
        o.parts[0].margin = 1000
        o.parts[1].margin = 100
        o.folds = 4
        #expect(o.margin(longTerm: true) <= 4 * kept, "\(o.margin(longTerm: true))")
        // The spot, the filament and the advice are the plastic's too, once the weight stays on.
        o.parts[0].margin = 5
        o.parts[1].margin = 4
        #expect(o.judged(longTerm: false).weakest?.id == "rod" && o.judged(longTerm: true).weakest?.id == "bar")
    }

    // MARK: what it couldn't work out

    /// A sound part whose test left something open: a good number is then no good answer, and it says what is open.
    @Test func whatWasNotWorkedOutIsSaid() throws {
        let (body, held, pushed) = try Help.bar(100, 10, 10)
        var sound = try StressRun.run(Help.setup(held, pushed, kg: 1), body: body, filament: "PLA Basic")
        sound.folds = nil
        sound.parts[0].margin = 8
        sound.parts[0].layerMargin = .infinity
        #expect(StressPanel.answer(sound, longTerm: false).tone == .good && StressPanel.untoldLines(sound, longTerm: false).isEmpty)
        func open(_ word: String, _ change: (inout StressOutcome) -> Void) {
            var o = sound
            change(&o)
            let answer = StressPanel.answer(o, longTerm: false), lines = StressPanel.untoldLines(o, longTerm: false)
            #expect(answer.verdict == "Can't tell yet" && answer.tone == .caution, "\(answer)")
            #expect(lines.count == 1 && lines.first?.contains(word) == true, "\(lines)")
        }
        open("lost track") { $0.bendsTooFar = true; $0.bendLost = true }
        open("fold out sideways") { $0.foldingTold = false; $0.foldsPerhaps = 2 }
        for error in [StressError.unstable, .tipsOver, .swings("Bar")] { open("another level of detail") { $0.checkFailed = error } }
        // Only that the second mesh failed is no reason to doubt it, nor a joint where nothing is slim.
        var o = sound
        o.checkFailed = .meshFailed("")
        o.foldingTold = false
        #expect(StressPanel.answer(o, longTerm: false).tone == .good && StressPanel.checkLine(o).contains("gave no answer"))
        #expect(StressPanel.foldingLine(o, longTerm: false)?.contains("wasn't worked out") == true)
        // One run followed the bend and the other didn't: they differ by that, so finer detail is no advice.
        o.check = .init(short: 4, long: 4, face: nil, alike: false)
        #expect(!o.unsteady && StressPanel.checkLine(o).contains("can't be compared"))
    }

    /// A cap that lies loose on a post and is pressed down: a slim post may fold, and the joint keeps the test from telling when. A thick one is no worry.
    @Test(arguments: [(1.0, true), (10, false)]) func aSlimPostUnderAJointIsWarnedOf(_ thick: Double, _ warned: Bool) throws {
        let post = try Help.block("post", SIMD3(10, thick, 60), at: .zero), cap = try Help.block("cap", SIMD3(10, thick, 5), at: SIMD3(0, 0, 60.15))
        let setup = StressSetup(body: "post", held: [try Help.face(post) { $0.z < 1e-4 }],
                                pushes: [StressPush(faces: [try Help.face(cap) { $0.z > 65.15 - 1e-4 }], amount: 6, unit: .newtons, direction: .down)])
        let o = try StressRun.run(setup, bodies: [(post, nil), (cap, nil)])
        #expect(o.jointed && !o.foldingTold && o.folds == nil)
        #expect(o.mayFoldUntold(longTerm: false) == warned, "\(o.foldsPerhaps ?? -1)")
        #expect((StressPanel.answer(o, longTerm: false).verdict == "Can't tell yet") == warned, "\(StressPanel.answer(o, longTerm: false))")
    }

    /// A strip 60 × 10 × 1, squeezed by three times what folds it and nudged sideways, goes over: it can't be followed, and that is said.
    @Test func aPartThatCannotBeFollowedSaysSo() throws {
        let (body, held, pushed) = try Help.bar(60, 10, 1)
        var setup = Help.setup(held, pushed, kg: 1)
        let faces = setup.pushes[0].faces
        setup.pushes = [StressPush(faces: faces, amount: 4.5, unit: .newtons, direction: .minusX), StressPush(faces: faces, amount: 0.16, unit: .newtons, direction: .down)]
        let o = try StressRun.run(setup, body: body, filament: "PLA Basic")
        #expect(o.bendsTooFar && o.bendLost && !o.bendFollowed)
        #expect(StressPanel.untoldLines(o, longTerm: false).contains { $0.contains("lost track") } && StressPanel.farBendLine(o, longTerm: false) == nil)
    }

    /// TPU that was followed as it bent: one story, not "further than this test can work out" beside "followed".
    @Test func softPlasticThatWasFollowedTellsOneStory() throws {
        let (body, held, pushed) = try Help.bar(100, 6, 6)
        var o = try StressRun.run(Help.setup(held, pushed, kg: 0.02), body: body, filament: "TPU 95A")
        o.folds = nil
        o.bendsTooFar = true
        o.bendFollowed = true
        o.parts[0].margin = 5
        o.parts[0].layerMargin = .infinity
        #expect(!StressPanel.answer(o, longTerm: false).line.contains("can work out") && StressPanel.farBendLine(o, longTerm: false) == StressPanel.bendFollowedLine)
        o.parts[0].margin = 0.5
        #expect(StressPanel.answer(o, longTerm: false).line.contains("can work out") && StressPanel.farBendLine(o, longTerm: false) == nil)
    }
}

private extension StressOutcome {
    var leastPartMargin: Double { min(margin, layerMargin) }
}

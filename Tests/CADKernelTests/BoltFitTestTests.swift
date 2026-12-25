// The Bolt Fit Test: its board builds for every size with the steps its labels name, what it finds reaches new holes and nut pockets, and
// nothing changes without a result or in an older file.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

@Suite struct BoltFitTestTests {
    typealias Base = NewFeatureTests
    typealias B = BoltTests

    /// The steps furthest from the standard sizes, both ways.
    static func furthest(_ s: BoltSize) -> [BoltTestResult] {
        [BoltTestResult(size: s.name, bites: s.bitesSteps.first, slides: s.slidesSteps.first, pressPocket: s.pocketSteps.first, slipPocket: s.pocketSteps[1]),
         BoltTestResult(size: s.name, bites: s.bitesSteps.last, slides: s.slidesSteps.last, pressPocket: s.pocketSteps[4], slipPocket: s.pocketSteps.last)]
    }

    static func results(_ all: BoltTestResult...) -> BoltTestResults {
        var out = BoltTestResults()
        for r in all { out[r.size] = r }
        return out
    }

    // MARK: The board

    @Test(arguments: BoltSize.all) func theBoardIsSoundAndEveryHoleIsAsItsLabelSays(_ size: BoltSize) throws {
        let doc = CADDocument.boltFitTest(size)
        let r = Regenerator.regenerate(doc)
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(r.bodies.map(\.name) == ["\(size.name) bolt fit test"])
        let board = try #require(r.body("board"))
        #expect(board.isValid)
        #expect(try board.splitIntoParts(featureID: "x").count == 1)
        let b = try #require(board.bounds), across = b.max - b.min
        #expect(across.x < 120 && across.y < 70 && abs(across.z - 4) < 0.01, "\(across)")
        #expect(board.volume < 24000, "at most 30 g, even solid: \(board.volume)")

        // The labels, in the order they are written.
        guard case .sketch(let labels)? = doc.features.first(where: { $0.id == "labels" })?.kind else { Issue.record("no labels"); return }
        func said(_ row: String) -> [String] { labels.sketch.texts.filter { $0.id.hasPrefix(row) }.map(\.text) }
        #expect(said("title") == [size.name])

        // The holes and pockets as they were cut.
        func widths(_ row: String, _ count: Int) throws -> [String] {
            try (1...count).map { i in
                let wall = try #require(board.faceNames.first { $0 == "drill.side.\(row)\(i)" }, "\(board.faceNames)")
                return BoltSize.stepLabel(2 * (try board.faceCylinder(wall).radius))
            }
        }
        #expect(try widths("bites", 5) == said("bites") && said("bites") == size.bitesSteps.map(BoltSize.stepLabel))
        #expect(try widths("slides", 5) == said("slides") && said("slides") == size.slidesSteps.map(BoltSize.stepLabel))
        let sketch = try #require(r.sketches["pockets"])
        let flats = sketch.regions.sorted { $0.sample.x < $1.sample.x }.map { ($0.area * 2 / 3.0.squareRoot()).squareRoot() }
        #expect(flats.count == 6 && zip(flats, size.pocketSteps).allSatisfy { abs($0 - $1) < 1e-4 }, "\(flats)")
        #expect(said("pocket") == size.pocketSteps.map(BoltSize.stepLabel))

        // Everything was taken out of the plate, and nothing runs into anything else: the volumes add up.
        let depth = min(size.nutHeight + 0.3, 2.5), whole = across.x * across.y * 4
        let holes = (size.bitesSteps + size.slidesSteps).reduce(0) { $0 + B.area($1) * 4 }
        let nuts = size.pocketSteps.reduce(0) { $0 + B.hexagon($1) * depth + B.area(size.clearance) * (4 - depth) }
        let drawn = try #require(r.sketches["labels"])
        let ink = drawn.solved.texts.flatMap { drawn.letterRegions(of: $0, parameters: r.parameters) }.reduce(0) { $0 + drawn.regions[$1].area }
        #expect(ink > 100)
        #expect(abs(board.volume - (whole - holes - nuts - ink * 0.6)) < 1, "\(board.volume)")
    }

    @Test func theStepsHoldTheStandardSizeAndTheNut() {
        for s in BoltSize.all {
            #expect(s.bitesSteps[2] == s.pilot && s.slidesSteps[2] == s.clearance && s.pocketSteps[0] == s.nutWidth)
            #expect(s.bitesSteps.last! < s.diameter && s.slidesSteps.first! > s.diameter, "\(s.name): one row holds the bolt, the other lets it go")
        }
    }

    @Test func theBoardFollowsItsParametersAndSurvivesSaving() throws {
        var doc = CADDocument.boltFitTest(try #require(BoltSize.named("M3")))
        doc = try CADDocument.decode(try doc.encoded())
        let i = try #require(doc.parameters.firstIndex { $0.name == "BoardThickness" })
        doc.parameters[i].expression = "6 mm"
        let r = Regenerator.regenerate(doc)
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(abs(try B.z(r, "board").hi - 6) < 0.01)
    }

    // MARK: What it finds

    @Test func aResultReachesTheHolesOfANewBolt() throws {
        let t = BoltTestResult(size: "M3", bites: 2.7, slides: 3.6, pressPocket: 5.7, slipPocket: 6.1)
        let tuned = try #require(t.tuning)
        #expect(tuned == BoltTuning(clearance: 3.6, pilot: 2.7, insert: 4.1, pressGap: 0.1) && t.slipGap == 0.3)
        let through = try Base.regen([B.block(10), B.bolt { $0.tuned = tuned; $0.nut = .hexPocket }])
        #expect(Base.close(try #require(through.body("b")).volume, 16000 - B.area(3.6) * 7.3 - B.hexagon(5.7) * 2.7))
        let plastic = try Base.regen(B.lidAndBox + [B.bolt(on: "lid") { $0.tuned = tuned; $0.hold = .plastic }])
        #expect(Base.close(try #require(plastic.body("lid")).volume, 6400 - B.area(3.6) * 4))
        #expect(Base.close(try #require(plastic.body("b")).volume, 32000 - B.area(2.7) * 9))
        let insert = try Base.regen(B.lidAndBox + [B.bolt(on: "lid") { $0.tuned = tuned; $0.hold = .insert; $0.length = "10 mm" }])
        #expect(Base.close(try #require(insert.body("b")).volume, 32000 - B.area(4.1) * 6.7 - B.area(3.6) * 0.3))
    }

    @Test func halfAResultLeavesTheRestStandard() throws {
        let tuned = try #require(BoltTestResult(size: "M3", slides: 3.5).tuning)
        #expect(tuned == BoltTuning(clearance: 3.5))
        let r = try Base.regen(B.lidAndBox + [B.bolt(on: "lid") { $0.tuned = tuned; $0.hold = .plastic }])
        #expect(Base.close(try #require(r.body("b")).volume, 32000 - B.area(2.6) * 9))
        #expect(BoltTestResult(size: "M3").tuning == nil)
    }

    /// The bolt check goes by the holes the bolt was made with, and lets a tested hole made with the Hole tool pass, too.
    @Test(arguments: BoltSize.all) func theBoltCheckIsQuietOnTestedHoles(_ size: BoltSize) throws {
        for t in Self.furthest(size) {
            let tuned = try #require(t.tuning), slip = BoltSize.expression(try #require(t.slipGap))
            for nut in [NutPlace.hexPocket, .squareSlot] {
                for fit in PocketFit.allCases {
                    let found = try BoltCheckTests.fit([B.block(14), B.bolt {
                        $0.size = size.name; $0.tuned = tuned; $0.nut = nut; $0.fit = fit; $0.slipGap = slip
                    }])
                    #expect(found.issues.isEmpty, "\(size.name) \(nut) \(fit): \(found.issues)")
                }
            }
            for hold in BoltHold.allCases where hold != .insert || size.insert != nil {
                // The lid is 4 mm thick: too thin to sink an M8 head into.
                for head in [BoltHead.socket, .flat] where size.heads[head] != nil && (head == .socket || size.diameter < 8) {
                    let found = try BoltCheckTests.fit(B.lidAndBox + [B.bolt(on: "lid") {
                        $0.size = size.name; $0.tuned = tuned; $0.hold = hold; $0.head = head
                    }])
                    // An M2 bolt is sold up to 20 mm: too short to go through both.
                    if hold != .passes || size.lengths.last! >= 24 + size.diameter { #expect(found.issues.isEmpty, "\(size.name) \(hold) \(head): \(found.issues)") }
                }
            }
            // Ready-made holes, and a bolt that knows of the test or not.
            for preset in HolePreset.all(fit: 0.2, bolts: Self.results(t)) where preset.screw == size.name {
                var hole = HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "20 mm", v: "20 mm")
                preset.apply(to: &hole)
                for tuning in [tuned, nil] {
                    let found = try BoltCheckTests.fit([B.block(16), Feature(id: "h", name: "Hole", .hole(hole)), B.inHole {
                        $0.size = size.name; $0.tuned = tuning
                        if preset.kind == .countersink { $0.head = .flat; $0.flipped = true }  // its head end, as a click there says
                    }])
                    #expect(found.issues.isEmpty, "\(preset.title) \(preset.diameter): \(found.issues)")                }
            }
        }
    }

    // MARK: Older files

    @Test func anOlderFileIsBuiltAsBefore() throws {
        // As a file from before the test was there: a bolt and a hole that say nothing of it.
        let bolt = #"{"face":{"body":"b","face":"b.top"},"u":"20 mm","v":"20 mm","inHole":false,"flipped":false,"size":"M3","head":"socket","sunk":false,"washer":false,"nut":"hexPocket","fit":"press","slipGap":"0.2 mm","hold":"passes"}"#
        let old = try JSONDecoder().decode(BoltFeature.self, from: Data(bolt.utf8))
        #expect(old.tuned == nil && old == BoltFeature(face: FaceRef(body: "b", face: "b.top"), u: "20 mm", v: "20 mm", nut: .hexPocket))
        let r = try Base.regen([B.block(10), Feature(id: "s", name: "Bolt", .bolt(old))])
        #expect(Base.close(try #require(r.body("b")).volume, 16000 - B.area(3.4) * 7.3 - B.hexagon(5.6) * 2.7))
        // And one without a result is written without a word of it, so an older app reads it.
        let written = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        #expect(!written.contains("tuned"))
        let hole = HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "0 mm", v: "0 mm")
        let text = String(decoding: try JSONEncoder().encode(hole), as: UTF8.self)
        #expect(!text.contains("screw"))
        #expect(try JSONDecoder().decode(HoleFeature.self, from: Data(text.utf8)) == hole)
    }
}

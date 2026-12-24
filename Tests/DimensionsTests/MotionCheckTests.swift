// Test ▸ Motion: a part's moving pieces taken through their way (what hits what, from where, how deep), a pin run through a
// push-push latch's groove, and the bodies that are only there to be bumped into (never exported).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct MotionCheckTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A 10 mm button at the bottom that ButtonPressed lifts, a pencil 5 mm above it, and a wall 2 mm beside it.
    private func button() -> CADDocument {
        func block(_ id: String, _ name: String, u: String, height: String) -> Feature {
            Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: u, width: "10 mm", length: "10 mm",
                                                                   height: height, operation: .newBody)))
        }
        var d = CADDocument()
        d.parameters = [Parameter("ButtonPressed", "0 mm"), Parameter("Travel", "8 mm")]
        d.features = [block("button", "Button", u: "0 mm", height: "10 mm"), block("pencil", "Pencil", u: "0 mm", height: "10 mm"),
                      block("wall", "Wall", u: "12 mm", height: "40 mm"),
                      Feature(id: "up", name: "Move1", .move(MoveFeature(bodies: ["pencil"], dz: "15 mm"))),
                      Feature(id: "press", name: "Move2", .move(MoveFeature(bodies: ["button"], dz: "ButtonPressed")))]
        d.bodyNames = ["button": "Button", "pencil": "Pencil", "wall": "Wall"]
        d.referenceBodies = ["pencil"]
        return d
    }

    // MARK: the move check

    @Test func theClashIsFoundWhereItStarts() throws {
        let doc = button()
        let o = try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "Travel", steps: 8, pairs: [.init("button", "wall")])
        #expect(o.steps.count == 9 && o.steps.allSatisfy { $0.problems.isEmpty })
        #expect(o.steps[5].clashes.isEmpty, "at 5 mm they only touch")
        let run = try #require(o.runs.first)
        #expect(o.runs.count == 1 && run.pair.joins("button", "pencil"))
        #expect(run.first == 6 && run.last == 8 && run.worst == 8 && abs(run.depth - 3) < 1e-6)
        let at = try #require(o.steps[8].clashes.first).at
        #expect(simd_distance(at, SIMD3(0, 0, 16.5)) < 1e-6, "\(at)")
        #expect(MotionCheck.line(run, o) == "Button hits Pencil (reference) after 6 mm and goes 3 mm into it")
        #expect(MotionCheck.verdict(o) == MotionCheck.line(run, o))
        #expect(MotionCheck.headline(o) == "Button hits Pencil (reference) after 6 mm")
        let gap = try #require(o.closest.first)
        #expect(abs(gap.gap.distance - 2) < 1e-6)
        #expect(doc.parameters[0].expression == "0 mm", "the part itself is not moved")
    }

    @Test func aClearWaySaysSo() throws {
        let o = try MotionCheck.run(button(), parameter: "ButtonPressed", from: "0", to: "4", steps: 4, pairs: [])
        #expect(!o.clashes && MotionCheck.verdict(o) == "Button moves 4 mm without hitting anything")
    }

    /// The one-word answer: green only when everything was looked at and has room.
    @Test func theAnswerIsGoodOnlyWhenAllOfItWasChecked() throws {
        func answer(_ doc: CADDocument, to: String) throws -> (words: String, tone: PanelTone) {
            MotionCheck.answer(try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: to, steps: 4, pairs: []))
        }
        var doc = button()
        #expect(try answer(doc, to: "8") == ("It hits", .bad))
        #expect(try answer(doc, to: "4") == ("Moves freely", .good))
        doc.hidden = ["wall"]
        #expect(try answer(doc, to: "4") == ("Partly checked", .caution), "a hidden piece was left out")
        var o = try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "4", steps: 4, pairs: [])
        o.tight = [.init(pair: .init("button", "pencil"), distance: 0.1, value: 4)]
        #expect(MotionCheck.answer(o) == ("Too close", .caution), "what was found comes before what was left out")
    }

    /// Motion is offered where something can move; elsewhere the Test panel is about strength alone.
    @Test func motionIsOfferedOnlyWhereSomethingMoves() async throws {
        let moving = DocumentModel(document: button())
        try await settle(moving)
        #expect(moving.offersMotion)
        var still = button()
        still.features.removeLast(2)
        still.parameters = []
        let pieces = DocumentModel(document: still)
        try await settle(pieces)
        #expect(pieces.offersMotion, "one of several pieces can be made to move there")
        still.features.removeLast()
        let model = DocumentModel(document: still)
        try await settle(model)
        model.setWorkspace(.test)
        #expect(!model.offersMotion)
        model.openTest(.motion)
        #expect(model.offersMotion, "asked for in the View menu, it is there, with the way back")
        #expect(MotionToolbar.statusText(model).isEmpty && model.motionMissing != nil)
    }

    /// A hidden body is a leftover and is not bumped into, but a hidden reference is.
    @Test func hiddenBodiesCountOnlyAsReferences() throws {
        var doc = button()
        doc.hidden = ["pencil"]
        #expect(try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "8", steps: 4, pairs: []).clashes)
        doc.referenceBodies = []
        #expect(try !MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "8", steps: 4, pairs: []).clashes)
    }

    /// Two real things in each other (a plug in its socket) are no clash, and a name that says it already is not marked twice.
    @Test func referencesDoNotClashWithEachOther() throws {
        var doc = button()
        doc.referenceBodies = ["pencil", "button"]
        #expect(try !MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "8", steps: 4, pairs: []).clashes)
        doc.referenceBodies = ["pencil"]
        doc.bodyNames["pencil"] = "Pencil (reference)"
        let o = try MotionCheck.run(doc, parameter: "ButtonPressed", from: "0", to: "8", steps: 8, pairs: [])
        #expect(MotionCheck.verdict(o) == "Button hits Pencil (reference) after 6 mm and goes 3 mm into it")
    }

    @Test func whatCannotBeCheckedIsSaidPlainly() throws {
        #expect(throws: MotionCheck.Failure.noParameter("Gone")) {
            try MotionCheck.run(button(), parameter: "Gone", from: "0", to: "8", steps: 4, pairs: [])
        }
        #expect(throws: MotionCheck.Failure.badRange("3")) {
            try MotionCheck.run(button(), parameter: "ButtonPressed", from: "3", to: "3", steps: 4, pairs: [])
        }
        #expect(throws: CancellationError.self) {
            try MotionCheck.run(button(), parameter: "ButtonPressed", from: "0", to: "8", steps: 4, pairs: [], stop: { true })
        }
        var one = button()
        one.features = [one.features[0], one.features[4]]
        #expect(throws: MotionCheck.Failure.tooFewBodies) {
            try MotionCheck.run(one, parameter: "ButtonPressed", from: "0", to: "8", steps: 2, pairs: [])
        }
    }

    /// Run in the app: the view shows the part at the worst step, the marks say how deep, and going back shows it as it is.
    @Test func theViewShowsTheStep() async throws {
        let model = DocumentModel(document: button())
        try await settle(model)
        model.openTest(.motion)
        model.editMotion("Motion") { $0.parameter = "ButtonPressed"; $0.to = "Travel"; $0.steps = 8 }
        model.runMotionCheck()
        await model.motion.task?.value
        model.stopMotionPlay()
        #expect(model.motion.message == nil && !model.motion.running && model.motion.step == 8)
        func top() -> Float {
            let p = model.visibleMeshes.first { $0.id == "button" }!.mesh.positions
            return stride(from: 2, to: p.count, by: 3).map { p[$0] }.max()!
        }
        #expect(abs(top() - 18) < 1e-4, "pressed in the view")
        #expect(model.motionMarks.map(\.kind) == [.clash(label: "3 mm", pair: .init("button", "pencil"))])
        model.showMotionStep(2)
        #expect(abs(top() - 12) < 1e-4 && model.motionMarks.isEmpty)
        model.setTestMode(.strength)
        #expect(abs(top() - 10) < 1e-4, "the part as it is")
        model.setTestMode(.motion)
        model.mutate("Longer way") { $0.parameters[1].expression = "9 mm" }
        try await settle(model)
        #expect(model.motionStale && model.shownMotionStep == nil)
        #expect(abs(top() - 10) < 1e-4)
    }

    // MARK: the track check

    /// The pencil dock's latch groove: its outer wall and the heart in the middle, pressed along +u (13.65 mm).
    private static let latch: [[SIMD2<Double>]] = [
        [(0.65, 2.75), (-12.454, 2.75), (-13.704, 1.25), (-14.6, 1.25), (-14.6, -0.45), (-12.6, 0.05), (-14.0, -2.35), (-14.6, -2.35),
         (-14.6, -4.35), (-3.08, -4.35), (0.65, 0.8)],
        [(-3.446, -0.2), (-4.9, 1.15), (-11.3, 1.15), (-9.2, -1.2), (-11.65, -1.3), (-11.65, -2.45), (-4.6, -2.45)],
    ].map { $0.map { SIMD2(-$0.0, $0.1) } }

    @Test func theLatchLocksAndLetsGo() throws {
        let o = try TrackCheck.run(TrackGroove(outlines: Self.latch), pinDiameter: 1.3, travel: 13.65, cycles: 3)
        #expect(o.strokes.count == 6 && !o.jammed, "\(o.strokes.map(TrackCheck.line))")
        #expect(o.strokes[0].end == .travelEnd)
        #expect(o.strokes[1].end == .locks && abs(o.strokes[1].at - 10.6) < 0.4, "\(o.strokes[1])")
        #expect(o.strokes[3].end == .released, "the second press lets it go")
        #expect(o.strokes[5].end == .locks, "and the third locks again")
        #expect(TrackCheck.verdict(o).hasPrefix("Works as a latch: press 1 locks at 10.") && TrackCheck.verdict(o).hasSuffix("press 2 lets go"))
    }

    /// One wall too steep for the pin: it jams, and the check says where and why.
    @Test func aWallTooSteepJams() throws {
        let o = try TrackCheck.run(TrackGroove(outlines: Self.latch), pinDiameter: 1.3, travel: 13.65, cycles: 2, stopsAt: 45)
        #expect(o.jammed, "\(o.strokes.map(TrackCheck.line))")
        // The same groove with one wall turned steeper, at the usual limit.
        let ramp = [SIMD2(0.0, 0.0), SIMD2(10, 0), SIMD2(11, 4), SIMD2(20, 4), SIMD2(20, 7), SIMD2(8, 7), SIMD2(8, 2), SIMD2(0, 2)]
        let steep = try TrackCheck.run(TrackGroove(outlines: [ramp]), pinDiameter: 1, travel: 15, cycles: 1)
        guard case .jam(.tooSteep(let degrees))? = steep.strokes.first?.end else { Issue.record("\(steep.strokes)"); return }
        #expect(abs(degrees - 76) < 1.5, "a wall of 1 in 4 stands 76° off: \(degrees)")
        #expect(TrackCheck.verdict(steep).contains("too steep"))
        let gentle = [SIMD2(0.0, 0.0), SIMD2(6, 0), SIMD2(12, 4), SIMD2(20, 4), SIMD2(20, 7), SIMD2(5, 7), SIMD2(5, 2), SIMD2(0, 2)]
        let passes = try TrackCheck.run(TrackGroove(outlines: [gentle]), pinDiameter: 1, travel: 15, cycles: 1)
        #expect(passes.strokes.first?.end == .travelEnd && abs(passes.steepest - 33.7) < 2, "\(passes)")
    }

    @Test func aGapNarrowerThanThePinJams() throws {
        let neck = [SIMD2(0.0, 0.0), SIMD2(10, 0), SIMD2(12, 1), SIMD2(20, 1), SIMD2(20, 1.8), SIMD2(12, 1.8), SIMD2(10, 3), SIMD2(0, 3)]
        let o = try TrackCheck.run(TrackGroove(outlines: [neck]), pinDiameter: 1, travel: 15, cycles: 1)
        #expect(o.strokes.first?.end == .jam(.tooNarrow), "\(o.strokes)")
        #expect(throws: TrackCheck.Failure.doesNotFit) { try TrackCheck.run(TrackGroove(outlines: [neck]), pinDiameter: 5, travel: 15, cycles: 1) }
    }

    /// The latch drawn as a sketch, pressed along −x as in the dock: the same answer as from its corners.
    private func latchSketch() -> CADDocument {
        var s = Sketch()
        for line in Self.latch {
            let ids = line.map { s.addPoint(-$0.x, $0.y) }
            for i in ids.indices { _ = s.addLine(ids[i], ids[(i + 1) % ids.count]) }
        }
        var d = CADDocument()
        d.features = [Feature(id: "track", name: "Latch track", .sketch(SketchFeature(plane: .xy, sketch: s)))]
        d.motion.track.groove = .sketch("track")
        d.motion.track.pinDiameter = 1.3
        d.motion.track.direction = .minusX
        d.motion.track.travel = 13.65
        return d
    }

    @Test func theLatchRunsFromItsSketch() async throws {
        let model = DocumentModel(document: latchSketch())
        try await settle(model)
        let setup = model.document.motion.track, result = try #require(model.result), groove = try #require(setup.groove)
        let walls = try DocumentModel.trackGroove(groove, direction: setup.direction.vector, in: result)
        let o = try TrackCheck.run(walls, pinDiameter: setup.pinDiameter, travel: setup.travel, cycles: setup.cycles)
        #expect(o.locks && !o.jammed && abs(o.strokes[1].at - 10.6) < 0.4, "\(o.strokes.map(TrackCheck.line))")
        #expect(abs(o.strokes[1].point.x + 10.6) < 1, "it is caught on the part: \(o.strokes[1].point)")
        #expect(throws: DocumentModel.TrackGrooveError.self, "into the groove, not along it") {
            try DocumentModel.trackGroove(groove, direction: SIMD3(0, 0, 1), in: result)
        }
    }

    // MARK: reference bodies and the file

    @Test func aReferenceIsNeverExported() async throws {
        let model = DocumentModel(document: button())
        try await settle(model)
        #expect(model.bodiesToExport(nil).map(\.id) == ["button", "wall"])
        #expect(model.bodiesToExport(["pencil"]).isEmpty)
        #expect(model.onlyReferences(["pencil"])?.message.contains("Pencil") == true && model.onlyReferences(nil) == nil)
        model.setReference(["pencil"], false)
        #expect(model.bodiesToExport(nil).count == 3)
    }

    @Test func theFileKeepsTheMotionSetup() throws {
        var doc = button()
        doc.motion.parameter = "ButtonPressed"
        doc.motion.to = "Travel"
        doc.motion.pairs = [.init("button", "wall")]
        doc.motion.track.groove = .face(FaceRef(body: "wall", face: "f0"))
        let data = try JSONEncoder().encode(doc)
        let back = try JSONDecoder().decode(CADDocument.self, from: data)
        #expect(back.motion == doc.motion && back.referenceBodies == ["pencil"])
        // A file from before has neither, and a part that uses neither writes neither.
        doc.motion = MotionSetup(); doc.referenceBodies = []
        let plain = try JSONEncoder().encode(doc), text = String(decoding: plain, as: UTF8.self)
        #expect(!text.contains("\"motion\"") && !text.contains("referenceBodies"))
        let old = try JSONDecoder().decode(CADDocument.self, from: plain)
        #expect(old.motion == MotionSetup() && old.referenceBodies.isEmpty)
    }

    // MARK: from Claude

    @Test func bothChecksAnswerOverMCP() async throws {
        let rig = AIServiceTests.Rig()
        var doc = button()
        doc.features += latchSketch().features
        let (id, model) = await rig.open(doc)
        try await settle(model)
        let server = AITools.makeServer(service: rig.service, version: "test")
        func call(_ name: String, _ arguments: JSONValue) async throws -> JSONValue {
            let request: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": arguments]]
            let data = try #require(await server.handle(Data(request.text().utf8)))
            return try #require(try JSONDecoder().decode(JSONValue.self, from: data)["result"])
        }
        let revision = model.documentRevision
        let move = try await call("check_motion", ["document_id": .string(id), "parameter": "ButtonPressed", "from": 0, "to": "Travel", "steps": 8,
                                                   "pairs": [["button", "wall"]]])
        let moved = try #require(move["structuredContent"], "\(move)")
        #expect(move["isError"] == nil && moved["clear"] == false)
        #expect(moved["clashes"]?.array?.count == 1 && moved["clashes"]?.array?.first?["from"]?.number == 6)
        #expect(moved["gaps"]?.array?.first?["distance"]?.number == 2)
        let track = try await call("check_track", ["document_id": .string(id), "groove": "track", "pin_diameter": 1.3, "direction": "-x", "travel": 13.65])
        #expect(track["isError"] == nil && track["structuredContent"]?["locks"] == true && track["structuredContent"]?["jammed"] == false, "\(track)")
        let strict = try await call("check_track", ["document_id": .string(id), "groove": "track", "pin_diameter": 1.3, "direction": "-x", "travel": 13.65,
                                                    "steepest_wall": 45])
        #expect(strict["structuredContent"]?["jammed"] == true)
        #expect(try await call("check_motion", ["document_id": .string(id), "parameter": "Gone", "from": 0, "to": 8])["isError"] == true)
        #expect(try await call("check_track", ["document_id": .string(id), "groove": "gone", "pin_diameter": 1, "direction": "+x", "travel": 5])["isError"] == true)
        #expect(model.documentRevision == revision, "nothing was changed")
        let refused = try await call("export_file", ["document_id": .string(id), "bodies": ["pencil"], "format": "stl"])
        #expect(refused["isError"] == true, "a reference is not exported: \(refused)")
    }
}

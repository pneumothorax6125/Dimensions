// Test ▸ Motion's animation: the part goes in and back out once for every press, smoothly between the steps that were checked.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@MainActor @Suite struct MotionPlayTests {
    /// A 10 mm button that ButtonPressed lifts towards a pencil 5 mm above it, pressed `presses` times.
    private func model(presses: Int) async throws -> DocumentModel {
        func block(_ id: String, _ name: String) -> Feature {
            Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "10 mm", operation: .newBody)))
        }
        var d = CADDocument()
        d.parameters = [Parameter("ButtonPressed", "0 mm")]
        d.features = [block("button", "Button"), block("pencil", "Pencil"),
                      Feature(id: "up", name: "Move1", .move(MoveFeature(bodies: ["pencil"], dz: "15 mm"))),
                      Feature(id: "press", name: "Move2", .move(MoveFeature(bodies: ["button"], dz: "ButtonPressed")))]
        d.motion.parameter = "ButtonPressed"
        d.motion.to = "8"
        d.motion.steps = 5
        d.motion.presses = presses
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.openTest(.motion)
        return model
    }

    private func bottom(_ model: DocumentModel, _ id: FeatureID) -> Double? {
        guard let m = model.visibleMeshes.first(where: { $0.id == id })?.mesh else { return nil }
        return stride(from: 2, to: m.positions.count, by: 3).map { Double(m.positions[$0]) }.min()
    }

    // MARK: clicked in the view

    private func click(_ model: DocumentModel, _ id: FeatureID) throws {
        let body = try #require(model.meshes.firstIndex { $0.id == id })
        model.click(PickID(body: body, face: 0), additive: false)
    }

    /// Waits until what moves stands still.
    private func rest(_ model: DocumentModel) async throws {
        for _ in 0..<200 where model.motion.rideTask != nil && model.motionPositions == nil { try await Task.sleep(for: .milliseconds(10)) }
        for _ in 0..<200 where model.motion.playing != nil { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// A click presses the piece in and another lets it out, without any check having been run. What stands still stays.
    @Test func aClickPressesAndAnotherLetsOut() async throws {
        let model = try await model(presses: 1)
        try click(model, "button")
        try await rest(model)
        #expect(abs((bottom(model, "button") ?? -1) - 8) < 1e-3, "in")
        #expect(model.motion.outcome == nil, "nothing was checked")
        try click(model, "pencil")
        try await rest(model)
        #expect(abs((bottom(model, "button") ?? -1) - 8) < 1e-3, "the pencil is no button")
        try click(model, "button")
        try await rest(model)
        #expect(abs(bottom(model, "button") ?? -1) < 1e-3, "out")
        #expect(model.document.parameters[0].expression == "0 mm", "the part itself is as it was")
    }

    /// A piece pressed, then another hidden (here or in another workspace): it came back whole until the next press.
    @Test(arguments: [Workspace.test, .design]) func whatIsHiddenAfterAPressIsNotDrawn(hiddenIn: Workspace) async throws {
        let model = try await model(presses: 1)
        try click(model, "button")
        try await rest(model)
        model.setWorkspace(hiddenIn)
        model.setHidden(["pencil"], true)
        for _ in 0..<1000 where model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        model.setWorkspace(.test)
        #expect(model.motionOpen)
        #expect(model.visibleMeshes.map(\.id) == ["button"], "hidden before the next press")
        #expect(abs((bottom(model, "button") ?? -1) - 8) < 1e-3, "and the button stays in")
        model.setHidden(["pencil"], false)
        for _ in 0..<1000 where model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        #expect(Set(model.visibleMeshes.map(\.id)) == ["button", "pencil"], "and shown again at once")
    }

    // MARK: looking inside

    /// Section Analysis is there without leaving Motion: it asks where to cut, and that click cuts rather than presses.
    @Test func aSectionIsCutWithoutLeavingMotion() async throws {
        let model = try await model(presses: 1)
        #expect(MotionToolbar(model: model).sections.map(\.id) == ["make", "run", "section"])
        try click(model, "button")  // picks it too; that is no answer to where to cut
        try await rest(model)
        model.setSectionAnalysis(true)
        #expect(model.motionOpen && model.pendingTool == .sectionAnalysis && model.section == nil)
        model.click(OriginPlane.xz.pickID, additive: false)
        #expect(model.motionOpen && model.sectionActive && model.pendingTool == nil)
        #expect(abs((bottom(model, "button") ?? -1) - 8) < 1e-3, "it stays pressed in")
        try click(model, "button")
        try await rest(model)
        #expect(abs(bottom(model, "button") ?? -1) < 1e-3 && model.sectionActive, "pieces are pressed with the cut showing")
        model.setSectionAnalysis(false)
        #expect(!model.sectionActive && model.motionOpen)
    }

    /// Of two questions at once only the last is asked, and going to Strength asks neither.
    @Test func aSectionAndAMoveAreNotAskedForTogether() async throws {
        let model = try await model(presses: 1)
        model.startMakingMove()
        model.setSectionAnalysis(true)
        #expect(model.makingMove == nil && model.pendingTool == .sectionAnalysis)
        model.startMakingMove()
        #expect(model.makingMove != nil && model.pendingTool == nil)
        model.chooseSectionPlane()
        #expect(model.makingMove == nil && model.pendingTool == .sectionAnalysis)
        model.setTestMode(.strength)
        #expect(model.pendingTool == nil)
    }

    /// Clicked again on its way in, it turns back from where it is.
    @Test func aClickHalfwayTurnsItBack() async throws {
        let model = try await model(presses: 1)
        model.prepareMotion()
        try await rest(model)
        try click(model, "button")
        try await Task.sleep(for: .milliseconds(150))
        let at = model.motion.at
        try click(model, "button")
        #expect(at > 0 && at < 1 && model.motion.playing?.start == at && model.motion.playing?.end == 0)
    }

    /// Changed while a piece is in: it is drawn as it is now, not as it was pressed.
    @Test func aChangedPartIsNotShownAsItWas() async throws {
        let model = try await model(presses: 1)
        try click(model, "button")
        try await rest(model)
        model.mutate("Lift") { $0.parameters[0].expression = "2 mm" }
        for _ in 0..<1000 where model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        #expect(abs((bottom(model, "button") ?? -1) - 2) < 1e-3)
    }

    /// Fifty presses are all played, without a check, and don't take minutes.
    @Test func fiftyPressesPlayWithoutACheck() async throws {
        let model = try await model(presses: 50)
        model.prepareMotion()
        try await rest(model)
        model.playMotion()
        let play = try #require(model.motion.playing)
        #expect(play.presses == 50 && play.seconds < 21)
        #expect(play.press(at: play.seconds) == 50)
        model.endMotionPlay()
    }

    // MARK: found by itself

    /// Of a long list, the parameter that presses is found, and how far it goes from its note. Pulling asunder is not a press.
    @Test func whatMovesIsFoundWithoutAsking() async throws {
        var d = try await model(presses: 1).document
        d.motion = MotionSetup()
        d.bodyNames = ["button": "Button", "pencil": "Pencil"]
        d.parameters[0].comment = "0 = out. Set to PlugTravel to see it pressed in"
        d.parameters = [Parameter("Explode", "0 mm"), Parameter("Wall", "2 mm")] + d.parameters + [Parameter("PlugTravel", "8.15 mm")]
        d.features.append(Feature(id: "apart", name: "Move3", .move(MoveFeature(bodies: ["pencil"], dx: "Explode"))))
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        model.openTest(.motion)
        model.prepareMotion()
        #expect(model.motionSetup.parameter == "ButtonPressed" && model.motionSetup.to == "PlugTravel")
        #expect(model.document.motion.parameter.isEmpty, "looking changes no document")
        try click(model, "button")
        try await rest(model)
        #expect(abs((bottom(model, "button") ?? -1) - 8.15) < 1e-3)
        #expect(model.motionLeadName == "Button" && model.moverTitle("ButtonPressed") == "Button (ButtonPressed)")
        // 50 typed as the distance is told apart from 50 presses.
        model.editMotion("Travel") { $0.to = "50" }
        #expect(model.motionTravelDiffers?.travel == "8.15 mm" && model.motionTravelDiffers?.typed == "50 mm")
    }

    /// "flange stands this far above the block" was read as: it moves by the parameter called block, 100 mm.
    @Test func anOrdinaryWordInANoteIsNoTravel() {
        func travel(_ note: String, _ other: String) -> String? {
            var d = CADDocument()
            d.parameters = [Parameter("gap", "2 mm", comment: note), Parameter(other, "100 mm")]
            return DocumentModel(document: d).motionTravel(of: "gap")
        }
        #expect(travel("flange stands this far above the block", "block") == nil)
        #expect(travel("flange stands this far above block_h", "block_h") == nil)
        #expect(travel("sits next to block", "block") == nil)
        #expect(travel("0 = shut. Set to reach to see it open", "reach") == "reach")
        #expect(travel("goes from 0 to MaxLift", "MaxLift") == "MaxLift")
    }

    // MARK: played

    /// Ten presses are ten times all the way in and ten times back out.
    @Test func everyPressGoesInAndOut() {
        let play = MotionPlay(presses: 10, end: 0)
        var ins = 0, outs = 0, wasIn = false, biggest = 0.0, last = 0.0
        for t in stride(from: 0, through: play.seconds, by: 1.0 / 120) {
            let f = play.fraction(at: t)
            biggest = max(biggest, abs(f - last)); last = f
            if !wasIn, f > 0.99 { ins += 1; wasIn = true }
            if wasIn, f < 0.01 { outs += 1; wasIn = false }
        }
        #expect(ins == 10 && outs == 10)
        #expect(biggest < 0.05, "no jumps")
        #expect(play.press(at: 0) == 1 && play.press(at: play.seconds) == 10)
        #expect(play.fraction(at: play.seconds + 1) == 0)
    }

    /// To end where something clashes, it goes there from the outside, and does not jump.
    @Test func itEndsWhereItIsAsked() {
        let play = MotionPlay(presses: 1, end: 0.6)
        #expect(abs(play.fraction(at: play.seconds) - 0.6) < 1e-9)
        #expect(play.seconds > MotionPlay(presses: 1, end: 0).seconds)
    }

    /// Between two steps the button is drawn in between, and what stands still stays.
    @Test func theButtonIsDrawnBetweenTheSteps() async throws {
        let model = try await model(presses: 1)
        model.motion.outcome = try MotionCheck.run(model.document, parameter: "ButtonPressed", from: "0", to: "8", steps: 5, pairs: [])
        let before = model.sceneRevision
        model.showMotionFrame(0.3)
        #expect(abs((bottom(model, "button") ?? -1) - 2.4) < 1e-4)
        #expect(abs((bottom(model, "pencil") ?? -1) - 15) < 1e-4)
        #expect(model.sceneRevision > before)
    }

    /// Running the check plays the presses by itself; Stop goes to where it would have ended, the deepest clash.
    @Test func aRunPlaysThePresses() async throws {
        let model = try await model(presses: 10)
        model.runMotionCheck()
        for _ in 0..<2000 where model.motion.running { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.motion.playing?.presses == 10)
        var seen: Set<Int> = []
        // With the other tests keeping the Mac busy, only a few looks may fit in one run of it: then it is played again.
        let worst = try #require(model.motion.outcome?.hits.first?.worst)
        for _ in 0..<2000 where seen.count <= 5 {
            if model.motion.playing == nil { model.playMotion(endingAt: worst) }
            try await Task.sleep(for: .milliseconds(20))
            if model.motion.playing != nil, let z = bottom(model, "button") { seen.insert(Int(z * 100)) }
        }
        #expect(seen.count > 5, "it moves")
        model.stopMotionPlay()
        #expect(model.motion.playing == nil && model.motion.step == model.motion.outcome?.hits.first?.worst)
        #expect(abs((bottom(model, "button") ?? -1) - 8) < 1e-4)
    }

    /// Touching the slider, or changing the part, ends it.
    @Test func theSliderTakesOver() async throws {
        let model = try await model(presses: 3)
        model.motion.outcome = try MotionCheck.run(model.document, parameter: "ButtonPressed", from: "0", to: "8", steps: 5, pairs: [])
        model.playMotion()
        #expect(model.motion.playing != nil)
        model.showMotionStep(1)
        #expect(model.motion.playing == nil && model.motion.step == 1)
        #expect(abs((bottom(model, "button") ?? -1) - 1.6) < 1e-4)
        model.playMotion()
        model.editMotion("Motion Range") { $0.to = "6" }
        #expect(model.motion.playing == nil && model.motion.step == nil)
    }
}

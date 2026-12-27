// Print ▸ Test Piece from the click to the corrected design, and the clearance remembered for a filament, wherever something is made with it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct FitSpotToolTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func rod(_ id: String, _ d: String, _ h: String, cut: String? = nil) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "20 mm", height: h, diameter: d,
                                                              operation: cut == nil ? .newBody : .cut, target: cut)))
    }

    /// A peg in the hole of a plate, both in PETG HF.
    private func pegModel(hole: String = "Peg + 2 * Clearance") async throws -> DocumentModel {
        var d = CADDocument(parameters: [Parameter("Peg", "8 mm"), Parameter("Clearance", "0.2 mm")],
                            features: [Feature(id: "plate", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "120 mm", length: "80 mm", height: "10 mm"))),
                                       rod("hole", hole, "11 mm", cut: "plate"), rod("peg", "Peg", "40 mm")])
        d.bodyNames = ["plate": "Dock", "peg": "Plug"]
        d.bodyFilaments = ["plate": "PETG HF", "peg": "PETG HF"]
        d.printChoices.walls = 4
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    private func wall(_ model: DocumentModel, _ id: String) throws -> PickID {
        let mesh = try #require(model.meshes.first { $0.id == id }), body = try #require(model.result?.body(id))
        return PickID(body: mesh.index, face: try #require(mesh.mesh.faceNames.firstIndex { (try? body.measure(.face($0)).geometry) == .cylinder }))
    }

    /// The pointer over a point of the design, seen in Print from above and aslant.
    private func aim(_ model: DocumentModel, at p: SIMD3<Double>, of id: String, from way: SIMD3<Double>) throws {
        let pose = try #require(model.printScene?.pose(of: id))
        model.clickRay = (pose.point(p) - pose.turn.act(way) * 50, pose.turn.act(way))
    }

    private func pickHole(_ model: DocumentModel) throws {
        model.setWorkspace(.print)
        model.startFitPiece()
        #expect(model.pickingFitSpot && !model.showFitPiece && model.cursorPrompt == DocumentModel.fitSpotPrompt)
        // The far wall of the hole, a quarter of the way down.
        try aim(model, at: SIMD3(24.2, 0, 7.5), of: "plate", from: simd_normalize(SIMD3(1, 0, -1)))
        model.click(try wall(model, "plate"), additive: false)
    }

    @Test func aSpotIsPickedInPrintAndKeptWithThePart() async throws {
        let model = try await pegModel(), undo = UndoManager()
        model.undoManager = undo
        let features = model.document.features
        try pickHole(model)
        #expect(!model.pickingFitSpot && model.showFitPiece)
        let spot = try #require(model.fitSpot)
        #expect(spot.face.body == "plate" && abs(spot.at.x - 1) < 0.01 && abs(spot.at.z - 0.75) < 0.01, "\(spot.at)")
        let reading = await model.fitReading(spot)
        #expect(reading.words == "Plug goes into Dock here. The gap in the design is 0.2 mm on each side." && reading.problem == nil)
        #expect(model.document.features == features && !model.isRegenerating)
        #expect(try CADDocument.decode(try model.document.encoded()).fitSpots == model.document.fitSpots)
        undo.undo()
        #expect(model.document.fitSpots.isEmpty)
    }

    /// "It was too tight" in the print log: a click on the hole notes the gap for the filament and offers the size to change.
    @Test func aPrintThatWasTooTightCorrectsTheFit() async throws {
        try await withOwnPrinterSettings { _ in
            let model = try await pegModel()
            try #require(model.fix(for: .tight)).act()
            #expect(model.pickingFitSpot && model.cursorPrompt == "Click the hole or the wall that was too tight")
            try aim(model, at: SIMD3(24.2, 0, 7.5), of: "plate", from: simd_normalize(SIMD3(1, 0, -1)))
            model.click(try wall(model, "plate"), additive: false)
            #expect(!model.pickingFitSpot && model.faultPick == nil && model.showFitPiece)
            for _ in 0..<2000 where model.fitSpot?.answer == nil { try await Task.sleep(for: .milliseconds(5)) }
            let spot = try #require(model.fitSpot)
            #expect(spot.answer == .tooTight && spot.piece?.filament == "PETG HF")
            #expect(Preferences.filamentFitResults["PETG HF"]?.clearance == 0.25)
            let change = await model.fitCorrection(spot, await model.fitReading(spot))?.change
            #expect(change?.title == "Change Clearance: 0.2 mm → 0.25 mm")
        }
    }

    /// "It broke": the place clicked is printed solid.
    @Test func whereItBrokeIsPrintedSolid() async throws {
        let model = try await pegModel(), undo = UndoManager()
        model.undoManager = undo
        try #require(model.fix(for: .broke)).act()
        #expect(model.cursorPrompt == "Click where it broke")
        try aim(model, at: SIMD3(24.2, 0, 7.5), of: "plate", from: simd_normalize(SIMD3(1, 0, -1)))
        model.click(try wall(model, "plate"), additive: false)
        let spot = try #require(model.solidSpots.first)
        #expect(spot.body == "plate" && simd_distance(spot.at, SIMD3(24.2, 0, 7.5)) < 0.05 && spot.walls == 6 && spot.radius >= 8, "\(spot)")
        #expect(model.document.fitSpots.isEmpty && !model.pickingFitSpot)
        undo.undo()
        #expect(model.solidSpots.isEmpty)
    }

    @Test func aClickThatIsNoAnswerKeepsAsking() async throws {
        let model = try await pegModel()
        model.mutate("Reference") { $0.referenceBodies = ["peg"] }
        model.setWorkspace(.print)
        model.startFitPiece()
        model.click(try wall(model, "peg"), additive: false)
        #expect(model.pickingFitSpot && model.fitSpotPrompt.contains("isn't printed") && model.document.fitSpots.isEmpty)
        model.toggleFitPiece(true)
        #expect(!model.pickingFitSpot && !model.showFitPiece, "the button pressed again stops it")
    }

    @Test func theTestPieceIsAPartOfItsOwn() async throws {
        let model = try await pegModel()
        try pickHole(model)
        let before = model.document
        var opened: [CADDocument] = []
        #expect(await model.openFitPiece(try #require(model.fitSpot).id) { opened.append($0) } == nil)
        #expect(model.document.features == before.features && model.document.parameters == before.parameters && model.bodies.count == 2)
        #expect(model.fitSpot?.piece == .init(gap: 0.2, filament: "PETG HF"))
        let piece = DocumentModel(document: try CADDocument.decode(try #require(opened.first).encoded()))
        try await settle(piece)
        #expect(piece.bodies.map(\.name) == ["Dock, test piece", "Plug, test piece"])
        #expect(piece.bodies.allSatisfy { piece.filamentLine(of: $0.id) == "PETG HF" } && piece.document.printChoices.walls == 4)
        // It lies on the bed as it was cut, and prints without a hitch.
        let scene = try #require(piece.printScene)
        #expect(scene.ids.allSatisfy { scene.way(of: $0) == .asDrawn } && scene.placedSizes.allSatisfy { $0.max() < 21 })
        let found = piece.printFindings()
        #expect(!found.contains { ["OVERHANG", "TOO_BIG", "FEATURE_ERROR", "INVALID_BODY"].contains($0.code) }, "\(found)")
    }

    @Test func tooTightAndLooseCorrectTheDesignOnOneClickAndOneUndo() async throws {
        try await withOwnPrinterSettings { _ in
            for (answer, to) in [(FitAnswer.tooTight, 0.25), (.loose, 0.15)] {
                let model = try await pegModel(), undo = UndoManager()
                undo.groupsByEvent = false
                model.undoManager = undo
                func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }
                undo.beginUndoGrouping()
                try pickHole(model)
                let id = try #require(model.fitSpot).id
                _ = await model.openFitPiece(id) { _ in }
                model.answerFit(id, answer)
                undo.endUndoGrouping()
                let before = model.document
                let spot = try #require(model.fitSpot), reading = await model.fitReading(spot)
                let change = try #require(await model.fitCorrection(spot, reading)?.change)
                #expect(change.title == "Change Clearance: 0.2 mm → \(to) mm" && model.document == before, "only offered")
                step { model.applyFitCorrection(change) }
                try await settle(model)
                let after = await model.fitReading(spot)
                #expect(abs((after.gap?.each ?? 0) - to) < 1e-4)
                let done = await model.fitCorrection(spot, after)
                #expect(done?.change == nil && done?.words.contains("Open a new test piece") == true)
                undo.undo()
                try await settle(model)
                #expect(model.document == before)
            }
        }
    }

    @Test func aFitWithoutAParameterIsLeftAloneAndSaidInWords() async throws {
        try await withOwnPrinterSettings { _ in
            let model = try await pegModel(hole: "8.4 mm")
            try pickHole(model)
            let id = try #require(model.fitSpot).id
            _ = await model.openFitPiece(id) { _ in }
            model.answerFit(id, .tooTight)
            let before = model.document, spot = try #require(model.fitSpot)
            let correction = try #require(await model.fitCorrection(spot, await model.fitReading(spot)))
            #expect(correction.change == nil && correction.target == 0.25 && model.document == before)
            #expect(correction.words.hasSuffix("In the design, make the opening in Dock 0.1 mm wider (0.05 mm on each side), or Plug 0.1 mm narrower."), "\(correction.words)")
        }
    }

    /// A real plug that is not in the design: the piece is cut, and nothing is claimed about the gap or the filament.
    @Test func aHoleForSomethingNotDrawnHasNoNumber() async throws {
        try await withOwnPrinterSettings { _ in
            let model = try await pegModel()
            model.mutate("Delete") { $0.features.removeLast() }
            try await settle(model)
            try pickHole(model)
            let id = try #require(model.fitSpot).id
            var opened: [CADDocument] = []
            _ = await model.openFitPiece(id) { opened.append($0) }
            #expect(opened.first?.features.count == 1)
            model.answerFit(id, .tooTight)
            let spot = try #require(model.fitSpot), correction = await model.fitCorrection(spot, await model.fitReading(spot))
            #expect(correction == FitCorrection(target: nil, words: "In the design, make the opening in Dock 0.1 mm wider (0.05 mm on each side)."))
            #expect(Preferences.filamentFitResults.isEmpty)
        }
    }

    @Test func aFilamentsClearanceOutlivesTheAppAndTheOthersKeepTheGeneralOne() async throws {
        try await withOwnPrinterSettings { settings in
            settings.set(0.3, forKey: Preferences.fitClearance)
            let model = try await pegModel()
            try pickHole(model)
            let id = try #require(model.fitSpot).id
            _ = await model.openFitPiece(id) { _ in }
            #expect(model.fitClearance(of: "plate") == 0.3 && model.fitClearance == 0.3)
            model.answerFit(id, .tooTight)
            // Read again from what the settings hold, as after a restart.
            settings.synchronize()
            let kept = try #require(UserDefaults(suiteName: try #require(Preferences.printerStoreName))?.string(forKey: Preferences.filamentFits))
            #expect(FilamentFits(rawValue: kept)?["PETG HF"]?.clearance == 0.25)
            #expect(Preferences.fitClearance(filament: "PETG HF") == 0.25 && Preferences.fitClearance(filament: "PLA Matte") == 0.3)
            #expect(Preferences.fitClearance(filament: nil) == 0.3 && Preferences.fitClearanceValue == 0.3)
            #expect(CADService.printingInfo.fitClearance == 0.3 && CADService.printingInfo.filamentClearances == [FilamentClearance(filament: "PETG HF", fitClearance: 0.25)])
            Preferences.filamentFitResults.forget("PETG HF")
            #expect(Preferences.fitClearance(filament: "PETG HF") == 0.3 && CADService.printingInfo.filamentClearances == nil)
        }
    }

    @Test func whatIsMadeAfterwardsUsesItAndWhatIsThereStays() async throws {
        try await withOwnPrinterSettings { settings in
            let model = try await pegModel()
            let magnet = try #require(Preferences.holePresets.first { $0.id == "magnet-6x2" })
            @MainActor func drill() async throws -> HoleFeature {
                let mesh = try #require(model.meshes.first { $0.id == "plate" }), body = try #require(model.result?.body("plate"))
                let top = try #require(mesh.mesh.faceNames.firstIndex { ((try? body.faceFrame($0))?.normal.z ?? 0) > 0.99 })
                model.holePreset = magnet
                #expect(model.place(.hole, on: PickID(body: mesh.index, face: top)))
                try await settle(model)
                guard case .hole(let h)? = model.document.features.last?.kind else { throw CocoaError(.featureUnsupported) }
                return h
            }
            #expect(try await drill().diameter == "6.4 mm")
            let old = model.document.features, volume = model.result?.body("plate")?.volume
            var fits = FilamentFits()
            fits.learn(FitTry(gap: 0.3, filament: "PETG HF", answer: .good), next: nil)
            settings.set(fits.rawValue, forKey: Preferences.filamentFits)
            model.regenerate()
            try await settle(model)
            #expect(model.result?.body("plate")?.volume == volume, "a rebuild doesn't look at the settings")
            #expect(try await drill().diameter == "6.6 mm")
            #expect(Array(model.document.features.prefix(old.count)) == old)
            #expect(model.faceBolt(FaceRef(body: "plate", face: "plate.top"), u: "0 mm", v: "0 mm").slipGap == "0.3 mm")
            model.makeSplit(of: "plate")
            #expect(model.document.printSplits.last?.fit == .loose)
            let hole = try #require(try AIOperationParser.parse(tool: "create_hole", arguments: ["document_id": "d", "face": "face:plate/plate.top", "preset": "magnet-6x2"]) as? CreateHoleOperation)
            for (filament, width) in [("PETG HF", "6.6 mm"), ("PLA", "6.4 mm")] {
                var doc = model.document
                doc.bodyFilaments["plate"] = filament
                _ = try hole.apply(to: &doc, context: OperationContext(values: ParameterEvaluator.evaluate(doc.parameters), built: try #require(model.result)))
                guard case .hole(let made)? = doc.features.last?.kind else { throw CocoaError(.featureUnsupported) }
                #expect(made.diameter == width, "\(filament)")
            }
        }
    }

    @Test func thePaletteHasIt() async throws {
        let model = try await pegModel()
        try #require(model.paletteItems().first { $0.title == "Test Piece" }).perform()
        #expect(model.workspace == .print && model.pickingFitSpot)
        model.setWorkspace(.design)
        #expect(!model.pickingFitSpot)
    }
}

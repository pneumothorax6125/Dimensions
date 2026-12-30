// The Strength screen explains itself: the bar keeps clear of the marks, a tiny bend is shown big enough to see (or said to
// be too small to see), the next step says why a hold is needed, several weights add up, hovering a row lights its faces,
// and numbers read the same way everywhere (no "1.000" that could be one or a thousand).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADStress
import Foundation
import SwiftUI
import Testing
@testable import Dimensions

@MainActor @Suite struct StrengthPolishTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy)))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.setWorkspace(.test)
        return model
    }

    /// The bar over the picked faces never covers a mark (it hid the second "50 kg" on the Mac mini stand).
    @Test func theBarKeepsClearOfTheMarks() {
        let size = CGSize(width: 300, height: 50), view = CGSize(width: 1000, height: 800)
        let at = CGPoint(x: 500, y: 400)
        let alone = StrengthPlacement.bar(size: size, at: at, in: view, avoiding: [])
        // A mark right where the bar would go.
        let mark = CGRect(x: alone.midX - 30, y: alone.midY - 11, width: 60, height: 22)
        let bar = StrengthPlacement.bar(size: size, at: at, in: view, avoiding: [mark])
        #expect(!bar.intersects(mark))
        #expect(bar.minX >= 0 && bar.maxX <= view.width && bar.minY >= 0 && bar.maxY <= view.height, "stays in the view")
    }

    /// The bar stays off the side panels (its glass bled over the Strength panel's corner on the key holder).
    @Test func theBarKeepsOffTheSidePanels() {
        let size = CGSize(width: 300, height: 50), view = CGSize(width: 1000, height: 800)
        let nearRight = StrengthPlacement.bar(size: size, at: CGPoint(x: 900, y: 400), in: view, avoiding: [], panels: (200, 320))
        #expect(nearRight.maxX <= 1000 - 320, "left of the right panel")
        let nearLeft = StrengthPlacement.bar(size: size, at: CGPoint(x: 100, y: 400), in: view, avoiding: [], panels: (200, 320))
        #expect(nearLeft.minX >= 200, "right of the left panel")
    }

    /// A tiny bend is blown up so its largest move is at least 5 % of the part's size, not 2.5 %.
    @Test func aTinyBendIsShownBigEnoughToSee() {
        for maxBend in [0.0004, 0.0019, 0.003, 0.045, 0.7] {
            let diagonal = 160.0
            let scale = StressView.bendScale(maxBend: maxBend, diagonal: diagonal)
            #expect(maxBend * scale >= 0.05 * diagonal, "a bend of \(maxBend) mm shown ×\(scale)")
        }
        #expect(StressView.bendScale(maxBend: 20, diagonal: 160) == 1, "a big bend is shown as it is")
    }

    /// The bend's words: no "0,00 mm" for a bend that is there but small, and a plain word that it is too small to see.
    @Test func theBendIsSaidPlainly() {
        #expect(StressPanel.bendLine(maxBend: 0.0004) == "Largest bend under 0.001 mm: far too small to see or feel.")
        #expect(StressPanel.bendLine(maxBend: 0.0123) == "Largest bend 0.012 mm: far too small to see or feel.")
        #expect(StressPanel.bendLine(maxBend: 0.35) == "Largest bend 0.35 mm.")
        #expect(StressPanel.bendLine(maxBend: 2.5) == "Largest bend 2.50 mm.")
        #expect(StressPanel.bendTitle(scale: 1000) == "Bend shown 1000× bigger")
        #expect(StressPanel.bendTitle(scale: 1) == "Bend shown at true size")
    }

    /// A clip or a tongue is judged by how far its plastic is stretched: 0.64 % of PLA is under half of what it takes.
    @Test func theStretchIsSaid() {
        let pla = PrintMaterial.forFilament(line: "PLA Basic")!, petg = PrintMaterial.forFilament(line: "PETG Basic")!
        // 0.64 % of a 2580 MPa plastic is 16.5 MPa, of the 35 it takes.
        #expect(StressPanel.stretchLine(pla, margin: 35 / (0.0064 * 2580)) == "The plastic stretches by 0.64 % at the weakest spot; PLA takes about 1.4 % before it gives way.")
        #expect(StressPanel.stretchLine(petg, margin: 51 / (0.0064 * 2780)) == "The plastic stretches by 0.64 % at the weakest spot; PETG takes about 1.8 % before it gives way.")
        #expect(StressPanel.stretchLine(PrintMaterial.forFilament(line: "TPU 95A")!, margin: 2) == nil)
        #expect(StressPanel.stretchLine(pla, margin: .infinity) == nil)
    }

    /// Numbers read the same in every language setting: a dot for the decimals, no thousands mark.
    @Test func numbersAreUnambiguous() {
        #expect(StrengthWeight.words(2.5, .kilograms) == "2.5 kg")
        #expect(StrengthWeight.words(1000, .newtons) == "1000 N")
        #expect(StressPanel.newtons(4.2) == "4.2 N (0.43 kg)")
    }

    /// The panel says the next step, and why a hold is needed, before Run is pressed.
    @Test func theNextStepSaysWhatToDo() {
        let held = FaceRef(body: "a", face: "f0"), top = FaceRef(body: "a", face: "f1")
        let push = StressPush(faces: [top], amount: 2, unit: .kilograms, direction: .down)
        let first = try! #require(StressPanel.nextStep(nil))
        #expect(first.contains("Push") && first.contains("Fixed here") && first.contains("desk"))
        let pushedOnly = StressSetup(body: "a", pushes: [push])
        #expect(StressPanel.nextStep(pushedOnly, onDesk: true) == StressPanel.onDeskLine, "it can run: standing on the desk")
        let ball = try! #require(StressPanel.nextStep(pushedOnly, onDesk: false))
        #expect(ball.contains("no flat bottom") && ball.contains("Fixed here"), "says why it can't")
        let heldOnly = try! #require(StressPanel.nextStep(StressSetup(body: "a", held: [held])))
        #expect(heldOnly.contains("Push"))
        #expect(StressPanel.nextStep(StressSetup(body: "a", held: [held], pushes: [push])) == nil, "ready to run")
    }

    /// Run with a weight on a ball, which nothing holds and no flat bottom stands on, refuses at once, in the same words,
    /// without meshing first.
    @Test func runWithNothingFixedAndNoFlatBottomSaysWhy() async throws {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Ball", .primitive(PrimitiveFeature(kind: .sphere, plane: .xy)))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.setWorkspace(.test)
        model.click(PickID(body: 0, face: 0), additive: false)
        model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: .down)
        model.runStressTest()
        #expect(!model.stressRunning, "nothing to mesh before it can run")
        #expect(model.stressMessage == StressPanel.noFlatBottom)
    }

    /// The bar's hint says what the picked face may be for, while nothing is held yet.
    @Test func theBarSaysWhatToDoNext() {
        let face = FaceRef(body: "a", face: "f1")
        let push = StressPush(faces: [FaceRef(body: "a", face: "f2")], amount: 2, unit: .kilograms, direction: .down)
        #expect(StrengthFaceBar.hint([face], test: StressSetup(body: "a", pushes: [push])).contains("Fixed here"))
        #expect(StrengthFaceBar.hint([face], test: StressSetup(body: "a", held: [FaceRef(body: "a", face: "f0")], pushes: [push]))
            == "1 face · ⌘-click to add more")
    }

    /// Two weights of 2 kg are 4 kg in all, and the panel says so.
    @Test func severalWeightsAddUp() {
        let f = [FaceRef(body: "a", face: "f1")]
        let two = StressPush(faces: f, amount: 2, unit: .kilograms, direction: .down)
        #expect(StressPanel.totalLine([two]) == nil, "one weight needs no total")
        #expect(StressPanel.totalLine([two, two]) == "4 kg in all: the weights add up.")
        let ten = StressPush(faces: f, amount: 10, unit: .newtons, direction: .down)
        #expect(StressPanel.totalLine([two, ten]) == "29.6 N (3.02 kg) in all: the weights add up.")
        // Two hands pressing toward each other don't, nor does a push into some other face.
        var up = two, other = two
        up.direction = .up
        #expect(StressPanel.totalLine([two, up]) == nil)
        (other.direction, other.faces) = (.intoFace, [FaceRef(body: "a", face: "f2")])
        var into = two
        into.direction = .intoFace
        #expect(StressPanel.totalLine([into, other]) == nil)
    }

    /// What the parts pass on to each other, as the panel says it.
    @Test func theForcesAtTheJointsAreSaid() throws {
        let (bodies, setup) = try JointStrengthTests.hinge(stop: 0)
        var o = try StressRun.run(setup, bodies: bodies)
        #expect(StressPanel.forceLines(o).contains { $0.contains("Bar") && $0.contains("Stop") && $0.contains(" N") }, "\(StressPanel.forceLines(o))")
        o.forces = [StressForce(part: "Bolt", onto: "Fork", newtons: [100.1, 99.8]), StressForce(part: "Bolt", onto: "Arm", newtons: [200]),
                    StressForce(part: "Fork", onto: nil, newtons: [200])]
        #expect(StressPanel.forceLines(o) == ["Force between Bolt and Fork: 100.1 N at each of 2 places.", "Force between Bolt and Arm: 200.0 N."])
    }

    /// Hovering a panel row or a mark lights its faces in the view; nothing outside Strength.
    @Test func hoveringARowLightsItsFaces() async throws {
        let model = try await box()
        model.click(PickID(body: 0, face: 0), additive: false)
        model.holdSelectedFaces()
        let held = try #require(model.activeStressTest?.held)
        #expect(model.highlighted.isEmpty)
        model.strengthPeek = held
        #expect(model.highlighted == [PickID(body: 0, face: 0).raw])
        model.setWorkspace(.design)
        #expect(model.highlighted.isEmpty, "no peek outside Strength")
    }

    /// The bend is shown without asking: a part just opened starts with it on, and every run shows it again, even after it
    /// was turned off for the one before. Turning it off still works, and it stays off until the next run.
    @Test func theBendIsOnByDefault() async throws {
        let model = try await box()
        #expect(model.showStressBend, "a part just opened shows the bend")
        model.click(PickID(body: 0, face: 0), additive: false)
        model.holdSelectedFaces()
        model.click(PickID(body: 0, face: 1), additive: false)
        model.pushOnSelectedFaces(amount: 2, unit: .kilograms, direction: .down)
        model.runStressTest()
        await model.stressTask?.value
        let o = try #require(model.stressOutcome, "\(model.stressMessage ?? "")")
        #expect(try #require(model.stressOverlay()).bendScale == Float(StressView.bendScale(o)), "drawn bent after the run")
        model.showStressBend = false
        #expect(try #require(model.stressOverlay()).bendScale == 0, "the button still turns it off")
        model.runStressTest()
        await model.stressTask?.value
        #expect(model.showStressBend, "a new run shows the bend again")
    }

    /// A sketch left showing lies on the part as it was: drawn over the bent part it sits a hair off the coloured surface
    /// and flickers in patches. While the bend is drawn, sketches are not; with the bend off they show again.
    @Test func aShownSketchIsNotDrawnOverTheBentPart() async throws {
        var square = Sketch()
        _ = square.addRectangle(-2, -2, 2, 2)
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy))),
                      Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: square)))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.setWorkspace(.test)
        #expect(!model.sketchOverlay().regionVertices.isEmpty, "the sketch on the bottom face shows before the run")
        model.click(PickID(body: 0, face: 0), additive: false)
        model.holdSelectedFaces()
        model.click(PickID(body: 0, face: 1), additive: false)
        model.pushOnSelectedFaces(amount: 2, unit: .kilograms, direction: .down)
        model.runStressTest()
        await model.stressTask?.value
        #expect(try #require(model.stressOverlay()).bendScale > 0)
        let bent = model.sketchOverlay()
        #expect(bent.regionVertices.isEmpty && bent.inactive.isEmpty, "no sketch over the bent part")
        model.showStressBend = false
        #expect(!model.sketchOverlay().regionVertices.isEmpty, "the bend off: the part is where the sketch is")
    }

    /// An upright-printed L-hook: strong in the solid (4×) but only 0.8× across the layers, so it splits at the corner.
    @Test func theLayersDecideTheVerdictWhenTheyAreWeaker() {
        let hook = StressPanel.marginLines(margin: 4, layerMargin: 0.8, bendsTooFar: false)
        #expect(hook.verdict == "May break")
        #expect(hook.sentence == "Across the layers 0.8× (about 0.8 times the weight before the layers split apart in a short test)")
        #expect(hook.notes == ["In the solid 4.0×: printed parts split along layer lines first."])
        // The word and its colour change at the same numbers.
        for (worst, word, tone) in [(0.8, "May break", PanelTone.bad), (2, "Tight", .caution), (3.5, "Comfortable", .good)] {
            #expect(StressPanel.marginLines(margin: 4, layerMargin: worst, bendsTooFar: false).verdict == word)
            #expect(StressPanel.verdict(worst) == word && StressPanel.tone(worst) == tone)
        }
    }

    /// The colours count the pull across the layers against the weaker strength there, so the spot that splits shows red.
    @Test func theColoursShowWhereTheLayersSplit() {
        let pla = try! #require(PrintMaterial.forFilament(line: "PLA Basic"))
        let pull = StressTensor(xx: 0, yy: 0, zz: 31, xy: 0, yz: 0, zx: 0)  // PLA holds 31 MPa across the layers
        #expect(abs(StressView.work(pull, pla) - 1) < 1e-9, "at its strength across the layers")
        let squeeze = StressTensor(xx: 0, yy: 0, zz: -31, xy: 0, yz: 0, zx: 0)
        // Squeezed, only the solid counts, and PLA is half as strong again squeezed (31 / 1.5 against 35).
        #expect(abs(StressView.work(squeeze, pla) - 31.0 / 1.5 / 35) < 1e-9, "pressing layers together doesn't split them")
    }
}

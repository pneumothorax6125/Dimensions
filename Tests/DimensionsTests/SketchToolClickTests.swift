// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

/// Each sketch tool, clicked with the mouse the way its hint says, makes what the hint promises. These cover the
/// tools the other suites only reach through typed input or the model: Line, Rectangle, Center Rectangle, Circle,
/// Triangle, Arc, Tangent Arc, Point, Text, Trim, Extend, Round Corner and Chamfer.
@Suite @MainActor struct SketchToolClickTests {
    private func session(_ sketch: Sketch = Sketch()) -> SketchSession {
        SketchSession(featureID: IDs.make(), frame: .xy, sketch: sketch, parameters: ParameterEvaluator.evaluate([]))
    }

    /// Moves to the spot, then presses and releases there, as a click does.
    private func click(_ s: SketchSession, _ x: Double, _ y: Double) -> String? {
        _ = s.handle(SketchMouse(phase: .moved, uv: SIMD2(x, y), pick: nil))
        let down = s.handle(SketchMouse(phase: .down, uv: SIMD2(x, y), pick: nil))
        let up = s.handle(SketchMouse(phase: .up, uv: SIMD2(x, y), pick: nil))
        return down.commit ?? up.commit
    }

    private func lines(_ s: SketchSession) -> [SketchCurve] {
        s.sketch.curves.filter { c in
            if c.construction { return false }
            if case .line = c.geometry { return true }
            return false
        }
    }

    private func arcs(_ s: SketchSession) -> [SketchCurve] {
        s.sketch.curves.filter { if case .arc = $0.geometry { return true } else { return false } }
    }

    private func near(_ a: SIMD2<Double>?, _ b: SIMD2<Double>, _ tol: Double = 1e-6) -> Bool {
        guard let a else { return false }
        return simdLength(a - b) < tol
    }

    @Test func aLineMadeOfTwoClicksChainsFromItsEnd() {
        let s = session()
        s.setTool(.line)
        _ = click(s, 0, 0)
        #expect(s.sketch.curves.isEmpty, "the first click only starts the line")
        _ = click(s, 10, 0)
        _ = click(s, 10, 10)
        #expect(lines(s).count == 2, "the second line starts where the first one ended")
        let ends = lines(s).compactMap { s.sketch.lineEnds($0.id) }
        #expect(ends.count == 2 && near(ends[0].1, ends[1].0), "the two lines share their joint")
    }

    @Test func aLineOfNoLengthDrawsNothing() {
        let s = session()
        s.setTool(.line)
        _ = click(s, 4, 4)
        _ = click(s, 4, 4)
        #expect(s.sketch.curves.isEmpty)
    }

    @Test func aRectangleFromTwoCornersHasFourSidesAtTheCorners() {
        let s = session()
        s.setTool(.rectangle)
        _ = click(s, 0, 0)
        _ = click(s, 20, 10)
        #expect(lines(s).count == 4)
        let xs = s.sketch.points.map(\.position.x), ys = s.sketch.points.map(\.position.y)
        #expect(xs.min() == 0 && xs.max() == 20 && ys.min() == 0 && ys.max() == 10)
    }

    @Test func aCenterRectangleIsCenteredOnTheFirstClick() {
        let s = session()
        s.setTool(.centerRectangle)
        _ = click(s, 0, 0)
        _ = click(s, 10, 5)
        #expect(lines(s).count == 4, "the diagonal is construction, so four sides")
        let xs = s.sketch.points.map(\.position.x), ys = s.sketch.points.map(\.position.y)
        #expect(xs.min() == -10 && xs.max() == 10 && ys.min() == -5 && ys.max() == 5, "the corner sets the half-size")
    }

    @Test func aCircleFromCenterAndRimHasTheRadiusToTheCursor() {
        let s = session()
        s.setTool(.circle)
        _ = click(s, 2, 3)
        _ = click(s, 5, 7)
        let c = s.sketch.curves.first { if case .circle = $0.geometry { return true } else { return false } }
        #expect(c != nil)
        #expect(c.flatMap { s.sketch.radius(of: $0) }.map { abs($0 - 5) < 1e-6 } == true, "3-4-5: the rim is 5 away")
    }

    @Test func aTwoPointCircleTakesItsDiameterFromTwoSides() {
        let s = session()
        s.setTool(.circle2Point)
        _ = click(s, 0, 0)
        _ = click(s, 10, 0)
        let c = s.sketch.curves.first { if case .circle = $0.geometry { return true } else { return false } }
        #expect(c.flatMap { s.sketch.radius(of: $0) }.map { abs($0 - 5) < 1e-6 } == true, "diameter 10")
        #expect(c.flatMap { s.sketch.center(of: $0.id) }.flatMap { s.sketch.position($0) }.map { near($0, SIMD2(5, 0)) } == true,
                "centred between the two clicks")
    }

    @Test func aTriangleHasThreeSidesAndAPolygonTheTypedNumber() {
        let tri = session()
        tri.setTool(.triangle)
        _ = click(tri, 0, 0)
        _ = click(tri, 10, 0)
        #expect(lines(tri).count == 3)

        let poly = session()
        poly.setTool(.polygon)
        poly.setTyped(.sides, "5")
        _ = click(poly, 0, 0)
        _ = click(poly, 10, 0)
        #expect(lines(poly).count == 5)
    }

    @Test func aCenterArcIsCentredOnTheFirstClickFromStartToEnd() {
        let s = session()
        s.setTool(.arc)
        _ = click(s, 0, 0)
        _ = click(s, 10, 0)
        #expect(arcs(s).isEmpty, "the centre and start alone draw nothing")
        _ = click(s, 0, 4)
        let arc = arcs(s).first
        #expect(arc != nil)
        #expect(arc.flatMap { s.sketch.radius(of: $0) }.map { abs($0 - 10) < 1e-6 } == true, "the radius runs to the start")
        #expect(arc.flatMap { s.sketch.center(of: $0.id) }.flatMap { s.sketch.position($0) }.map { near($0, .zero) } == true)
    }

    @Test func aThreePointArcPassesThroughTheThirdClick() {
        let s = session()
        s.setTool(.arc3Point)
        _ = click(s, 10, 0)
        _ = click(s, -10, 0)
        _ = click(s, 0, 10)
        let arc = arcs(s).first
        #expect(arc != nil, "the arc is drawn")
        #expect(arc.flatMap { s.sketch.radius(of: $0) }.map { abs($0 - 10) < 1e-6 } == true, "centred at the origin, radius 10")
    }

    @Test func threeClicksInALineMakeNoThreePointArc() {
        let s = session()
        s.setTool(.arc3Point)
        _ = click(s, 0, 0)
        _ = click(s, 10, 0)
        _ = click(s, 5, 0)
        #expect(arcs(s).isEmpty)
        #expect(s.message?.contains("bend") == true)
    }

    @Test func aTangentArcCarriesOnFromTheFreeEndOfALine() {
        let sketch = { () -> Sketch in
            var k = Sketch()
            let a = k.addPoint(0, 0), b = k.addPoint(10, 0)
            _ = k.addLine(a, b, id: "H")
            return k
        }()
        let s = session(sketch)
        s.setTool(.tangentArc)
        _ = click(s, 10, 0)
        _ = click(s, 14, 4)
        #expect(arcs(s).count == 1, "the arc is drawn from the line's end")
        // Tangent to the x-axis at (10, 0), so the centre is straight up at (10, 4): the arc has radius 4.
        let arc = arcs(s)[0]
        #expect(s.sketch.center(of: arc.id).flatMap { s.sketch.position($0) }.map { near($0, SIMD2(10, 4)) } == true)
    }

    @Test func aTangentArcFromAPlainPointIsRefused() {
        let s = session()
        s.setTool(.tangentArc)
        _ = click(s, 10, 0)
        _ = click(s, 14, 4)
        #expect(s.sketch.curves.isEmpty)
        #expect(s.message != nil)
    }

    @Test func aClickPlacesAPointOnceAndNotTwice() {
        let s = session()
        s.setTool(.point)
        _ = click(s, 3, 4)
        _ = click(s, 3, 4)
        let points = s.sketch.points.filter { near($0.position, SIMD2(3, 4)) }
        #expect(points.count == 1, "clicking the same spot again uses the point that is there")
    }

    @Test func aTextStartsAtTheClickAndTakesItsWordsOnReturn() {
        let s = session()
        s.setTool(.text)
        _ = click(s, 5, 5)
        #expect(s.pendingText != nil, "waiting for the words")
        _ = s.placeText("Hi")
        #expect(s.sketch.texts.count == 1 && s.sketch.texts[0].text == "Hi")
        #expect(s.pendingText == nil)
    }

    @Test func aNewTextShowsAsItIsTypedAtItsRealSizeAndPlace() {
        let s = session()
        s.setTool(.text)
        _ = click(s, 5, 5)
        #expect(s.textPreview().isEmpty, "nothing typed yet")
        s.setTextDraft("H")
        let one = s.textPreview().flatMap { $0 }
        #expect(!one.isEmpty)
        // A 10 mm capital H starting at (5, 5): as tall as the text will be, standing on the baseline.
        let ys = one.map(\.y), xs = one.map(\.x)
        #expect(abs((ys.max()! - ys.min()!) - 10) < 1e-6 && abs(ys.min()! - 5) < 1e-6)
        #expect(xs.min()! >= 5 - 1e-6)
        s.setTextDraft("Hi")
        #expect(s.textPreview().flatMap { $0 }.map(\.x).max()! > xs.max()!, "the next letter makes it longer")
        _ = s.placeText("Hi")
        #expect(s.textPreview().isEmpty, "placed: the sketch's own text draws it now")
        #expect(s.textDraft.isEmpty)
        #expect(s.sketch.texts.count == 1 && s.sketch.texts[0].height == "10 mm")
    }

    @Test func theLettersBeingTypedAreDrawnInTheSketchButCannotBePicked() {
        let s = session()
        s.setTool(.text)
        _ = click(s, 5, 5)
        var before = SketchOverlay()
        SketchOverlayBuilder.editing(s, into: &before)
        s.setTextDraft("HI")
        var typed = SketchOverlay()
        SketchOverlayBuilder.editing(s, into: &typed)
        let added = typed.curves.count - before.curves.count
        #expect(added > 8, "the outline of H and I is in the overlay: \(added) segments")
        #expect(typed.curves.suffix(added).allSatisfy { $0.id == 0 }, "not there to pick (or drag) until Return")
        let ys = typed.curves.suffix(added).flatMap { [$0.ay, $0.by] }
        #expect(abs(Double(ys.max()! - ys.min()!) - 10) < 1e-3, "10 mm tall, the size the text will be")
        _ = s.placeText("HI")
        var placed = SketchOverlay()
        SketchOverlayBuilder.editing(s, into: &placed)
        #expect(placed.curves.count == typed.curves.count, "after Return the sketch's own text draws the same letters")
        #expect(placed.curves.suffix(added).allSatisfy { $0.id != 0 }, "and they can be picked now")
    }

    private func tallness(_ lines: [[SIMD2<Double>]]) -> Double {
        let ys = lines.flatMap { $0 }.map(\.y)
        return (ys.max() ?? 0) - (ys.min() ?? 0)
    }

    @Test func theSizeTypedBesideANewTextChangesTheLettersAtOnce() {
        let s = session()
        s.setTool(.text)
        _ = click(s, 0, 0)
        #expect(s.textHeightDraft == "10 mm", "the size field starts with the usual size")
        s.setTextDraft("H")
        #expect(abs(tallness(s.textPreview()) - 10) < 1e-6)
        s.setTextHeightDraft("25")
        #expect(abs(tallness(s.textPreview()) - 25) < 1e-6, "a bare number is millimetres")
        s.setTextHeightDraft("1.5 in")
        #expect(abs(tallness(s.textPreview()) - 38.1) < 1e-6, "and a unit works")
        _ = s.placeText("H")
        #expect(s.sketch.texts.first?.height == "1.5 in")
    }

    @Test func aSizeThatIsNoLengthKeepsTheLettersAndTheBoxAndIsNotPlaced() {
        let s = session()
        s.setTool(.text)
        _ = click(s, 0, 0)
        s.setTextDraft("H")
        s.setTextHeightDraft("20")
        for bad in ["", "abc", "0", "-5", "10 deg"] {
            s.setTextHeightDraft(bad)
            #expect(!s.textHeightIsUsable, "\"\(bad)\" is no size")
            #expect(abs(tallness(s.textPreview()) - 20) < 1e-6, "the letters stay as they were while the size is wrong: \"\(bad)\"")
        }
        #expect(s.placeText("H") == nil && s.message?.contains("length") == true)
        #expect(s.pendingText != nil && s.sketch.texts.isEmpty && s.textDraft == "H", "the box stays, to be fixed")
        s.setTextHeightDraft("12")
        #expect(s.placeText("H") == "Text" && s.sketch.texts.first?.height == "12 mm")
    }

    @Test func aParameterWorksAsTheSize() {
        let s = SketchSession(featureID: IDs.make(), frame: .xy, sketch: Sketch(),
                              parameters: ParameterEvaluator.evaluate([Parameter("label_h", "6 mm")]))
        s.setTool(.text)
        _ = click(s, 0, 0)
        s.setTextDraft("H")
        s.setTextHeightDraft("label_h * 2")
        #expect(s.textHeightIsUsable && abs(tallness(s.textPreview()) - 12) < 1e-6)
        _ = s.placeText("H")
        #expect(s.sketch.texts.first?.height == "label_h * 2", "kept as an expression, so it follows the parameter")
    }

    @Test func aNewTextStartsWithTheSizeOfTheLastOne() {
        let s = session()
        s.setTool(.text)
        _ = click(s, 0, 0)
        s.setTextHeightDraft("7")
        _ = s.placeText("One")
        _ = click(s, 0, 30)
        #expect(s.textHeightDraft == "7 mm" && s.textHeightShown == "7 mm")
        s.setTextDraft("T")
        #expect(abs(tallness(s.textPreview()) - 7) < 1e-6, "already drawn at that size")
    }

    @Test func theSizeOfATextBeingChangedCanBeChangedToo() {
        var sketch = Sketch()
        let p = sketch.addPoint(0, 0)
        sketch.texts = [SketchText(id: "T", text: "H", position: p, height: "10 mm")]
        let s = session(sketch)
        s.setTool(.text)
        #expect(s.beginEditingText(anchoredAt: p))
        #expect(s.textHeightDraft == "10 mm", "the field starts with the size it has")
        s.setTextHeightDraft("30")
        #expect(abs(tallness(s.textOutlines().first?.polylines ?? []) - 30) < 1e-6, "the text itself redraws at once")
        #expect(s.sketch.texts[0].height == "10 mm", "nothing is stored until Return")
        s.cancelText()
        #expect(abs(tallness(s.textOutlines().first?.polylines ?? []) - 10) < 1e-6, "Esc: back to the stored size")
        #expect(s.beginEditingText(anchoredAt: p))
        s.setTextHeightDraft("30")
        #expect(s.placeText("H") == "Edit Text" && s.sketch.texts[0].height == "30 mm", "only the size changed, and that is an edit")
    }

    @Test func escapeDropsTheTextBeingTyped() {
        let s = session()
        s.setTool(.text)
        _ = click(s, 0, 0)
        s.setTextDraft("Hello")
        s.cancelText()
        #expect(s.textPreview().isEmpty && s.sketch.texts.isEmpty && s.textDraft.isEmpty)
    }

    @Test func aTextBeingChangedShowsTheWordsTypedSoFar() {
        var sketch = Sketch()
        let p = sketch.addPoint(0, 0)
        sketch.texts = [SketchText(id: "T", text: "Hi", position: p, height: "10 mm")]
        let s = session(sketch)
        s.setTool(.text)
        #expect(s.beginEditingText(anchoredAt: p))
        #expect(s.textDraft == "Hi", "the box starts with the words as they are")
        let before = s.textOutlines().first?.polylines.count ?? 0
        s.setTextDraft("Hi there")
        let after = s.textOutlines().first?.polylines.count ?? 0
        #expect(after > before, "more letters, more outlines")
        #expect(s.textPreview().isEmpty, "the existing text is redrawn; no second copy")
        #expect(s.sketch.texts[0].text == "Hi", "nothing is stored until Return")
        s.cancelText()
        #expect(s.textOutlines().first?.polylines.count == before, "Esc: back to the stored words")
    }

    @Test func trimRemovesThePiecePastTheCrossingLine() {
        var sketch = Sketch()
        let a = sketch.addPoint(0, 0), b = sketch.addPoint(10, 0)
        _ = sketch.addLine(a, b, id: "H")
        let c = sketch.addPoint(5, -5), d = sketch.addPoint(5, 5)
        _ = sketch.addLine(c, d, id: "V")
        let s = session(sketch)
        s.setTool(.trim)
        #expect(click(s, 8, 0) != nil, "the commit names the edit")
        let horizontal = lines(s).compactMap { s.sketch.lineEnds($0.id) }.filter { $0.0.y == 0 && $0.1.y == 0 }
        #expect(!horizontal.contains { max($0.0.x, $0.1.x) > 5 + 1e-6 }, "nothing is left past the crossing at x = 5")
        #expect(horizontal.contains { min($0.0.x, $0.1.x) < 1e-6 && abs(max($0.0.x, $0.1.x) - 5) < 1e-6 }, "the piece from 0 to 5 stays")
    }

    @Test func extendNearAnEndStillExtendsThatCurve() {
        var sketch = Sketch()
        let a = sketch.addPoint(0, 0), b = sketch.addPoint(4, 0)
        _ = sketch.addLine(a, b, id: "H")
        let c = sketch.addPoint(10, -5), d = sketch.addPoint(10, 5)
        _ = sketch.addLine(c, d, id: "V")
        let s = session(sketch)
        s.setTool(.extend)
        // 0.1 mm from the end: the end point is the hover, and the line must still be the one extended.
        #expect(click(s, 3.9, 0) != nil, "no 'Click on a curve' message")
        let reach = lines(s).compactMap { s.sketch.lineEnds($0.id) }.map { max($0.0.x, $0.1.x) }.max() ?? 0
        #expect(abs(reach - 10) < 1e-6)
    }

    @Test func trimNearAnEndStillTrimsThatCurve() {
        var sketch = Sketch()
        let a = sketch.addPoint(0, 0), b = sketch.addPoint(10, 0)
        _ = sketch.addLine(a, b, id: "H")
        let c = sketch.addPoint(5, -5), d = sketch.addPoint(5, 5)
        _ = sketch.addLine(c, d, id: "V")
        let s = session(sketch)
        s.setTool(.trim)
        #expect(click(s, 9.9, 0) != nil, "the end point is the hover, and the line is still trimmed")
        let horizontal = lines(s).compactMap { s.sketch.lineEnds($0.id) }.filter { $0.0.y == 0 && $0.1.y == 0 }
        #expect(!horizontal.contains { max($0.0.x, $0.1.x) > 5 + 1e-6 })
    }

    @Test func extendReachesTheNextCurveFromTheNearEnd() {
        var sketch = Sketch()
        let a = sketch.addPoint(0, 0), b = sketch.addPoint(4, 0)
        _ = sketch.addLine(a, b, id: "H")
        let c = sketch.addPoint(10, -5), d = sketch.addPoint(10, 5)
        _ = sketch.addLine(c, d, id: "V")
        let s = session(sketch)
        s.setTool(.extend)
        let got = click(s, 2.5, 0)  // 2.5 mm from the start, 1.5 from the end: the end is the nearer one
        #expect(got != nil, "the commit names the edit")
        let reach = lines(s).compactMap { s.sketch.lineEnds($0.id) }.map { max($0.0.x, $0.1.x) }.max() ?? 0
        #expect(abs(reach - 10) < 1e-6, "the line now stops on the vertical line at x = 10")
    }

    @Test func clickingACornerRoundsIt() {
        var sketch = Sketch()
        _ = sketch.addRectangle(5, 5, 25, 15)  // off the origin, which is a point of its own
        let s = session(sketch)
        s.setTool(.fillet)
        let before = arcs(s).count
        _ = click(s, 5, 5)
        #expect(arcs(s).count == before + 1, "one corner gets one arc")
    }

    @Test func clickingACornerChamfersIt() {
        var sketch = Sketch()
        _ = sketch.addRectangle(0, 0, 20, 10)
        let s = session(sketch)
        s.setTool(.chamfer)
        let before = lines(s).count
        _ = click(s, 20, 10)
        #expect(lines(s).count == before + 1, "the cut is one more side; the two legs are construction")
    }

    @Test func roundAndChamferSayWhatToClickWhenNotOnACorner() {
        var sketch = Sketch()
        _ = sketch.addRectangle(0, 0, 20, 10)
        let s = session(sketch)
        s.setTool(.fillet)
        _ = click(s, 10, 5)
        #expect(s.sketch.curves.count == 4, "nothing changed")
        #expect(s.message?.contains("corner") == true)
    }
}

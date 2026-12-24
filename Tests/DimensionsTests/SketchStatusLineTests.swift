// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

/// The sketch status line leads with what to do, and says how set the sketch is in plain words at the end.
@Suite @MainActor struct SketchStatusLineTests {
    private func session(_ sketch: Sketch) -> SketchSession {
        SketchSession(featureID: IDs.make(), frame: .xy, sketch: sketch, parameters: ParameterEvaluator.evaluate([]))
    }

    @Test func theToolsInstructionComesFirst() {
        var sketch = Sketch()
        _ = sketch.addPoint(10, 5)  // a loose point: the sketch can still move
        let s = session(sketch)
        s.setTool(.rectangle)
        #expect(s.statusText.hasPrefix(SketchTool.rectangle.hint), Comment(rawValue: s.statusText))
        #expect(!s.statusText.contains("DOF"), Comment(rawValue: s.statusText))
        #expect(s.statusText.hasSuffix("2 things can still move"), Comment(rawValue: s.statusText))
    }

    @Test func aFullySetSketchSaysSoInPlainWords() {
        var sketch = Sketch()
        let p = sketch.addPoint(10, 5)
        sketch.constrain(.fix(p, x: 10, y: 5))
        let s = session(sketch)
        #expect(s.statusText.hasSuffix("Fully set"), Comment(rawValue: s.statusText))
        #expect(!s.statusText.contains("constrained"), Comment(rawValue: s.statusText))
    }

    /// A new sketch with nothing in it said "Fully set": nothing can move because nothing is there.
    @Test func anEmptySketchIsNotCalledFullySet() {
        let s = session(Sketch())
        #expect(s.statusText.hasSuffix("Nothing drawn yet"), Comment(rawValue: s.statusText))
    }

    @Test func thePlainWords() {
        #expect(SketchStatusWords.text(failed: true, freedom: 0, repeated: 0) == "Some rules fight each other: delete the red one")
        #expect(SketchStatusWords.text(failed: false, freedom: 1, repeated: 0) == "1 thing can still move")
        #expect(SketchStatusWords.text(failed: false, freedom: 0, repeated: 2) == "Fully set · 2 rules repeat others (harmless)")
        #expect(SketchStatusWords.text(failed: false, freedom: 3, repeated: 1) == "3 things can still move · 1 rule repeats another (harmless)")
    }
}

// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

/// Renaming a parameter rewrites every expression that uses it, and nothing else.
@Suite struct RenamingTests {
    @Test func onlyWholeNamesChange() {
        #expect(Expressions.renaming("p1*2 + p10 - p1", "p1", to: "width") == "width*2 + p10 - width")
        #expect(Expressions.renaming("2e3 + e", "e", to: "k") == "2e3 + k", "a number's exponent isn't a name")
        #expect(Expressions.renaming("max(p1, 3 mm)", "p1", to: "w") == "max(w, 3 mm)")
    }

    @Test func everyUseFollowsTheNewName() throws {
        var s = Sketch()
        let a = s.addPoint(0, 0), b = s.addPoint(10, 0)
        let line = s.addLine(a, b)
        s.dimension(.length(line), "p1 * 2")
        s.texts = [SketchText(text: "Hi", position: a, height: "p1")]
        var d = CADDocument(parameters: [Parameter("p1", "5 mm"), Parameter("p2", "p1 + 1 mm")])
        d.features = [
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s))),
            Feature(id: "f", name: "Fillet1", .fillet(EdgeFeature(edges: [], size: "p1"))),
            Feature(id: "b", name: "p1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, height: "p1 + p2"))),
        ]
        #expect(d.features(using: "p1").map(\.id) == ["sk", "f", "b"])
        try d.renameParameter("p1", to: "wall")
        #expect(d.parameters.map(\.name) == ["wall", "p2"] && d.parameters[1].expression == "wall + 1 mm")
        guard case .sketch(let sf) = d.features[0].kind, case .fillet(let ef) = d.features[1].kind,
              case .primitive(let pf) = d.features[2].kind else { Issue.record("kinds changed"); return }
        #expect(sf.sketch.dimensions[0].expression == "wall * 2" && sf.sketch.texts[0].height == "wall")
        #expect(ef.size == "wall" && pf.height == "wall + p2")
        #expect(d.features[2].name == "p1", "a feature's own name is not an expression")
        #expect(ParameterEvaluator.evaluate(d.parameters).values["p2"]?.value == 6)
    }

    /// A gear's sizes, an offset's and a pattern's are uses like any other: they follow a new name, take the value of a deleted size, and
    /// are named as users of it.
    @Test func gearsOffsetsAndPatternsInASketchCount() throws {
        var sketch = Sketch()
        sketch.gears = [SketchGearDef(id: "g", teeth: "Teeth", module: "Tooth * 2", bore: "Bore")]
        sketch.offsets = [SketchOffsetDef(id: "o", sources: [], expression: "Gap")]
        sketch.patterns = [SketchPatternDef(id: "p", sources: [], countX: "Across", spacingX: "Gap * 3")]
        var doc = CADDocument()
        doc.parameters = [Parameter("Teeth", "20", unit: .none), Parameter("Tooth", "1 mm"), Parameter("Bore", "5 mm"), Parameter("Gap", "2 mm"),
                          Parameter("Across", "4", unit: .none)]
        doc.features = [Feature(id: "s", name: "Outline", .sketch(SketchFeature(plane: .xy, sketch: sketch)))]
        for name in ["Teeth", "Tooth", "Bore", "Gap", "Across"] { #expect(doc.users(ofParameter: name) == ["Outline"], "\(name)") }
        try doc.renameParameter("Tooth", to: "ToothSize")
        try doc.renameParameter("Gap", to: "Space")
        doc.removeParameter("Bore", putting: "5 mm")
        guard case .sketch(let f) = doc.features[0].kind else { Issue.record("no sketch"); return }
        #expect(f.sketch.gears[0].module == "ToothSize * 2" && f.sketch.gears[0].bore == "5 mm")
        #expect(f.sketch.offsets[0].expression == "Space" && f.sketch.patterns[0].spacingX == "Space * 3")
    }

    /// A thread of its own size follows a new name in its diameter and pitch as in its length; they were left with the old one, and it broke.
    @Test func aThreadsOwnSizeFollowsTheNewName() throws {
        var thread = ThreadFeature(face: FaceRef(body: "b", face: "b.side"), moreFaces: [FaceRef(body: "b", face: "b.hole")],
                                   moreSpecs: [ThreadSpec(standard: .custom, size: "Custom", diameter: "Stem - 2 mm", pitch: "Climb")],
                                   standard: .custom, size: "Custom", diameter: "Stem", pitch: "Climb / 2")
        thread.trapezoid = true
        thread.flank = "Slope"
        thread.depth = "Climb / 3"
        var d = CADDocument(parameters: [Parameter("Stem", "24 mm"), Parameter("Climb", "6 mm"), Parameter("Slope", "35 deg", unit: .angle)])
        d.features = [Feature(id: "t", name: "Thread", .thread(thread))]
        #expect(d.users(ofParameter: "Stem") == ["Thread"] && d.users(ofParameter: "Slope") == ["Thread"])
        try d.renameParameter("Stem", to: "StemWidth")
        try d.renameParameter("Climb", to: "Pitch")
        try d.renameParameter("Slope", to: "Lean")
        guard case .thread(let t) = d.features[0].kind else { Issue.record("no thread"); return }
        #expect(t.diameter == "StemWidth" && t.pitch == "Pitch / 2" && t.flank == "Lean" && t.depth == "Pitch / 3", "\(t)")
        #expect(t.moreSpecs[0].diameter == "StemWidth - 2 mm" && t.moreSpecs[0].pitch == "Pitch", "\(t.moreSpecs)")
    }

    @Test func badNamesAreRefused() {
        var d = CADDocument(parameters: [Parameter("p1", "5 mm"), Parameter("p2", "1 mm")])
        #expect(throws: RenameError.self) { try d.renameParameter("p1", to: "p2") }
        #expect(throws: RenameError.self) { try d.renameParameter("p1", to: "mm") }
        #expect(throws: RenameError.self) { try d.renameParameter("p1", to: "2wide") }
        #expect(d.parameters[0].name == "p1")
    }
}

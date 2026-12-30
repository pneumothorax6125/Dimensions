// What designing eight real objects found in Print: names that stayed old, sides that lean for nothing, two answers about one part.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct PrintLevelFindingsTests {
    private func open(_ features: [Feature]) async throws -> DocumentModel {
        let model = DocumentModel(document: CADDocument(features: features))
        await model.rebuilt()
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        return model
    }
    private func box(_ id: String, _ name: String, _ w: Double, _ l: Double, _ h: Double, u: Double = 0) -> Feature {
        Feature(id: id, name: name, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(u) mm", width: "\(w) mm", length: "\(l) mm", height: "\(h) mm", operation: .newBody)))
    }

    /// A body is called what the step that makes it was called, and a new name counts at once, everywhere.
    @Test func aBodyGoesByItsName() async throws {
        let model = try await open([box("d", "Deck", 40, 40, 4), box("x", "Box2", 10, 10, 10, u: 60), box("e", "Deck", 40, 40, 4, u: 120)])
        #expect(model.bodies.map(\.name) == ["Deck", "Body2", "Deck 2"])
        model.renameBody("x", to: "Foot")
        #expect(model.bodyName("x") == "Foot", "without waiting for a rebuild")
    }

    /// check_design and Print judge a part the same way up: the way it is printed.
    @Test func theAssistantAndPrintSayTheSame() async throws {
        let features = [box("s", "Stem", 10, 10, 20),
                        Feature(id: "c", name: "Cap", .primitive(PrimitiveFeature(kind: .box, plane: .face(FaceRef(body: "s", face: "s.top")), u: "5 mm", v: "5 mm", width: "50 mm",
                                                                                 length: "50 mm", height: "5 mm", operation: .join)))]
        let rig = AIServiceTests.Rig(), (id, model) = await rig.open(CADDocument(features: features))
        let asked = try await rig.service.checkDesign(documentID: id, bed: nil, minWall: nil).findings
        #expect(!asked.contains { ["OVERHANG", "SMALL_FOOTPRINT"].contains($0.code) }, "\(asked.map(\.message))")
        #expect(asked.contains { $0.code == "PRINT_ORIENTATION" && $0.message.contains("Stem is checked printed upside down") }, "\(asked.map(\.message))")
        #expect(!model.printFindings().contains { ["OVERHANG", "SMALL_FOOTPRINT"].contains($0.code) })
    }

    /// Lying flat and leaning at 45° hold the same: leaning needs supports and buys nothing.
    @Test func leaningForNothingIsNotTheBest() {
        func side(_ title: String, face: String, hanging: Double, contact: Double, height: Double, margin: Double) -> SideChoice {
            SideChoice(down: SIMD3(0, 0, -1), face: face, title: title, hanging: hanging, contact: contact, height: height, fits: true, margin: margin)
        }
        let flat = side("Left", face: "a.left", hanging: 120, contact: 900, height: 25, margin: 0.9)
        let lean = side("Front bottom edge", face: PrintLean.text(simd_normalize(SIMD3(0, -1, -1))), hanging: 10, contact: 0, height: 60, margin: 0.9)
        #expect(lean.leans)
        #expect(SideCompare.best([lean, flat]) == flat)
    }

    /// (That there are as many as are drawn: PrintPlatesTests.)
    @Test func platesSlicedOneByOneAddUp() {
        var a = PrintEstimate(seconds: 60, preparing: 20, grams: 1, supportGrams: 0.5), b = PrintEstimate(seconds: 90, preparing: 20, grams: 2)
        a.warnings = ["Same."]; b.warnings = ["Same.", "Other."]; b.filamentChanges = 3
        let both = PrintEstimate(plates: [a, b])
        #expect(both.plates == 2 && both.seconds == 150 && both.preparing == 40 && both.grams == 3 && both.supportGrams == 0.5 && both.filamentChanges == 3)
        #expect(both.each == [.init(seconds: 60, grams: 1), .init(seconds: 90, grams: 2)] && both.warnings == ["Same.", "Other."])
        #expect(PrintEstimate(plates: [a]) == a)
    }
}
#endif

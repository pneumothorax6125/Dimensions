// A Bambu Lab filament colour picked in the Appearance panel: the colour and the finish of that filament line, in one step.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@Suite @MainActor struct FilamentColourTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private let ivory = BambuStudioFilaments.FilamentColor(name: "Ivory White", color: BodyColor(red: UInt8(255), green: UInt8(250), blue: UInt8(240)), code: "11100")

    @Test func aMatteFilamentGivesItsColourAndAMatteFinishInOneUndoStep() async throws {
        let model = DocumentModel(document: .demo())
        let undo = UndoManager()
        model.undoManager = undo
        try await settle(model)
        let body = try #require(model.bodies.first).id

        model.applyFilament(ivory, finish: .matte, to: [body])
        #expect(model.displayColor(of: body) == ivory.color)
        #expect(model.displayMaterial(of: body) == .plastic)
        #expect(model.displayRoughness(of: body) == DocumentModel.filamentRoughness(.matte))

        undo.undo()
        #expect(model.displayColor(of: body) == nil, "one undo takes the whole filament away")
        #expect(model.displayMaterial(of: body) == nil)
    }

    @Test func eachFinishHasTheMaterialThatLooksLikeIt() {
        #expect(DocumentModel.filamentMaterial(.basic) == .plastic)
        #expect(DocumentModel.filamentMaterial(.silk) == .plastic)
        #expect(DocumentModel.filamentMaterial(.metal) == .metal)
        #expect(DocumentModel.filamentMaterial(.translucent) == .glass)
        #expect(DocumentModel.filamentMaterial(.wood) == .wood)
        #expect(DocumentModel.filamentRoughness(.matte)! > BodyMaterial.plastic.defaultRoughness, "matte is rougher than plain plastic")
        #expect(DocumentModel.filamentRoughness(.silk)! < BodyMaterial.plastic.defaultRoughness, "silk is glossier")
        #expect(DocumentModel.filamentRoughness(.basic) == nil, "basic PLA keeps plastic's own")
    }
}

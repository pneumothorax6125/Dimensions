// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

/// Versions of one design: named sets of parameter values to switch between.
@Suite struct DesignVariantTests {
    private func dock() -> CADDocument {
        CADDocument(parameters: [Parameter("PencilLength", "166 mm"), Parameter("Wall", "2 mm"), Parameter("Slot", "PencilLength + 2 * Wall")])
    }

    @Test func aSavedVersionComesBackAfterTheSizesChange() throws {
        var doc = dock()
        doc.saveVariant("Pencil USB-C")
        doc.parameters[0].expression = "180 mm"
        doc.saveVariant("Pencil Pro")
        #expect(doc.activeVariant == "Pencil Pro")
        let applied = doc.applyVariant("Pencil USB-C")
        #expect(applied)
        #expect(doc.parameters[0].expression == "166 mm" && doc.activeVariant == "Pencil USB-C")
        #expect(doc.parameters[2].expression == "PencilLength + 2 * Wall", "a parameter made of others keeps its formula")
        let missing = doc.applyVariant("Nothing")
        #expect(!missing)
    }

    @Test func savingUnderTheSameNameReplacesAndDeletingRemoves() {
        var doc = dock()
        doc.saveVariant("A")
        doc.parameters[1].expression = "3 mm"
        doc.saveVariant("A")
        #expect(doc.variants.count == 1 && doc.variants[0].values["Wall"] == "3 mm")
        doc.deleteVariant("A")
        #expect(doc.variants.isEmpty && doc.activeVariant == nil)
    }

    /// DIM-65: a version saved before a rename kept the old name, so switching to it left that size alone.
    @Test func renamingAParameterRenamesItInTheVersions() throws {
        var doc = dock()
        doc.saveVariant("Short")
        doc.parameters[0].expression = "180 mm"
        doc.saveVariant("Long")
        try doc.renameParameter("PencilLength", to: "Length")
        #expect(doc.activeVariant == "Long")
        doc.applyVariant("Short")
        #expect(doc.parameters[0].expression == "166 mm")
        #expect(doc.parameters[2].expression == "Length + 2 * Wall", "the formula follows the new name")
        #expect(doc.activeVariant == "Short")
    }

    @Test func versionsAreSavedInTheFileAndOldFilesHaveNone() throws {
        var doc = dock()
        doc.saveVariant("Small")
        let back = try JSONDecoder().decode(CADDocument.self, from: try JSONEncoder().encode(doc))
        #expect(back.variants == doc.variants)
        let old = try JSONDecoder().decode(CADDocument.self, from: try JSONEncoder().encode(dock()))
        #expect(old.variants.isEmpty)
        #expect(doc.ignoringPresentation == dock().ignoringPresentation, "switching nothing needs no rebuild")
    }
}

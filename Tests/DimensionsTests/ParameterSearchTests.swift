// The Parameters panel's search: which parameters a few typed words find.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Testing
@testable import Dimensions

@Suite struct ParameterSearchTests {
    let all = [
        Parameter("PlugBarLength", "CablePlugLength + 3", comment: "How far the plug bar reaches"),
        Parameter("PlugBarStart", "PencilCentreToFlat + PlugGap"),
        Parameter("GearModule", "1.25 mm", comment: "Tooth size of every gear"),
        Parameter("GearTeeth", "12", unit: .none),
    ]

    private func names(_ query: String) -> [String] { ParametersList.matching(all, query: query).map(\.name) }

    @Test func emptySearchShowsEverything() {
        #expect(names("") == all.map(\.name))
        #expect(names("   ") == all.map(\.name))
    }

    @Test func findsByNameFormulaOrNoteWhateverTheCase() {
        #expect(names("gear") == ["GearModule", "GearTeeth"])
        #expect(names("pencil") == ["PlugBarStart"])                  // in the formula
        #expect(names("tooth") == ["GearModule"])                     // in the note
        #expect(names("PLUGBAR") == ["PlugBarLength", "PlugBarStart"])
    }

    @Test func everyWordMustMatch() {
        #expect(names("plug start") == ["PlugBarStart"])
        #expect(names("gear zzz").isEmpty)
    }
}

// Each filament gets its own stiffness and strength for the Stress Test.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import CADCore

@Suite struct PrintMaterialTests {
    @Test func aFilamentLineNamesItsPlastic() {
        #expect(PrintMaterial.forFilament(line: "PLA Basic")?.name == "PLA")
        #expect(PrintMaterial.forFilament(line: "PETG Translucent")?.name == "PETG")
        #expect(PrintMaterial.forFilament(line: "ABS")?.youngsModulus == 2200)
        #expect(PrintMaterial.forFilament(line: nil)?.name == "PLA")
    }

    @Test func petgHFIsNotPETGBasic() {
        #expect(PrintMaterial.forFilament(line: "PETG HF")?.strength == 34)
        #expect(PrintMaterial.forFilament(line: "PETG Basic")?.strength == 48)
    }

    @Test func acrossTheLayersIsWeaker() {
        let pla = PrintMaterial.forFilament(line: "PLA Basic")!
        #expect(abs(pla.strength * pla.layerFactor - 35) < 1e-9, "Bambu's Z tensile strength")
    }

    @Test func tpuIsTooSoft() {
        #expect(PrintMaterial.forFilament(line: "TPU 95A") == nil)
    }

    @Test func anUnknownFilamentIsTakenForPLA() {
        let m = PrintMaterial.forFilament(line: "Unknown Stuff")
        #expect(m?.name == "PLA (assumed)")
        #expect(m?.strength == 39)
    }
}

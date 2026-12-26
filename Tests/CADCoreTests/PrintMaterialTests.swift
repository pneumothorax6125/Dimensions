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
        #expect(PrintMaterial.forFilament(line: "PETG Basic")?.strength == 51)
    }

    /// Bambu's current data sheets (PLA Basic and PETG Basic V3.0; PETG was reformulated and is about twice as stiff).
    @Test func plaAndPETGFollowTheV3Sheets() {
        let pla = PrintMaterial.forFilament(line: "PLA Basic")!, petg = PrintMaterial.forFilament(line: "PETG Basic")!
        #expect(pla.youngsModulus == 2580 && pla.strength == 35)
        #expect(petg.youngsModulus == 2780 && petg.strength == 51)
        #expect(abs(petg.strength * petg.layerFactor - 35) < 1e-9, "PETG's Z tensile strength")
    }

    @Test func acrossTheLayersIsWeaker() {
        let pla = PrintMaterial.forFilament(line: "PLA Basic")!
        #expect(abs(pla.strength * pla.layerFactor - 31) < 1e-9, "Bambu's Z tensile strength")
    }

    @Test func tpuIsJudgedByHowItBends() {
        #expect(PrintMaterial.forFilament(line: "TPU 95A")?.soft == true && PrintMaterial.forFilament(line: "TPU for AMS")?.youngsModulus == 67)
        #expect(["PLA Basic", "PETG HF", "ABS", "PC", "PAHT-CF"].allSatisfy { PrintMaterial.forFilament(line: $0)?.soft == false })
    }

    @Test func anUnknownFilamentIsTakenForPLA() {
        let m = PrintMaterial.forFilament(line: "Unknown Stuff")
        #expect(m?.name == "PLA (assumed)")
        #expect(m?.strength == 35)
    }
}

// How stiff and how strong each printed plastic is, for the Stress Test.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later

/// A printed plastic as the Stress Test sees it: stiffness and strength of printed test bars along the layers, and how much
/// weaker the bond between layers is.
public struct PrintMaterial: Sendable, Equatable {
    public var name: String
    public var youngsModulus: Double   // MPa, along the layers (X-Y)
    public var poisson: Double
    public var strength: Double        // MPa, tensile, along the layers (X-Y)
    public var layerFactor: Double     // tensile strength across the layers (Z) ÷ along them

    public init(name: String, youngsModulus: Double, poisson: Double, strength: Double, layerFactor: Double) {
        self.name = name; self.youngsModulus = youngsModulus; self.poisson = poisson
        self.strength = strength; self.layerFactor = layerFactor
    }

    // Stiffness and strength from Bambu Lab's Technical Data Sheets (printed specimens, ISO 527); the sheet's version is
    // noted beside each. The sheets give no Poisson's ratio; those are typical values for the plastic.
    static let pla = PrintMaterial(name: "PLA", youngsModulus: 2680, poisson: 0.36, strength: 39, layerFactor: 35.0 / 39)  // PLA Basic V2.0
    static let petg = PrintMaterial(name: "PETG", youngsModulus: 1460, poisson: 0.38, strength: 48, layerFactor: 39.0 / 48) // PETG Basic V2.0
    static let petgHF = PrintMaterial(name: "PETG HF", youngsModulus: 1810, poisson: 0.38, strength: 34, layerFactor: 23.0 / 34) // PETG HF V1.0
    static let abs = PrintMaterial(name: "ABS", youngsModulus: 2200, poisson: 0.35, strength: 41, layerFactor: 32.0 / 41)  // ABS V2.0
    static let asa = PrintMaterial(name: "ASA", youngsModulus: 2450, poisson: 0.35, strength: 37, layerFactor: 31.0 / 37)  // ASA V3.0
    static let pc = PrintMaterial(name: "PC", youngsModulus: 2110, poisson: 0.37, strength: 55, layerFactor: 34.0 / 55)    // PC V3.0
    static let pa = PrintMaterial(name: "PA", youngsModulus: 3860, poisson: 0.35, strength: 88, layerFactor: 64.0 / 88)    // PAHT-CF V2.0

    /// Steel, for checking the solver against textbook answers.
    public static let steelForTests = PrintMaterial(name: "Steel", youngsModulus: 210_000, poisson: 0.3, strength: 250, layerFactor: 1)

    /// The material of a filament line ("PLA Basic", "PETG HF"); no line is PLA. TPU is nil: too soft to simulate as a
    /// stiff solid. A plastic not in the table is taken for PLA, and says so.
    public static func forFilament(line: String?) -> PrintMaterial? {
        let words = (line ?? "").uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let table: [(String, PrintMaterial?)] = [("PETG", .petg), ("PET", .petg), ("ABS", .abs), ("ASA", .asa), ("TPU", nil),
                                                 ("PC", .pc), ("PA", .pa)]
        // The first word that names a plastic decides ("PAHT-CF" is a PA); a PLA one is PLA, not PA.
        for word in words {
            if word.hasPrefix("PLA") { return .pla }
            if let match = table.first(where: { word.hasPrefix($0.0) }) {
                if match.0 == "PETG", words.contains("HF") { return .petgHF }
                return match.1
            }
        }
        if line == nil || words.isEmpty { return .pla }
        var assumed = PrintMaterial.pla
        assumed.name = "PLA (assumed)"
        return assumed
    }
}

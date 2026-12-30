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
    /// The share of `strength` a weight left on for months is judged against: printed plastic under a lasting load creeps
    /// (slowly sags) and can break well below its short-test strength.
    ///
    /// A DESIGN VALUE, NOT MEASURED. 0.3 for every filament here, until better data. The anchor is printed PLA:
    /// held at a steady 15 MPa (about a third of its 39–50 MPa short-test strength) at 25 °C, test bars broke within
    /// 1.2–2.3 hours (Waseem et al. 2020, "Multi-Response Optimization of Tensile Creep Behavior of PLA 3D Printed Parts",
    /// Polymers 12(12):2962, doi:10.3390/polym12122962). The 1.5× and 3× bands of the verdict sit on top of this, so
    /// "Tight" under a lasting load means at most 0.2 × strength (about 8 MPa in PLA). No creep-rupture data for printed
    /// PETG was found (a University of Technology Sydney creep study notes how little there is); it gets the same value,
    /// as do the other filaments. Tune per filament here when measured data turns up.
    public var heldFraction: Double
    /// How many times stronger it is squeezed than pulled (compressive ÷ tensile strength). 1: it gives way the same either
    /// way, and the stress is judged by von Mises (PETG, ABS, PC… yield). Above 1 a brittle plastic, judged by
    /// Drucker–Prager, which credits squeezing and is stricter where it is pulled two ways at once (at a notch).
    ///
    /// PLA's 1.5 is A DESIGN VALUE: printed PLA is reported at roughly 1.3 to 2 times its tensile strength in compression
    /// (it varies with infill and direction more than the tensile figure does); 1.5 stays on the careful side.
    public var compressionFactor: Double
    /// Rubbery: it bends out of shape long before it breaks, so `strength` is the stress up to which the test can be trusted, not
    /// where it breaks, and the result talks about bending.
    public var soft = false
    /// mm from a sharp inner corner to where the stress in the plastic is judged, in a part thick enough for it (see `StressCorners`).
    /// 0.7, about a line and a half of a 0.4 mm nozzle, is A DESIGN VALUE.
    ///
    /// PLA's 2.3 is measured: half the critical distance of 4.6 mm that Ahmed and Susmel fitted to about a hundred notched and cracked bars of
    /// printed PLA, pulled and bent (2018, doi:10.1111/ffe.12746). Their pulled bars broke at nearly the stress of plain ones, however sharp the notch.
    /// All were printed flat, so it says nothing about a corner pulled across the layers.
    ///
    /// Plain PETG's 1.4 is worked out the same way, half of (toughness ÷ strength)² ÷ π, from printed bars broken by Khosravani and others (2025,
    /// doi:10.3390/jmmp9100339): 1.4 and 1.9 with the slot milled, 2.9 with it printed. The least of them is taken. It isn't used for PETG HF or
    /// for plastics with fibres in them, which weren't broken.
    public var cornerReach = 0.7

    public init(name: String, youngsModulus: Double, poisson: Double, strength: Double, layerFactor: Double,
                heldFraction: Double = 0.3, compressionFactor: Double = 1, soft: Bool = false, cornerReach: Double = 0.7) {
        self.soft = soft; self.cornerReach = cornerReach
        self.name = name; self.youngsModulus = youngsModulus; self.poisson = poisson
        self.strength = strength; self.layerFactor = layerFactor; self.heldFraction = heldFraction
        self.compressionFactor = compressionFactor
    }

    // Stiffness and strength from Bambu Lab's Technical Data Sheets (printed specimens, ISO 527); the sheet's version is
    // noted beside each. The sheets give no Poisson's ratio; those are typical values for the plastic. The sheets test solid
    // bars (PLA's also annealed and dried), so the across-the-layers figure is a best case for a real part.
    static let pla = PrintMaterial(name: "PLA", youngsModulus: 2580, poisson: 0.36, strength: 35, layerFactor: 31.0 / 35,
                                   compressionFactor: 1.5, cornerReach: 2.3)  // PLA Basic V3.0
    static let petg = PrintMaterial(name: "PETG", youngsModulus: 2780, poisson: 0.38, strength: 51, layerFactor: 35.0 / 51,
                                    cornerReach: 1.4) // PETG Basic V3.0 (reformulated)
    static let petgHF = PrintMaterial(name: "PETG HF", youngsModulus: 1810, poisson: 0.38, strength: 34, layerFactor: 23.0 / 34) // PETG HF V1.0
    static let abs = PrintMaterial(name: "ABS", youngsModulus: 2200, poisson: 0.35, strength: 41, layerFactor: 32.0 / 41)  // ABS V2.0
    static let asa = PrintMaterial(name: "ASA", youngsModulus: 2450, poisson: 0.35, strength: 37, layerFactor: 31.0 / 37)  // ASA V3.0
    static let pc = PrintMaterial(name: "PC", youngsModulus: 2110, poisson: 0.37, strength: 55, layerFactor: 34.0 / 55)    // PC V3.0
    static let pa = PrintMaterial(name: "PA", youngsModulus: 3860, poisson: 0.35, strength: 88, layerFactor: 64.0 / 88)    // PAHT-CF V2.0

    /// TPU 95A from UltiMaker's sheet (V2.01), measured at small stretches, which is what this test works out: 67 MPa stiff, 4.1 MPa
    /// (3.8 to 4.3 by print direction) when bent to 9–10 % stretch. Past that rubber no longer answers in a straight line, so 4 MPa is the limit here; it breaks only
    /// at 24 MPa along the layers and 6.4 across them, both above it (hence no layer factor). Bambu's own sheet (TPU 95A V3.0)
    /// gives 9.2 MPa stiffness with no word on the stretch it was read at; makes differ. Poisson's ratio is really nearer 0.5; 0.45
    /// keeps the elements from locking up.
    static let tpu = PrintMaterial(name: "TPU", youngsModulus: 67, poisson: 0.45, strength: 4, layerFactor: 1, soft: true)

    /// Steel, for checking the solver against textbook answers.
    public static let steelForTests = PrintMaterial(name: "Steel", youngsModulus: 210_000, poisson: 0.3, strength: 250, layerFactor: 1,
                                                    heldFraction: 1)

    /// Plain steel, for what is bought and not printed: bolts, nuts, bearings, rods. 240 MPa is where the softest common bolts (class 4.6)
    /// begin to stretch; most are stronger.
    public static let steel = PrintMaterial(name: "steel", youngsModulus: 210_000, poisson: 0.3, strength: 240, layerFactor: 1, heldFraction: 1)
    /// Steel's density, g/cm³.
    public static let steelDensity = 7.85

    /// The material of a filament line ("PLA Basic", "PETG HF"); no line is PLA. TPU is `soft`. A plastic not in the
    /// table is taken for PLA, and says so.
    public static func forFilament(line: String?) -> PrintMaterial? {
        let words = (line ?? "").uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let table: [(String, PrintMaterial?)] = [("PETG", .petg), ("PET", .petg), ("ABS", .abs), ("ASA", .asa), ("TPU", .tpu),
                                                 ("PC", .pc), ("PA", .pa)]
        // The first word that names a plastic decides ("PAHT-CF" is a PA); a PLA one is PLA, not PA.
        for word in words {
            if word.hasPrefix("PLA") { return .pla }
            if let match = table.first(where: { word.hasPrefix($0.0) }) {
                if match.0 == "PETG", words.contains("HF") { return .petgHF }
                if match.1 == .petg, match.0 != "PETG" || words.contains("CF") || words.contains("GF") {
                    var other = PrintMaterial.petg  // the nearest there is, but its corners weren't measured
                    other.cornerReach = 0.7
                    return other
                }
                return match.1
            }
        }
        if line == nil || words.isEmpty { return .pla }
        var assumed = PrintMaterial.pla
        assumed.name = "PLA (assumed)"
        return assumed
    }
}

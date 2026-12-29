// About how much filament a body takes to print, from its volume and its surface area: a slicer prints the outside as solid walls
// and skins and fills the inside sparsely. The walls are taken as a solid layer just under 1 mm thick below the whole surface (two
// lines, or the top and bottom layers, come close to that), and the inside as 15 % infill. A guide for ordering and budgeting, not a slice:
// a slicer's own number can be off from it by a fifth either way.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum FilamentEstimate {
    /// PLA's density (g/cm³). PETG is about 1.27, ABS 1.04.
    public static let plaDensity = 1.24
    /// How thick the solid outside is taken to be (mm), and how full the inside (0 to 1).
    /// Two lines of a 0.4 mm nozzle are 0.87 mm, and the top and bottom layers come to 0.6 to 1 mm. (Taken as 1 mm it was 7 to 15 % over
    /// real slices.)
    public static let shellThickness = 0.87
    public static let infill = 0.15

    /// How many walls that solid outside stands for: each wall more or less adds or takes away half of it.
    public static let walls = 2

    /// The plastic a body takes (mm³): its solid outside, then the sparse inside.
    public static func printedVolume(volume: Double, area: Double, infill: Double = infill, walls: Int = walls) -> Double {
        guard volume > 0 else { return 0 }
        let thickness = shellThickness * Double(max(1, walls)) / Double(Self.walls)
        let shell = min(volume, max(0, area) * thickness)
        return shell + (volume - shell) * min(1, max(0, infill))
    }

    /// Grams of filament for a body of this volume (mm³) and surface area (mm²), with the slicer's infill (0 to 1) and walls.
    public static func grams(volume: Double, area: Double, density: Double = plaDensity, infill: Double = infill,
                             walls: Int = walls) -> Double {
        printedVolume(volume: volume, area: area, infill: infill, walls: walls) / 1000 * density
    }

    /// The density (g/cm³) of a filament line's plastic, told by its name ("PETG HF", "ASA Aero"); PLA for one not known.
    public static func density(line: String?) -> Double {
        let name = (line ?? "").uppercased()
        let table: [(String, Double)] = [("PETG", 1.27), ("PET", 1.27), ("ABS", 1.04), ("ASA", 1.07), ("TPU", 1.21),
                                         ("PC", 1.20), ("PA", 1.12), ("PVA", 1.23), ("HIPS", 1.04)]
        // The first word that names a plastic decides ("PAHT-CF" is a PA); a PLA one is PLA, not PA.
        for word in name.split(whereSeparator: { !$0.isLetter }) {
            if word.hasPrefix("PLA") { return plaDensity }
            if let match = table.first(where: { word.hasPrefix($0.0) }) { return match.1 }
        }
        return plaDensity
    }
}

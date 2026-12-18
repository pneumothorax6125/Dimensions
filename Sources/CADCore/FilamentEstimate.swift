// About how much filament a body takes to print, from its volume and its surface area: a slicer prints the outside as solid walls
// and skins and fills the inside sparsely. The walls are taken as a 1 mm solid layer under the whole surface (two or three lines
// plus the top and bottom layers come close to that), and the inside as 15 % infill. A guide for ordering and budgeting, not a slice:
// a slicer's own number can be off from it by a fifth either way.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum FilamentEstimate {
    /// PLA's density (g/cm³). PETG is about 1.27, ABS 1.04.
    public static let plaDensity = 1.24
    /// How thick the solid outside is taken to be (mm), and how full the inside (0 to 1).
    public static let shellThickness = 1.0
    public static let infill = 0.15

    /// The plastic a body takes (mm³): its solid outside, then the sparse inside.
    public static func printedVolume(volume: Double, area: Double) -> Double {
        guard volume > 0 else { return 0 }
        let shell = min(volume, max(0, area) * shellThickness)
        return shell + (volume - shell) * infill
    }

    /// Grams of filament for a body of this volume (mm³) and surface area (mm²).
    public static func grams(volume: Double, area: Double, density: Double = plaDensity) -> Double {
        printedVolume(volume: volume, area: area) / 1000 * density
    }
}

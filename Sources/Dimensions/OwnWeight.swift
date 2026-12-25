// The part's own weight in a strength test, and directions in plain words: which way down is, and the axes Split and Mold cut along.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import simd

/// What a printed body weighs: its filament's density times the plastic it takes, solid walls and a sparse inside.
enum OwnWeight {
    /// The infill and walls the print settings picked in Bambu Studio use (15 % and 2 without them).
    static var infill: Double { Preferences.bambuStudioProcess?.infill ?? FilamentEstimate.infill }
    static var walls: Int { Preferences.bambuStudioProcess?.wallLoops ?? FilamentEstimate.walls }

    /// N per mm³ of the part's outside (its whole volume): the plastic's density times the share of it that is printed
    /// (FilamentEstimate.printedVolume), times g. 1 g/cm³ is 1e-6 kg per mm³.
    /// `infill` and `walls` are the part's own when it says.
    static func perVolume(volume: Double, area: Double, filament: String?, infill: Double = OwnWeight.infill, walls: Int = OwnWeight.walls) -> Double {
        guard volume > 0 else { return 0 }
        let share = FilamentEstimate.printedVolume(volume: volume, area: area, infill: infill, walls: walls) / volume
        return FilamentEstimate.density(line: filament) * 1e-6 * share * StressPush.gravity
    }
}

extension MoldAxis {
    /// The way pieces follow one another along this axis, as the front view shows it: "left to right".
    var piecesWords: String {
        switch self {
        case .x: "left to right"
        case .y: "front to back"
        case .z: "bottom to top"
        }
    }
    /// The two sides a cut square to this axis makes: "Left and right".
    var sidesWords: String {
        switch self {
        case .x: "Left and right"
        case .y: "Front and back"
        case .z: "Top and bottom"
        }
    }
    /// The same in a sentence: "left and right halves".
    var halvesWords: String { sidesWords.lowercased() + " halves" }
}

extension StressPanel {
    /// Which way down is, as the front view shows the part (from −Y: +X to the right, +Z up).
    static func title(of down: StressSetup.Down) -> String {
        switch down {
        case .minusZ: "As drawn"
        case .plusZ: "Upside down"
        case .minusY: "Toward the front"
        case .plusY: "Toward the back"
        case .minusX: "Toward the left"
        case .plusX: "Toward the right"
        }
    }
}

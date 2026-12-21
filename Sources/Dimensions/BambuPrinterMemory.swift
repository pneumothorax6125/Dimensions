// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation

/// The printer when it follows Bambu Studio ("As in Bambu Studio"). When Bambu Studio's files can't be read (it is updating, the
/// printer profile is missing), the last printer read from it is used, so a new split is not quietly cut for a bigger bed; with none
/// read yet the list's default is used, and that is flagged so the check panel and the toolbar can say so.
enum BambuPrinterMemory {
    enum State: Equatable { case read, remembered, fallback }

    struct Follow: Equatable {
        var name: String
        var volume: SIMD3<Double>
        var state: State
    }

    private static let nameKey = "bambuStudioLastPrinterName"
    private static let volumeKey = "bambuStudioLastPrinterVolume"

    /// What to use, given what was just read (nil when it couldn't be): it is remembered in `defaults` when it could.
    static func follow(_ read: BambuStudioPrinter?, defaults: UserDefaults = .standard) -> Follow {
        let fallback = PrinterPreset.preset(PrinterPreset.defaultID)!
        if let read {
            if defaults.string(forKey: nameKey) != read.name { defaults.set(read.name, forKey: nameKey) }
            let v = [read.volume.x, read.volume.y, read.volume.z]
            if defaults.array(forKey: volumeKey) as? [Double] != v { defaults.set(v, forKey: volumeKey) }
            return Follow(name: read.name, volume: read.volume, state: .read)
        }
        if let name = defaults.string(forKey: nameKey), let v = defaults.array(forKey: volumeKey) as? [Double], v.count == 3,
           v.allSatisfy({ $0 > 10 && $0 < 5000 }) {
            return Follow(name: name, volume: SIMD3(v[0], v[1], v[2]), state: .remembered)
        }
        return Follow(name: "your printer", volume: fallback.volume, state: .fallback)
    }
}

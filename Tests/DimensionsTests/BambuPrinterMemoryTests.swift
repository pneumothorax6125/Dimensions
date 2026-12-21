// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

/// "As in Bambu Studio" when Bambu Studio can't be read: the last printer read from it, else a fallback that says so.
@Suite struct BambuPrinterMemoryTests {
    private func emptyDefaults() -> UserDefaults {
        let name = "bambu-memory-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    private var emptyFolder: URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bambu-empty-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func withNothingReadEverTheFallbackIsFlagged() {
        let f = BambuPrinterMemory.follow(BambuStudioPrinter.read(from: emptyFolder), defaults: emptyDefaults())
        #expect(f.state == .fallback)
        #expect(f.volume == PrinterPreset.preset(PrinterPreset.defaultID)!.volume)
    }

    @Test func anEmptyFolderGivesTheLastPrinterReadFromBambuStudio() {
        let d = emptyDefaults()
        let mini = BambuStudioPrinter(name: "Bambu Lab A1 mini", volume: SIMD3(180, 180, 180))
        #expect(BambuPrinterMemory.follow(mini, defaults: d).state == .read)
        let later = BambuPrinterMemory.follow(BambuStudioPrinter.read(from: emptyFolder), defaults: d)
        #expect(later.state == .remembered)
        #expect(later.volume == SIMD3(180, 180, 180))
        #expect(later.name == "Bambu Lab A1 mini")
    }
}

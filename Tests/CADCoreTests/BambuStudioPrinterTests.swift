// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

/// "Get from Bambu Studio": the printer picked in Bambu Studio, and its bed, read from Bambu Studio's own files.
@Suite struct BambuStudioPrinterTests {
    /// A Bambu Studio support folder with the given picked printer and machine profiles.
    private func folder(machine: String?, profiles: [String: [String: Any]], user: [String: [String: Any]] = [:]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bambu-\(UUID().uuidString)")
        func write(_ object: Any, _ path: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object).write(to: url)
        }
        var presets: [String: Any] = ["filaments": ["Bambu PLA Basic"]]
        if let machine { presets["machine"] = machine }
        try write(["app": ["x": "1"], "presets": presets], "BambuStudio.conf")
        for (name, p) in profiles { try write(p, "system/BBL/machine/\(name).json") }
        for (name, p) in user { try write(p, "user/12345/machine/\(name).json") }
        return root
    }

    @Test func readsThePickedPrinterAndItsBed() throws {
        let root = try folder(machine: "Bambu Lab A1 mini 0.4 nozzle", profiles: [
            "Bambu Lab A1 mini 0.4 nozzle": ["name": "Bambu Lab A1 mini 0.4 nozzle", "inherits": "common",
                                              "printable_area": ["0x0", "180x0", "180x180", "0x180"], "printable_height": "180"],
        ])
        let p = try #require(BambuStudioPrinter.read(from: root))
        #expect(p.name == "Bambu Lab A1 mini 0.4 nozzle" && p.volume == SIMD3(180, 180, 180))
    }

    @Test func aSizeLeftToAParentProfileIsFoundThere() throws {
        let root = try folder(machine: "My X1", profiles: [
            "Bambu Lab X1 Carbon 0.4 nozzle": ["name": "Bambu Lab X1 Carbon 0.4 nozzle", "inherits": "fdm_bbl_3dp_001_common"],
            "fdm_bbl_3dp_001_common": ["name": "fdm_bbl_3dp_001_common", "inherits": "fdm_machine_common",
                                       "printable_area": ["0x0", "256x0", "256x256", "0x256"]],
            "fdm_machine_common": ["name": "fdm_machine_common", "printable_height": "250"],
        ], user: ["My X1": ["name": "My X1", "inherits": "Bambu Lab X1 Carbon 0.4 nozzle"]])
        let p = try #require(BambuStudioPrinter.read(from: root), "a printer the user saved in Bambu Studio counts too")
        #expect(p.volume == SIMD3(256, 256, 250))
    }

    @Test func nothingWhenBambuStudioCannotSay() throws {
        #expect(BambuStudioPrinter.read(from: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")) == nil, "not installed")
        #expect(BambuStudioPrinter.read(from: try folder(machine: nil, profiles: [:])) == nil, "no printer picked")
        let noSize = try folder(machine: "Odd", profiles: ["Odd": ["name": "Odd", "inherits": "Odd"]])
        #expect(BambuStudioPrinter.read(from: noSize) == nil, "no bed size, and a profile that inherits itself ends")
    }
}

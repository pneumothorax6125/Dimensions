// The print settings picked in Bambu Studio (layer height, line width, top pattern, seam), read from its own files.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct BambuStudioProcessTests {
    /// A Bambu Studio support folder with the given picked process and process profiles (system and user).
    private func folder(process: String?, profiles: [String: [String: Any]], user: [String: [String: Any]] = [:]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("bambu-process-\(UUID().uuidString)")
        func write(_ object: Any, _ path: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: object).write(to: url)
        }
        var presets: [String: Any] = ["machine": "Bambu Lab A1 mini 0.4 nozzle", "filaments": ["Bambu PLA Basic @BBL A1M"]]
        if let process { presets["process"] = process }
        try write(["app": ["x": "1"], "presets": presets], "BambuStudio.conf")
        for (name, p) in profiles { try write(p, "system/BBL/process/\(name).json") }
        for (name, p) in user { try write(p, "user/12345/process/\(name).json") }
        return root
    }

    /// The chain Bambu Studio ships for the A1 mini's standard profile: the values sit two parents up.
    private let standard: [String: [String: Any]] = [
        "0.20mm Standard @BBL A1M": ["name": "0.20mm Standard @BBL A1M", "inherits": "fdm_process_single_0.20"],
        "fdm_process_single_0.20": ["name": "fdm_process_single_0.20", "inherits": "fdm_process_common", "top_shell_layers": "5"],
        "fdm_process_common": ["name": "fdm_process_common", "layer_height": "0.2", "line_width": "0.42",
                               "outer_wall_line_width": "0.42", "top_surface_pattern": "monotonicline",
                               "seam_position": "aligned", "wall_loops": "2"],
    ]

    @Test func readsThePickedProcessThroughItsParents() throws {
        let root = try folder(process: "0.20mm Standard @BBL A1M", profiles: standard)
        let p = try #require(BambuStudioProcess.read(from: root))
        #expect(p.name == "0.20mm Standard @BBL A1M")
        #expect(p.layerHeight == 0.2 && p.lineWidth == 0.42 && p.wallLoops == 2)
        #expect(p.topPattern == .monotonicLine && p.seam == .aligned)
        #expect(p.infill == nil, "the profile says no infill: unknown")
    }

    /// The sparse infill, written as a share ("20%"), for the weight estimate.
    @Test func readsTheInfill() throws {
        var profiles = standard
        profiles["fdm_process_common"]?["sparse_infill_density"] = "20%"
        let p = try #require(BambuStudioProcess.read(from: try folder(process: "0.20mm Standard @BBL A1M", profiles: profiles)))
        #expect(p.infill == 0.2)
        #expect(p.infillPattern == nil)
        profiles["fdm_process_common"]?["sparse_infill_pattern"] = "gyroid"
        #expect(BambuStudioProcess.read(from: try folder(process: "0.20mm Standard @BBL A1M", profiles: profiles))?.infillPattern == "gyroid")
    }

    /// The top and bottom layers' depth, for the strength test: the layers, or the least thickness where that is more.
    @Test func readsTheTopAndBottomLayers() throws {
        var profiles = standard
        profiles["fdm_process_common"]?["bottom_shell_layers"] = "3"
        let plain = try #require(BambuStudioProcess.read(from: try folder(process: "0.20mm Standard @BBL A1M", profiles: profiles)))
        #expect(abs((plain.topShell ?? 0) - 1) < 1e-9 && abs((plain.bottomShell ?? 0) - 0.6) < 1e-9)
        profiles["fdm_process_common"]?["bottom_shell_thickness"] = "0.8"
        let thick = try #require(BambuStudioProcess.read(from: try folder(process: "0.20mm Standard @BBL A1M", profiles: profiles)))
        #expect(abs((thick.bottomShell ?? 0) - 0.8) < 1e-9)
    }

    @Test func aProcessTheUserSavedWinsWhereItSaysSomething() throws {
        let root = try folder(process: "My fine", profiles: standard, user: [
            "My fine": ["name": "My fine", "inherits": "0.20mm Standard @BBL A1M", "layer_height": "0.12",
                        "top_surface_pattern": "hilbertcurve", "seam_position": "back", "wall_loops": "3"],
        ])
        let p = try #require(BambuStudioProcess.read(from: root))
        #expect(p.layerHeight == 0.12 && p.wallLoops == 3, "the user's own values")
        #expect(p.lineWidth == 0.42, "what it leaves out comes from what it inherits")
        #expect(p.topPattern == .hilbert && p.seam == .back)
    }

    @Test func aMissingOuterWallWidthIsTheLineWidthAndOddValuesKeepTheDefaults() throws {
        let root = try folder(process: "Odd", profiles: [
            "Odd": ["name": "Odd", "layer_height": ["0.16"], "line_width": "0.45", "top_surface_pattern": "something new",
                    "seam_position": "?", "wall_loops": "x"],
        ])
        let p = try #require(BambuStudioProcess.read(from: root), "a value in a one-item list is read too")
        #expect(p.layerHeight == 0.16 && p.lineWidth == 0.45)
        #expect(p.topPattern == .monotonic && p.seam == .aligned && p.wallLoops == 2, "Bambu Studio's defaults")
    }

    @Test func nothingWhenBambuStudioCannotSay() throws {
        #expect(BambuStudioProcess.read(from: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)")) == nil, "not installed")
        #expect(BambuStudioProcess.read(from: try folder(process: nil, profiles: standard)) == nil, "no process picked")
        let loop = try folder(process: "Loop", profiles: ["Loop": ["name": "Loop", "inherits": "Loop", "wall_loops": "2"]])
        #expect(BambuStudioProcess.read(from: loop) == nil, "no layer height, and a profile that inherits itself ends")
    }
}

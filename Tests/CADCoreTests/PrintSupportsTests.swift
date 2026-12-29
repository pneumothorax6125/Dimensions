// The supports out of a slice: whose they are, what they weigh, and their shape.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct PrintSupportsTests {
    /// A square of the part's wall and one line of support for each of two objects, and a prime tower.
    private static let gcode = """
    M83
    ; CHANGE_LAYER
    ; Z_HEIGHT: 0.2
    ; LAYER_HEIGHT: 0.2
    ; LINE_WIDTH: 0.4
    ; OBJECT_ID: 8
    ; FEATURE: Outer wall
    G1 X10 Y10 Z0.2
    G1 X30 E1
    G1 Y30 E1
    G1 X10 E1
    G1 Y10 E1
    ; FEATURE: Support
    G1 X40 Y10
    G1 X50 E.5
    ; OBJECT_ID: 23
    ; FEATURE: Outer wall
    G1 X100 Y100
    G1 X120 E1
    G1 Y140 E1
    G1 X100 E1
    G1 Y100 E1
    ; FEATURE: Support interface
    G1 X130 Y100
    G1 X140 E.5
    ; FEATURE: Prime tower
    G1 X200 Y200
    G1 X240 E2
    """

    private static let listed = [SlicedObject(name: "Body 1", corner: SIMD3(99.8, 99.8, 0), size: SIMD2(20.4, 40.4)),
                                 SlicedObject(name: "Body 2", corner: SIMD3(9.8, 9.8, 0), size: SIMD2(20.4, 20.4))]

    @Test func eachSupportGoesToTheObjectItHoldsUp() throws {
        let found = GCodeToolpaths.parse(Self.gcode).supports(of: Self.listed)
        #expect(found.count == 2)
        let second = try #require(found.first { $0.object == "Body 2" }), first = try #require(found.first { $0.object == "Body 1" })
        #expect(second.paths.count == 1 && second.paths[0].start.x == 40, "\(second.paths)")
        #expect(first.paths.count == 1 && first.paths[0].start.x == 130)
        #expect(first.corner == Self.listed[0].corner)
        #expect(GCodeToolpaths.parse(Self.gcode).supports(of: [SlicedObject(name: "Body 1", corner: SIMD3(400, 400, 0), size: SIMD2(5, 5))]).isEmpty,
                "none is better than one under the wrong body")
    }

    /// The bodies are elsewhere on the app's plates than on the slicer's.
    @Test func theyAreDrawnWhereTheBodyIs() throws {
        let found = GCodeToolpaths.parse(Self.gcode).supports(of: Self.listed)
        let mesh = try #require(SupportMesh(found, boxes: [SIMD3(0, 0, 0), SIMD3(500, 0, 0)]))
        let x = stride(from: 0, to: mesh.shell.positions.count, by: 3).map { mesh.shell.positions[$0] }
        // Body 1's line starts 30.2 mm from its corner, Body 2's as far from its own.
        let low = try #require(x.min()), high = try #require(x.max())
        #expect(abs(low - 30.2) < 0.01 && abs(high - 540.2) < 0.01, "\(x)")
        #expect(SupportMesh([], boxes: [.zero]) == nil)
        #expect(mesh.shell.indices.allSatisfy { Int($0) < mesh.shell.positions.count / 3 })
    }

    /// 18 g was said where 5 g are fed: what is flushed for another colour counted as part of the supports.
    @Test func whatIsThrownAwayForAColourIsNoSupport() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("supports-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(Self.gcode.utf8).write(to: folder.appendingPathComponent("plate_1.gcode"))
        try Data("""
        {"sliced_plates": [{"id": 1, "total_predication": 100.0, "main_predication": 90.0, "filament_change_times": 1, "warning_message": "It floats.",
          "filaments": [{"id": 1, "total_used_g": 50.0, "main_used_g": 11.0}, {"id": 2, "total_used_g": 30.0, "main_used_g": 11.0}],
          "objects": [{"name": "Body 1", "bbox": {"x": 99.8, "y": 99.8, "z": 0.0, "width": 20.4, "depth": 40.4, "height": 5.0}}]}]}
        """.utf8).write(to: folder.appendingPathComponent("result.json"))
        let e = try #require(PrintEstimate(slicedIn: folder))
        // 20 of the 220 mm that are laid for the parts and their supports.
        #expect(e.grams == 80 && abs(e.supportGrams - 2) < 0.001 && abs(e.purgedGrams - 58) < 0.001, "\(e.supportGrams)")
        #expect(e.warnings == ["It floats."])
        #expect(e.supports.map(\.object) == ["Body 1"])
    }

    @Test func aLineIsStraightenedOnlyWhereItCantBeSeen() {
        let nearly = (0...10).map { SIMD3<Float>(Float($0), $0 % 2 == 0 ? 0 : 0.03, 1) }
        #expect(SupportShell.straightened(nearly).count < 5)
        let corner: [SIMD3<Float>] = [SIMD3(0, 0, 1), SIMD3(5, 0, 1), SIMD3(5, 5, 1)]
        #expect(SupportShell.straightened(corner) == corner)
    }

    /// A line of another filament is sliced as that filament, when Bambu Studio has it for the picked printer and nozzle.
    @Test func theFilamentsOwnPresetIsFound() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("presets-\(UUID().uuidString)")
        let kind = folder.appendingPathComponent("system/BBL/filament")
        try FileManager.default.createDirectory(at: kind, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func put(_ name: String, _ machine: String) throws {
            try JSONSerialization.data(withJSONObject: ["name": name, "compatible_printers": [machine]]).write(to: kind.appendingPathComponent("\(name).json"))
        }
        try put("Bambu ABS @BBL P2S", "Bambu Lab P2S 0.4 nozzle")
        try put("Bambu PC @BBL P2S 0.2 nozzle", "Bambu Lab P2S 0.2 nozzle")
        func find(_ line: String, _ nozzle: String) -> String? {
            BambuStudioSlicer.filamentPreset(line: line, in: .init(machine: "Bambu Lab P2S \(nozzle) nozzle", process: "", filaments: ["Bambu PLA Basic @BBL P2S"]), folder: folder)
        }
        #expect(find("ABS", "0.4") == "Bambu ABS @BBL P2S")
        #expect(find("ABS", "0.2") == nil, "that one is for the 0.4 nozzle")
        #expect(find("PC", "0.2") == "Bambu PC @BBL P2S 0.2 nozzle")
        #expect(find("PC", "0.4") == nil)
    }
}

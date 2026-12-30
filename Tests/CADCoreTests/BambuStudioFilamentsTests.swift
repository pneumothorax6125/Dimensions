// Bambu Lab's filament colours, read from Bambu Studio's own colour list.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADCore

@Suite struct BambuStudioFilamentsTests {
    /// The shape of Bambu Studio's filaments_color_codes.json, cut down.
    static let sample = """
    {"data": [
      {"fila_color_code": "10300", "fila_type": "PLA Basic", "fila_color_name": {"en": "Orange", "de": "Orange"}, "fila_color": ["#FF6A13FF"]},
      {"fila_color_code": "10900", "fila_type": "PLA Basic", "fila_color_name": {"en": "Arctic Whisper"}, "fila_color": ["#9CDBD9FF", "#FFFFFFFF"]},
      {"fila_color_code": "11100", "fila_type": "PLA Matte", "fila_color_name": {"en": "Ivory White"}, "fila_color": ["#FFFFFFFF"]},
      {"fila_color_code": "13400", "fila_type": "PLA Silk", "fila_color_name": {"en": "Gold"}, "fila_color": ["#F4A925FF"]},
      {"fila_color_code": "10101", "fila_type": "PLA Basic", "fila_color_name": {"en": "Black"}, "fila_color": ["#000000FF"]},
      {"fila_color_code": "x", "fila_type": "PLA Basic", "fila_color_name": {"en": "Broken"}, "fila_color": ["nope"]}
    ], "total": 6}
    """

    @Test func linesKeepBambusOrderAndHoldOnlySingleColours() throws {
        let lines = BambuStudioFilaments.parse(Data(Self.sample.utf8))
        #expect(lines.map(\.name) == ["PLA Basic", "PLA Matte", "PLA Silk"])
        let basic = try #require(lines.first)
        #expect(basic.colors.map(\.name) == ["Orange", "Black"], "a gradient and an unreadable colour are left out")
        #expect(basic.colors.first?.color == BodyColor(hex: "#FF6A13"))
        #expect(basic.colors.first?.code == "10300")
    }

    @Test func eachLineHasTheFinishItsNameSays() {
        let lines = BambuStudioFilaments.parse(Data(Self.sample.utf8))
        #expect(lines.map(\.finish) == [.basic, .matte, .silk])
        #expect(BambuStudioFilaments.Finish(lineName: "PLA Metal") == .metal)
        #expect(BambuStudioFilaments.Finish(lineName: "PETG Translucent") == .translucent)
        #expect(BambuStudioFilaments.Finish(lineName: "PLA Wood") == .wood)
        #expect(BambuStudioFilaments.Finish(lineName: "PETG HF") == .basic)
    }

    @Test func linesAreGroupedByPlasticWithLoneOnesUnderOther() {
        let names = ["PLA Basic", "PVA", "PETG HF", "PLA-CF", "PET-CF", "PA6-GF", "PETG-CF", "PAHT-CF", "PLA Matte"]
        let families = BambuStudioFilaments.families(of: names.map { .init(name: $0, finish: .basic, colors: []) })
        #expect(families.map(\.name) == ["PLA", "PETG", "PA", "Other"])
        #expect(families.map { $0.lines.map(\.name) } == [
            ["PLA Basic", "PLA-CF", "PLA Matte"], ["PETG HF", "PETG-CF"], ["PA6-GF", "PAHT-CF"], ["PVA", "PET-CF"],
        ])
    }

    @Test func noBambuStudioMeansNoColours() {
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(BambuStudioFilaments.read(from: nowhere).isEmpty)
    }

    @Test func theListIsReadFromBambuStudiosSystemFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("system/BBL/filament")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(Self.sample.utf8).write(to: folder.appendingPathComponent("filaments_color_codes.json"))
        #expect(BambuStudioFilaments.read(from: root).count == 3)
    }
}

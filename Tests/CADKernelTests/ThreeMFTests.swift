// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

/// 3MF export: a zip of three parts that a slicer can read.
@Suite struct ThreeMFTests {
    private func block() throws -> KBody {
        var s = Sketch()
        s.addRectangle(0, 0, 20, 10)
        var d = CADDocument()
        d.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))]
        d.features.append(Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk",
            profiles: [ProfileRef(curves: [], hintU: 10, hintV: 5)], extent: .distance("5 mm")))))
        return try #require(Regenerator.regenerate(d).body("e"))
    }

    /// DIM-92: the print settings kept with a part go into the file as each object's own, by Bambu Studio's names.
    @Test func thePartsPrintSettingsAreWrittenForBambuStudio() throws {
        let objects: [ThreeMF.Object] = [.init(name: "Box", mesh: try block().tessellate(linearDeflection: 0.02))]
        let choices = PrintChoices(walls: 4, infill: 0.4, layerHeight: 0.28, supports: true)
        let xml = ThreeMF.settingsXML(objects, choices)
        for (key, value) in [("wall_loops", "4"), ("sparse_infill_density", "40%"), ("layer_height", "0.28"), ("enable_support", "1")] {
            #expect(xml.contains("key=\"\(key)\" value=\"\(value)\""), "\(xml)")
        }
        #expect((try? XMLDocument(xmlString: xml)) != nil)
        let name = Data("Metadata/model_settings.config".utf8)
        #expect(try ThreeMF.data(objects, choices: choices).range(of: name) != nil)
        #expect(try ThreeMF.data(objects).range(of: name) == nil, "nothing chosen, nothing written")
    }

    /// The same 3MF sliced by the real Bambu Studio: the layers come out as high as the part says.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app")))
    func bambuStudioSlicesWithThePartsSettings() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("choices-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        let picked = try #require(BambuStudioSlicer.selectedPresets())
        let usual = try #require(BambuStudioProcess.read()?.layerHeight)
        let own = abs(usual - 0.12) < 0.01 ? 0.16 : 0.12
        try ThreeMF.write([(name: "Box", body: try block(), color: nil, faceColors: [:])], to: url, choices: PrintChoices(layerHeight: own))
        let out = try await BambuStudioSlicer.slice(stl: url, presets: picked)
        defer { try? FileManager.default.removeItem(at: out.folder) }
        let t = try GCodeToolpaths(contentsOf: out.gcode)
        var tally: [Float: Int] = [:]
        for h in t.heights { tally[h, default: 0] += 1 }
        #expect(abs(Double(tally.max { $0.value < $1.value }?.key ?? 0) - own) < 0.005)
    }

    @Test func crcMatchesTheStandardCheckValue() {
        #expect(ZipWriter.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test func aBlockBecomesEightSharedVerticesAndTwelveTriangles() throws {
        let mesh = try block().tessellate(linearDeflection: 0.02)
        let welded = ThreeMF.welded(mesh)
        #expect(welded.vertices.count == 8, "\(welded.vertices.count)")
        #expect(welded.triangles.count == 12, "\(welded.triangles.count)")
    }

    @Test func theFileIsAValidZipWithUnitsNamesAndColours() throws {
        let body = try block()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("threemf-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        try ThreeMF.write([(name: "Base & <lid>", body: body, color: BodyColor(hex: "#FF8000"), faceColors: [:])], to: url)

        func unzip(_ args: [String]) throws -> (Int32, String) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            p.arguments = args
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            try p.run()
            let out = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: out, as: UTF8.self))
        }
        let test = try unzip(["-t", url.path])
        #expect(test.0 == 0, "\(test.1)")
        let model = try unzip(["-p", url.path, "3D/3dmodel.model"]).1
        #expect(model.contains("unit=\"millimeter\""))
        #expect(model.contains("name=\"Base &amp; &lt;lid&gt;\""))
        #expect(model.contains("<m:color color=\"#FF8000FF\"/>") && model.contains("xmlns:m="))
        #expect(model.contains("pid=\"1\" pindex=\"0\""), "the object points at its colour")
        #expect(model.components(separatedBy: "<triangle ").count - 1 == 12)
        #expect(model.contains("<item objectid=\"2\"/>"))
    }

    @Test func aFaceWithAColourOfItsOwnIsColouredTriangleByTriangle() throws {
        let mesh = try block().tessellate(linearDeflection: 0.02)
        let face = try #require(mesh.faceNames.first)
        let faceTriangles = mesh.triangleFace.filter { $0 == 0 }.count
        let xml = ThreeMF.modelXML([ThreeMF.Object(name: "Block", mesh: mesh, color: BodyColor(hex: "#FF8000"),
                                                   faceColors: [face: BodyColor(hex: "#0000FF")!])])
        #expect(xml.contains("<m:color color=\"#FF8000FF\"/>") && xml.contains("<m:color color=\"#0000FFFF\"/>"))
        #expect(xml.components(separatedBy: " p1=\"1\"").count - 1 == faceTriangles, "only the triangles of that face")
        #expect(xml.components(separatedBy: "<triangle ").count - 1 == 12)
        // A body without a colour but with a coloured face: the colour group is there, other triangles stay plain.
        let plain = ThreeMF.modelXML([ThreeMF.Object(name: "Block", mesh: mesh, faceColors: [face: BodyColor(hex: "#0000FF")!])])
        #expect(plain.contains("<m:color color=\"#0000FFFF\"/>") && !plain.contains("pindex"))
        #expect(plain.components(separatedBy: " p1=\"0\"").count - 1 == faceTriangles)
    }

    @Test func nothingToWriteIsAnError() {
        #expect(throws: KernelError.self) { try ThreeMF.data([]) }
    }
}

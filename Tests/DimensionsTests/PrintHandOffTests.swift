// What goes along to Bambu Studio and what comes back: brim, seam and a solid spot in the file, printing time and supports from the slice.
// The last ones slice with the real Bambu Studio, where it is installed.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADStress
import Foundation
import Testing
import simd
@testable import CADKernel
@testable import Dimensions

@MainActor @Suite struct PrintHandOffTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func block(_ w: Double, _ l: Double, _ h: Double, choices: PrintChoices = PrintChoices()) async throws -> DocumentModel {
        var d = CADDocument(features: [Feature(id: "a", name: "Block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "\(w) mm", length: "\(l) mm", height: "\(h) mm")))])
        d.printChoices = choices
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    @Test func brimSeamAndSpotsAreKeptWithThePart() throws {
        var doc = CADDocument()
        doc.printChoices = PrintChoices(brim: .outside, seam: .back, solidSpots: [SolidSpot(body: "a", at: SIMD3(1, 2, 3), radius: 8, walls: 4)])
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(doc))
        #expect(back.printChoices == doc.printChoices)
        #expect(doc.printChoices.slicerSettings.map { "\($0.key)=\($0.value)" } == ["brim_type=outer_only", "seam_position=back"])
        #expect(BambuStudioProcess.effective(nil, PrintChoices(brim: .outside)) == nil, "a brim says nothing about the walls")
        // A file from before has none of them.
        #expect(try JSONDecoder().decode(PrintChoices.self, from: Data(#"{"walls":3}"#.utf8)) == PrintChoices(walls: 3))
    }

    @Test func aSolidSpotIsAClosedBallInTheFile() throws {
        let ball = ThreeMF.ball(at: SIMD3(5, 0, 0), radius: 10)
        var volume = 0.0, edges: [SIMD2<Int>: Int] = [:]
        for t in ball.triangles {
            let p = [t.0, t.1, t.2].map { SIMD3<Double>(ball.vertices[$0]) }
            volume += simd_dot(p[0], simd_cross(p[1], p[2])) / 6
            for (a, b) in [(t.0, t.1), (t.1, t.2), (t.2, t.0)] { edges[SIMD2(a, b), default: 0] += 1 }
        }
        #expect(volume > 0.93 * 4 / 3 * .pi * 1000 && volume < 4 / 3 * .pi * 1000, "its faces look outwards: \(volume)")
        #expect(edges.allSatisfy { $0.value == 1 && edges[SIMD2($0.key.y, $0.key.x)] == 1 }, "no hole in it")
    }

    /// The spot goes where the body goes: turned over and moved onto the bed.
    @Test func theSpotFollowsTheBodyOntoTheBed() async throws {
        let model = try await block(20, 20, 60, choices: PrintChoices(solidSpots: [SolidSpot(body: "a", at: SIMD3(10, 0, 5), radius: 8, walls: 4)]))
        model.mutate("Side") { $0.printDown["a"] = "a.right" }
        let scene = try #require(model.printScene)
        let spot = try #require(model.solidSpots(of: scene.ids, poses: scene.plates.bodies.map(\.pose)).first?.first)
        #expect(abs(spot.z) < 1e-6, "the right side is on the bed now: \(spot)")
        #expect(spot.radius == 8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("spot-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(model.write(model.printBodies, format: .threeMF, to: url, layOut: true))
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        #expect(text.contains("modifier_part") && text.contains("<component objectid=\"2\"/>") && text.contains("<item objectid=\"4\"/>"))
        model.removeSolidSpot(try #require(model.solidSpots.first))
        #expect(model.document.printChoices.isEmpty)
    }

    @Test func theEstimateIsAskedOncePerQuestion() async throws {
        let model = try await block(20, 20, 10)
        actor Count { var n = 0; func up() { n += 1 } }
        let count = Count()
        model.printEstimator.pause = .zero
        model.printEstimator.presets = { nil }
        model.printEstimator.slicer = { file, _, _ in
            await count.up()
            #expect(FileManager.default.fileExists(atPath: file.path))
            return PrintEstimate(seconds: 7500, preparing: 420, grams: 20, supportGrams: 3)
        }
        await model.estimatePrint()
        await model.estimatePrint()
        #expect(await count.n == 1)
        #expect(model.printEstimator.status == .ready(PrintEstimate(seconds: 7500, preparing: 420, grams: 20, supportGrams: 3)))
        model.setPrintChoice("Walls") { $0.walls = 5 }
        await model.estimatePrint()
        #expect(await count.n == 2)
        model.printEstimator.slicer = { _, _, _ in throw BambuStudioSlicerError.noPickedPresets }
        model.setPrintChoice("Walls") { $0.walls = 6 }
        await model.estimatePrint()
        guard case .failed(let why) = model.printEstimator.status else { Issue.record("no reason"); return }
        #expect(why.contains("Bambu Studio"))
    }

    @Test func timesReadLikeAClock() {
        #expect(PrintEstimate.timeText(20) == "1 min" && PrintEstimate.timeText(1219) == "20 min")
        #expect(PrintEstimate.timeText(7200) == "2 h" && PrintEstimate.timeText(7500) == "2 h 5 min")
        #expect(PrintEstimate.timeText(40_000) == "11 h 5 min")
        #expect(FilamentRows.supportText(PrintEstimate(seconds: 1, grams: 20, supportGrams: 3)) == "3.0 g (15 %)")
        #expect(FilamentRows.supportText(PrintEstimate(seconds: 1, grams: 20)) == "None")
    }

    /// The layer to wait before is the first that covers the nut.
    @Test func thePauseIsBeforeTheLayerThatCoversTheNut() {
        #expect(abs(PrintPause.layer(over: 15, first: 0.2, layer: 0.2) - 15.2) < 1e-6)
        #expect(abs(PrintPause.layer(over: 15, first: 0.28, layer: 0.2) - 15.28) < 1e-6, "the layer up to 15.08 is still cut out below the roof")
        #expect(abs(PrintPause.layer(over: 1, first: 0.2, layer: 0.2, ranges: [LayerRange(body: "a", from: 0.6, to: 5, layer: 0.1)]) - 1.1) < 1e-6)
    }

    /// OrcaSlicer keeps the picked process and filaments apart from the printer, and a checksum after it all.
    @Test func orcaSlicersPicksAreRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orca-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(SlicerApp.orca.selectedPresets(in: folder) == nil)
        try Data("""
        {"presets": {"machine": "Mini"}, "orca_presets": [{"machine": "Other", "process": "X", "filament": "Y"},
         {"machine": "Mini", "process": "0.20mm", "filament": "PLA", "filament_01": "PETG"}]}
        # MD5 checksum 0123
        """.utf8).write(to: folder.appendingPathComponent("OrcaSlicer.conf"))
        #expect(SlicerApp.orca.selectedPresets(in: folder) == .init(machine: "Mini", process: "0.20mm", filaments: ["PLA", "PETG"]))
    }

    /// A block with an M3 nut buried under 5 mm of plastic.
    private func nutBlock() async throws -> DocumentModel {
        let model = try await block(30, 30, 20)
        let body = try #require(model.result?.body("a")), frame = try body.faceFrame("a.bottom"), off = -frame.origin
        model.mutate("Hole") {
            $0.addFeature(Feature(id: "h", name: "Hole", .hole(HoleFeature(face: FaceRef(body: "a", face: "a.bottom"), u: "\(simd_dot(off, frame.xAxis)) mm",
                                                                         v: "\(simd_dot(off, frame.yAxis)) mm", diameter: "3.4 mm", depth: nil))))
        }
        try await settle(model)
        let wall = try #require(model.result?.body("a")).faceNames.first { (try? model.result?.body("a")?.faceCylinder($0)) != nil }
        #expect(model.addPrintShape(.nutPocket, on: FaceRef(body: "a", face: try #require(wall))))
        try await settle(model)
        return model
    }

    /// The real Bambu Studio makes the project, and stops where it should when that is sliced. In two colours, too.
    @Test(.enabled(if: installed), arguments: [[], ["#F5A623"], ["#F5A623", "#2060C0"]]) func thePauseForTheNutGoesAlong(_ colors: [String]) async throws {
        let model = try await nutBlock()
        model.mutate("Settings") {
            $0.printChoices.walls = 5
            $0.bodyColors["a"] = colors.first.flatMap { BodyColor(hex: $0) }
            if colors.count > 1 { $0.printChoices.colorChanges = [ColorChange(body: "a", height: 18, color: BodyColor(hex: colors[1])!)] }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nut-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        try #require(model.write(model.printBodies, format: .threeMF, to: url, layOut: true))
        try await model.addNutPauses(to: url)
        let zip = try ZipReader(Data(contentsOf: url))
        func text(_ name: String) throws -> String { String(decoding: try zip.content(name), as: UTF8.self) }
        let pauses = try text("Metadata/custom_gcode_per_layer.xml")
        let top = try #require(pauses.firstMatch(of: /top_z="([0-9.]+)" type="1"/).flatMap { Double($0.1) })
        #expect(top > 15 && top < 15.4, "\(pauses)")
        #expect(try text("3D/3dmodel.model").contains("BambuStudio-"), "its own project")
        #expect(try text("Metadata/model_settings.config").contains("key=\"wall_loops\" value=\"5\""), "the part's own settings are still there")
        let settings = try #require(JSONSerialization.jsonObject(with: try zip.content("Metadata/project_settings.config")) as? [String: Any])
        #expect(settings["printer_settings_id"] as? String == BambuStudioSlicer.selectedPresets()?.machine)
        if !colors.isEmpty { #expect((settings["filament_colour"] as? [String])?.map { $0.prefix(7).uppercased() } == colors.map { $0.uppercased() }) }
    }

    /// The pause is where the pocket's roof is, over the bed.
    @Test func aBuriedNutSaysWhereToPause() async throws {
        let model = try await block(30, 30, 20)
        let body = try #require(model.result?.body("a")), frame = try body.faceFrame("a.bottom"), off = -frame.origin
        model.mutate("Hole") {
            $0.addFeature(Feature(id: "h", name: "Hole", .hole(HoleFeature(face: FaceRef(body: "a", face: "a.bottom"), u: "\(simd_dot(off, frame.xAxis)) mm",
                                                                         v: "\(simd_dot(off, frame.yAxis)) mm", diameter: "3.4 mm", depth: nil))))
        }
        try await settle(model)
        let wall = try #require(model.result?.body("a")).faceNames.first { (try? model.result?.body("a")?.faceCylinder($0)) != nil }
        #expect(model.addPrintShape(.nutPocket, on: FaceRef(body: "a", face: try #require(wall))))
        try await settle(model)
        let pause = try #require(model.nutPausesOnBed.first)
        #expect(pause.screw == "M3" && abs(pause.height - 15) < 1e-6, "5 mm of plastic over it: \(pause)")
        let turned = model.hasTurnedNutPocket
        let made = Regenerator.nutPauses(in: model.document, try #require(model.result))
        #expect(!turned, "\(made) \(String(describing: model.printScene?.pose(of: "a")))")
        model.mutate("Side") { $0.printDown["a"] = "a.right" }
        #expect(model.hasTurnedNutPocket)
    }

    // MARK: with the real Bambu Studio

    nonisolated static let installed = FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app")

    @Test(.enabled(if: installed)) func bambuStudioSaysTheTimeAndTheSupports() async throws {
        // A T: its arms hang in the air.
        var d = CADDocument(features: [
            Feature(id: "a", name: "Foot", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "20 mm", height: "20 mm"))),
            Feature(id: "t", name: "Top", .primitive(PrimitiveFeature(kind: .box, plane: .face(FaceRef(body: "a", face: "a.top")), u: "5 mm", v: "10 mm", width: "40 mm", length: "20 mm", height: "4 mm", operation: .join))),
        ])
        d.printDown = ["a": "a.bottom"]
        d.printChoices = PrintChoices(supports: true)
        let model = DocumentModel(document: d)
        try await settle(model)
        try #require(model.result?.errors.isEmpty == true && model.bodies.count == 1, "\(model.result?.errors ?? [:])")
        model.printEstimator.pause = .zero
        await model.estimatePrint()
        guard case .ready(let e) = model.printEstimator.status else { Issue.record("\(model.printEstimator.status)"); return }
        #expect(e.seconds > 300 && e.seconds < 7200 && e.preparing > 0 && e.preparing < e.seconds, "\(e)")
        #expect(e.supportGrams > 0.05 && e.supportGrams < 0.6 * e.grams, "\(e)")
        #expect(model.printEstimator.settingsWords?.isEmpty == false)
        model.setPrintChoice("Supports") { $0.supports = false }
        await model.estimatePrint()
        guard case .ready(let bare) = model.printEstimator.status else { Issue.record("\(model.printEstimator.status)"); return }
        #expect(bare.supportGrams == 0 && bare.grams < e.grams, "\(bare)")
    }

    @Test(.enabled(if: installed)) func bambuStudioPrintsTheSpotSolidAndTheSeamAtTheBack() async throws {
        func slice(_ choices: PrintChoices) async throws -> GCodeToolpaths {
            let model = try await block(40, 40, 16, choices: choices)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("hand-off-\(UUID().uuidString).3mf")
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(model.write(model.printBodies, format: .threeMF, to: url, layOut: true))
            let out = try await BambuStudioSlicer.slice(stl: url)
            defer { try? FileManager.default.removeItem(at: out.folder) }
            return try GCodeToolpaths(contentsOf: out.gcode)
        }
        async let plain = slice(PrintChoices(brim: PrintChoices.Brim.none, seam: .nearest))
        async let chosen = slice(PrintChoices(brim: .outside, seam: .back, solidSpots: [SolidSpot(body: "a", at: SIMD3(0, 0, 8), radius: 6, walls: 4)]))
        let (a, b) = try await (plain, chosen)
        func solidNearTheMiddle(_ t: GCodeToolpaths) -> Double {
            let xs = (0..<t.count).filter { t.features[$0] == .outerWall && t.layers[$0] == 40 }.flatMap { [t[$0].start, t[$0].end] }
            let lo = xs.reduce(SIMD3<Float>(repeating: .infinity)) { simd_min($0, $1) }, hi = xs.reduce(SIMD3<Float>(repeating: -.infinity)) { simd_max($0, $1) }
            let middle = (lo + hi) / 2
            return (0..<t.count).filter { t.layers[$0] == 40 }.map { t[$0] }.filter { simd_distance(($0.start + $0.end) / 2, middle) < 5 }
                .reduce(0) { $0 + Double(simd_distance($1.start, $1.end) * $1.width) }
        }
        // Full of plastic: the circle looked at is 78 mm².
        #expect(solidNearTheMiddle(b) > 75 && solidNearTheMiddle(a) < 55,"\(solidNearTheMiddle(a)) to \(solidNearTheMiddle(b)) mm² of plastic")
        // The outline's start in a layer higher up: at the back, so at the largest y.
        // (The solid spot has walls of its own, inside the part.)
        let walls = (0..<b.count).filter { b.features[$0] == .outerWall }.map { b[$0].start.y }, middle = ((walls.min() ?? 0) + (walls.max() ?? 0)) / 2
        let seams = b.seams().filter { $0.layer > 20 && $0.layer < 60 && max(abs($0.point.x - middle), abs($0.point.y - middle)) > 15 }
        #expect(!seams.isEmpty)
        #expect(seams.allSatisfy { $0.point.y > (walls.max() ?? 0) - 2 }, "\(seams.prefix(3)) of \(walls.max() ?? 0)")
    }
}

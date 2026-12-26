// Colours, painted faces and layer heights in one place of a body, as they go to Bambu Studio.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
import simd
@testable import CADKernel

@Suite struct PrintRegionTests {
    static let installed = FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app")
    private let red = BodyColor(hex: "#FF0000")!, blue = BodyColor(hex: "#0000FF")!

    private func box(_ w: Double = 20, _ l: Double = 20, _ h: Double = 6) throws -> Mesh {
        let d = CADDocument(features: [Feature(id: "a", name: "A", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "\(w) mm", length: "\(l) mm", height: "\(h) mm")))])
        return try #require(Regenerator.regenerate(d).body("a")).tessellate(linearDeflection: 0.05)
    }

    @Test func aColourGoesOnTheFilamentChosenForIt() {
        #expect(ThreeMF.slots([red, blue, red], [:]) == [red, blue])
        #expect(ThreeMF.slots([red, blue], [red.hex: 3]) == [blue, nil, red])
        #expect(ThreeMF.slots([red, blue], [red.hex: 2, blue.hex: 2]) == [blue, red], "two can't share one")
        #expect(ThreeMF.paintMark(1) == "4" && ThreeMF.paintMark(2) == "8" && ThreeMF.paintMark(3) == "0C" && ThreeMF.paintMark(4) == "1C")
    }

    @Test func swapsAreCountedLayerByLayer() {
        // One change on the way up.
        #expect(ColorCost(spans: [(0, 0, 3), (1, 3, 6)], layer: 0.2).changes == 1)
        // Two colours side by side in all 30 layers: one change in each.
        #expect(ColorCost(spans: [(0, 0, 6), (1, 0, 6)], layer: 0.2).changes == 30)
        #expect(ColorCost(spans: [(0, 0, 6)], layer: 0.2).changes == 0)
        #expect(ColorCost(spans: [], layer: 0.2) == ColorCost())
    }

    @Test func aLayerRangeCutsIntoTheOthers() {
        var c = PrintChoices()
        c.add(LayerRange(body: "a", from: 0, to: 10, layer: 0.2))
        c.add(LayerRange(body: "a", from: 4, to: 6, layer: 0.08))
        #expect(c.layerRanges(of: "a").map { [$0.from, $0.to, $0.layer] } == [[0, 4, 0.2], [4, 6, 0.08], [6, 10, 0.2]])
    }

    @Test func anInlayIsAPartOfTheBodyItLiesIn() throws {
        let mesh = try box()
        var c = PrintChoices()
        c.inlays = ["t": "a"]
        let objects = ThreeMF.withInlays([.init(name: "A", mesh: mesh, color: red), .init(name: "Text", mesh: mesh, color: blue)], ids: ["a", "t"], c)
        #expect(objects.count == 1 && objects[0].inlays.map(\.name) == ["Text"])
        let xml = ThreeMF.settingsXML(objects, c)
        #expect(xml.components(separatedBy: "normal_part").count == 3 && xml.contains("key=\"extruder\" value=\"2\""), "\(xml)")
    }

    // MARK: with the real Bambu Studio

    /// Slices with as many of the picked filament as there are colours and gives the G-code.
    private func slice(_ object: ThreeMF.Object, _ choices: PrintChoices = PrintChoices(), filaments: Int = 1) async throws -> String {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("regions-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        try ThreeMF.write([object], to: url, choices: choices)
        var presets = try #require(BambuStudioSlicer.selectedPresets())
        if choices.vase == true { presets.choices = choices }  // as the estimate does
        presets.filaments = Array(repeating: presets.filaments[0], count: filaments)
        if filaments > 1 { presets.colors = [red.hex, blue.hex] }
        let out = try await BambuStudioSlicer.slice(stl: url, presets: presets)
        defer { try? FileManager.default.removeItem(at: out.folder) }
        if filaments > 1, let keep = ProcessInfo.processInfo.environment["SLICE_KEEP"] {
            try? FileManager.default.copyItem(at: out.folder, to: URL(fileURLWithPath: keep).appendingPathComponent(UUID().uuidString))
        }
        return String(decoding: try Data(contentsOf: out.gcode), as: UTF8.self)
    }

    /// The heights of the layers, and which of them another filament is loaded in.
    private func read(_ gcode: String) -> (layers: [Double], loads: [(z: Double, filament: Int)]) {
        var layers: [Double] = [], loads: [(z: Double, filament: Int)] = []
        for line in gcode.split(separator: "\n") {
            if line.hasPrefix("; Z_HEIGHT: "), let z = Double(line.dropFirst(12)) { layers.append(z) }
            if line.first == "T", let n = Int(line.dropFirst()), n < 16, !layers.isEmpty { loads.append((layers.last!, n)) }
        }
        return (layers, loads)
    }

    @Test(.enabled(if: installed)) func bambuStudioChangesTheColourAtTheHeight() async throws {
        let r = ThreeMF.Regions(colorChanges: [ColorChange(body: "a", height: 3, color: blue)])
        let out = read(try await slice(.init(name: "A", mesh: try box(), color: red, regions: r), filaments: 2))
        #expect(out.loads.count == 1 && out.loads.first?.filament == 1 && abs((out.loads.first?.z ?? 0) - 3.2) < 0.21, "\(out.loads)")
    }

    @Test(.enabled(if: installed)) func bambuStudioPrintsAFaceInItsColour() async throws {
        let out = read(try await slice(.init(name: "A", mesh: try box(), color: red, faceColors: ["a.top": blue]), filaments: 2))
        #expect(out.loads.contains { $0.filament == 1 } && out.loads.allSatisfy { $0.z > 4 }, "\(out.loads)")
    }

    @Test(.enabled(if: installed)) func bambuStudioTakesTheLayerHeightsAndTheIroning() async throws {
        let r = ThreeMF.Regions(layerRanges: [LayerRange(body: "a", from: 2, to: 4, layer: 0.12)], paint: ["a.top": FacePaint(body: "a", face: "a.top", ironed: true)])
        let gcode = try await slice(.init(name: "A", mesh: try box(), regions: r), PrintChoices(layerHeight: 0.2))
        let steps = zip(read(gcode).layers, read(gcode).layers.dropFirst()).map { ($0, $1 - $0) }
        #expect(steps.filter { $0.0 > 2.3 && $0.0 < 3.7 }.allSatisfy { abs($0.1 - 0.12) < 0.011 }, "\(steps)")
        #expect(steps.filter { $0.0 < 1.7 }.allSatisfy { abs($0.1 - 0.2) < 0.011 }, "\(steps)")
        #expect(gcode.contains("; FEATURE: Ironing"))
    }

    @Test(.enabled(if: installed)) func bambuStudioKeepsSupportsOffAPaintedFaceAndRoughensAnother() async throws {
        // A table: its top hangs over all round.
        let d = CADDocument(features: [
            Feature(id: "a", name: "A", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "8 mm", length: "8 mm", height: "8 mm"))),
            Feature(id: "t", name: "T", .primitive(PrimitiveFeature(kind: .box, plane: .face(FaceRef(body: "a", face: "a.top")), width: "30 mm", length: "30 mm", height: "2 mm", operation: .join))),
        ])
        let result = Regenerator.regenerate(d)
        let mesh = try #require(result.body("a")).tessellate(linearDeflection: 0.05)
        var under: [String: FacePaint] = [:]
        for name in mesh.faceNames { under[name] = FacePaint(body: "a", face: name, support: .never) }
        let choices = PrintChoices(supports: true)
        async let usual = slice(.init(name: "A", mesh: mesh), choices)
        async let blocked = slice(.init(name: "A", mesh: mesh, regions: .init(paint: under)), choices)
        async let fuzzy = slice(.init(name: "A", mesh: mesh, regions: .init(paint: under.mapValues { FacePaint(body: "a", face: $0.face, fuzzy: true, support: .never) })), choices)
        let (a, b, c) = try await (usual, blocked, fuzzy)
        #expect(a.contains("; FEATURE: Support") && !b.contains("; FEATURE: Support"))
        #expect(c.utf8.count > b.utf8.count * 5 / 4, "a rough wall is many short moves: \(b.utf8.count) to \(c.utf8.count)")
    }

    @Test(.enabled(if: installed)) func bambuStudioLeavesAFaceOpen() async throws {
        let d = CADDocument(features: [Feature(id: "a", name: "A", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: "4 mm")))])
        let body = try #require(Regenerator.regenerate(d).body("a")), room = try #require(ThreeMF.openRoom(behind: "a.top", of: body))
        let b = try #require(ThreeMF.box(of: room) { _ in true })
        #expect(simd_length(b.max - b.min - SIMD3(36, 36, 5)) < 1e-3, "2 mm solid all round, and right through")
        let mesh = try body.tessellate(linearDeflection: 0.05)
        var regions = ThreeMF.Regions(paint: ["a.top": FacePaint(body: "a", face: "a.top", open: true)])
        regions.open = [room]
        async let usual = slice(.init(name: "A", mesh: mesh))
        async let open = slice(.init(name: "A", mesh: mesh, regions: regions))
        func grams(_ s: String) -> Double {
            s.split(separator: "\n").first { $0.hasPrefix("; total filament weight [g] :") }.flatMap { Double($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        }
        let (a, o) = try await (grams(usual), grams(open))
        #expect(a > 0 && o > 0 && o < 0.6 * a, "\(a) g to \(o) g")
    }

    @Test(.enabled(if: installed)) func bambuStudioPrintsAVase() async throws {
        let plain = try await slice(.init(name: "A", mesh: try box(30, 30, 20)))
        let vase = try await slice(.init(name: "A", mesh: try box(30, 30, 20)), PrintChoices(vase: true))
        /// What is printed in the layers over 5 mm: the bottom is solid in both.
        func features(_ gcode: String) -> Set<Substring> {
            var z = 0.0, now: Substring = "", out: Set<Substring> = []
            for line in gcode.split(separator: "\n") {
                if line.hasPrefix("; Z_HEIGHT: ") { z = Double(line.dropFirst(12)) ?? z }
                if line.hasPrefix("; FEATURE: ") { now = line.dropFirst(11) }  // a vase names its wall once, for all layers
                if z > 5, line.hasPrefix("G1 "), line.contains(" E") { out.insert(now) }
            }
            return out
        }
        #expect(features(plain).isSuperset(of: ["Top surface", "Sparse infill", "Inner wall"]))
        #expect(features(vase).contains("Outer wall") && features(vase).isDisjoint(with: ["Top surface", "Sparse infill", "Inner wall"]), "\(features(vase))")
        #expect(vase.contains("spiral_mode = 1"), "the winding itself")
    }
}

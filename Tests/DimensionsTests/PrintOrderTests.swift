// What goes to a print service: the order's words say all that the file is printed with, and the 3MF has the colours Print shows.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct PrintOrderTests {
    private let white = BodyColor(hex: "#FFFFFF")!, blue = BodyColor(hex: "#0000FF")!, red = BodyColor(hex: "#FF0000")!

    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func box(_ id: String, _ w: Double, _ h: Double, u: Double = 0) -> Feature {
        Feature(id: id, name: id.uppercased(), .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(u) mm", width: "\(w) mm", length: "\(w) mm", height: "\(h) mm")))
    }

    /// In Print, with nothing read from the Bambu Studio on this Mac.
    private func open(_ features: [Feature], _ change: (inout CADDocument) -> Void = { _ in }) async throws -> DocumentModel {
        var d = CADDocument(features: features)
        change(&d)
        let model = DocumentModel(document: d)
        model.printSettings = { nil }
        try await settle(model)
        try #require(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        model.setWorkspace(.print)
        return model
    }

    // MARK: how many

    /// The file holds the copies already. "Quantity: 3" of it was nine.
    @Test func threeCopiesAreNotOrderedThreeTimes() async throws {
        let model = try await open([box("a", 40, 10)])
        model.setPrintCount(3, of: "a")
        let sliced = PrintEstimator.Status.ready(PrintEstimate(seconds: 60, grams: 30))
        let once = try #require(model.orderSummary(estimate: sliced))
        #expect(once.text.contains("Pieces in the file: 3") && once.text.contains("Quantity: 1 "), "\(once.text)")
        #expect(once.weight == "about 30 g", "the slice is of all three")
        let twice = try #require(model.orderSummary(quantity: 2, estimate: sliced))
        #expect(twice.text.contains("Pieces in the file: 3") && twice.text.contains("Quantity: 2 ") && twice.text.contains("6 pieces in all"), "\(twice.text)")
        #expect(twice.weight.hasPrefix("about 60 g"), "\(twice.weight)")
    }

    @Test func onePieceSaysSoToo() async throws {
        let order = try #require(try await open([box("a", 40, 10)]).orderSummary())
        #expect(order.text.contains("Pieces in the file: 1\n") && order.text.contains("Quantity: 1 "), "\(order.text)")
    }

    // MARK: what it is printed with

    @Test func whatIsNotChosenIsNotSaid() async throws {
        let text = try #require(try await open([box("a", 40, 10)]).orderSummary()).text
        for word in ["Supports", "Brim", "Seam", "Ironing", "vase", "Solid", "Colour change", "Pause", "3MF"] { #expect(!text.contains(word), "\(word): \(text)") }
        #expect(text.contains("Way up: as it lies in the file"), "\(text)")
        #expect(text.contains("not chosen"), "PLA is only a guess: \(text)")
        // What Bambu Studio does anyway needs no words either.
        let plain = try await open([box("a", 40, 10)]) { $0.printChoices = PrintChoices(brim: .auto, seam: .aligned); $0.printChoices.ironing = false }
        let same = try #require(plain.orderSummary()).text
        #expect(same == text, "\(same)")
    }

    @Test func everythingChosenIsSaid() async throws {
        let model = try await open([box("a", 40, 10)]) { d in
            var c = PrintChoices(supports: true, brim: .outside, seam: .back, solidSpots: [SolidSpot(body: "a", at: SIMD3(0, 0, 5), radius: 4, walls: 6)])
            c.ironing = true
            c.colorChanges = [ColorChange(body: "a", height: 6, color: BodyColor(hex: "#FF0000")!), ColorChange(body: "a", height: 50, color: BodyColor(hex: "#00FF00")!)]
            c.layerRanges = [LayerRange(body: "a", from: 5, to: 40, layer: 0.12)]
            c.facePaint = [FacePaint(body: "a", face: "a.right", fuzzy: true), FacePaint(body: "a", face: "a.left", fuzzy: true, support: .never),
                           FacePaint(body: "a", face: "a.top", ironed: true, open: true), FacePaint(body: "a", face: "a.front", support: .always),
                           FacePaint(body: "a", face: "gone", support: .never)]
            d.printChoices = c
            d.bodyColors["a"] = BodyColor(hex: "#FFFFFF")!
        }
        let text = try #require(model.orderSummary()).text, lines = text.components(separatedBy: "\n")
        for line in ["Supports: on", "Brim: round the outside", "Seam: at the back", "Ironing: every flat top", "Solid spot: 8 mm wide, 5 mm up, with 6 walls",
                     "Other layers: 0.12 mm from 5 to 10 mm up", "Colour change: #FF0000 from 6 mm up", "Rough (fuzzy skin): 2 faces", "Ironed: 1 face",
                     "Open gyroid infill, no solid skin: 1 face", "No supports on: 1 face", "Always supported: 1 face"] {
            #expect(lines.contains(line), "\(line) is missing in\n\(text)")
        }
        #expect(!text.contains("#00FF00"), "over the top of the part, it changes nothing")
        #expect(text.contains("only in a 3MF file"), "an STL knows nothing of them: \(text)")
        // Off is a choice as well: a service puts supports where it thinks best.
        model.mutate("Supports") { $0.printChoices.supports = false }
        #expect(model.orderSummary()?.text.contains("Supports: none") == true)
    }

    @Test func ofSeveralBodiesEachIsNamed() async throws {
        let model = try await open([box("a", 40, 10), box("b", 20, 30, u: 100)]) {
            $0.printChoices.layerRanges = [LayerRange(body: "b", from: 10, to: 20, layer: 0.08)]
        }
        let text = try #require(model.orderSummary()).text
        #expect(text.contains("Other layers: 0.08 mm from 10 to 20 mm up, in \(model.bodyName("b"))"), "\(text)")
        #expect(text.contains("Pieces in the file: 2") && text.contains(": 40 × 40 × 10 mm"), "\(text)")
    }

    /// Leaning a part turns supports and a brim on along with it.
    @Test func whatLeaningTurnedOnIsSaid() async throws {
        let model = try await open([box("a", 40, 10)])
        model.putDown(PrintLean.text(SIMD3(1, 0, -1)), of: "a")
        let text = try #require(model.orderSummary()).text
        #expect(text.contains("Supports: on, switched on automatically because it prints leaning on an edge"), "\(text)")
        #expect(text.contains("Brim: round the outside, switched on automatically because it prints leaning on an edge"), "\(text)")
    }

    @Test func aVaseIsCalledOne() async throws {
        let model = try await open([box("a", 40, 60)]) { $0.printChoices = PrintChoices(walls: 4, supports: true, vase: true) }
        let text = try #require(model.orderSummary()).text
        #expect(text.contains("spiral vase") && !text.contains("infill, ") && !text.contains("1 wall,") && !text.contains("Supports"), "\(text)")
        #expect(text.contains("Turn on Spiral vase in the slicer"), "the file can't bring it: \(text)")
    }

    @Test func aNutPauseIsSaid() async throws {
        let model = try await open([box("a", 30, 20)])
        let body = try #require(model.result?.body("a")), frame = try body.faceFrame("a.bottom"), off = -frame.origin
        model.mutate("Hole") {
            $0.addFeature(Feature(id: "h", name: "Hole", .hole(HoleFeature(face: FaceRef(body: "a", face: "a.bottom"), u: "\(simd_dot(off, frame.xAxis)) mm",
                                                                         v: "\(simd_dot(off, frame.yAxis)) mm", diameter: "3.4 mm", depth: nil))))
        }
        try await settle(model)
        let wall = try #require(model.result?.body("a")).faceNames.first { (try? model.result?.body("a")?.faceCylinder($0)) != nil }
        #expect(model.addPrintShape(.nutPocket, on: FaceRef(body: "a", face: try #require(wall))))
        try await settle(model)
        let text = try #require(model.orderSummary()).text
        #expect(text.contains("Pause: at 15 mm, to put in an M3 nut. The pause is not in the exported file"), "\(text)")
    }

    // MARK: the colours in the file

    /// The colours of the filaments in a 3MF file, and the filament each object is on.
    private func filaments(_ model: DocumentModel, _ bodies: [BodyResult]? = nil) throws -> (colors: [String], of: [String: Int]) {
        let url = FileManager.default.temporaryDirectory.appending(path: "order-\(UUID().uuidString).3mf")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(model.write(bodies ?? model.printBodies, format: .threeMF, to: url, layOut: true))
        return Self.filaments(in: String(decoding: try Data(contentsOf: url), as: UTF8.self))
    }

    private static func filaments(in text: String) -> (colors: [String], of: [String: Int]) {
        let colors = text.matches(of: #/<m:color color="(#[0-9A-F]{6})FF"/#).map { String($0.1) }
        let found = text.matches(of: #/<metadata key="name" value="([^"]*)"/>\n<metadata key="extruder" value="([0-9]+)"/#)
        return (colors, Dictionary(found.map { (String($0.1), Int($0.2)!) }, uniquingKeysWith: { a, _ in a }))
    }

    /// The second piece of a cut body looked blue in Print and had no colour in the file, so it was printed in the white of the other body.
    @Test func aPieceOfACutBodyKeepsItsColour() async throws {
        let cut = Feature(id: "s", name: "Cut", .split(SplitFeature(bodies: ["b"], tool: .plane(.yz))))
        let model = try await open([box("a", 20, 10, u: 100), box("b", 40, 10), cut]) { [white, blue] in $0.bodyColors = ["a": white, "b": blue] }
        try #require(model.printBodies.count == 3)
        #expect(model.printSlots == [white, blue])
        let file = try filaments(model)
        #expect(file.colors == ["#FFFFFF", "#0000FF"])
        #expect(model.printBodies.map { file.of[$0.name] } == [1, 2, 2], "\(file.of)")
        // The same from an assistant's export.
        let service = AIServiceTests.Rig(), (id, other) = await service.open(model.document)
        try await settle(other)
        let folder = FileManager.default.temporaryDirectory.appending(path: "order-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let asked = try await service.service.exportFile(documentID: id, bodyIDs: nil, format: "3mf", fileName: nil, folder: folder)
        let same = Self.filaments(in: String(decoding: try Data(contentsOf: URL(fileURLWithPath: asked.path)), as: UTF8.self))
        #expect(other.printBodies.map { same.of[$0.name] } == [1, 2, 2], "\(same.of)")
    }

    /// An inlay's colour was counted with the body it lies in, before that of the body between them.
    @Test func anInlayIsOnTheFilamentPrintSays() async throws {
        let model = try await open([box("a", 40, 10), box("b", 20, 10, u: 100)]) { [white, red] in $0.bodyColors = ["a": white, "b": red] }
        var s = Sketch()
        s.addRectangle(5, 5, 15, 15)
        model.mutate("Sketch") { $0.addFeature(Feature(id: "s", name: "S", .sketch(SketchFeature(plane: .face(FaceRef(body: "a", face: "a.top")), sketch: s)))) }
        try await settle(model)
        model.selectedFeature = "s"
        model.makeInlay()
        try await settle(model)
        try #require(model.printBodies.count == 3 && model.printSlots.count == 3)
        let shown = model.printSlots.map { $0?.hex }, file = try filaments(model)
        #expect(file.colors == shown, "Print says \(shown)")
        #expect(file.of[model.bodyName("b")] == 2, "\(file.of)")
        // It is printed in its body, not beside it.
        let order = try #require(model.orderSummary()).text
        #expect(order.contains("Pieces in the file: 2") && order.contains("#FFFFFF and #1A1A1A"), "\(order)")
        // One the user moved to another filament goes there too.
        model.setSlot(1, of: red)
        #expect(try filaments(model).colors == model.printSlots.map { $0?.hex })
    }
}

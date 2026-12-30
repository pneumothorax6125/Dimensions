// The time and weight Print tells are of the plates it shows: as many of them, with the parts where they lie. Slices with the real Bambu
// Studio, without its window, where it is installed.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
import simd
@testable import CADKernel
@testable import Dimensions

@MainActor @Suite(.serialized) struct PrintPlatesTests {
    nonisolated static let installed = FileManager.default.fileExists(atPath: "/Applications/BambuStudio.app")

    private func box(_ id: String, _ w: Double, _ l: Double, _ h: Double, u: Double = 0) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(u) mm", width: "\(w) mm", length: "\(l) mm", height: "\(h) mm")))
    }

    /// Boxes, each put on a plate of its own choice, in Print.
    private func open(_ features: [Feature], places: [FeatureID: PrintPlace] = [:], colors: [FeatureID: BodyColor] = [:], supports: Bool? = nil) async throws -> DocumentModel {
        var d = CADDocument(features: features)
        d.printPlan.places = places.mapValues { [$0] }
        d.bodyColors = colors
        d.printChoices.supports = supports
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        try #require(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        model.setWorkspace(.print)
        model.printEstimator.pause = .zero
        return model
    }

    private func estimate(_ model: DocumentModel) async throws -> PrintEstimate {
        await model.estimatePrint()
        return try #require(model.currentEstimate, "\(model.estimateStatus)")
    }

    /// Two small parts the user put on two plates: Bambu Studio, left to lay them out, put them on one.
    @Test(.enabled(if: installed)) func itCountsThePlatesItShows() async throws {
        let parts = [box("a", 40, 40, 5), box("b", 30, 30, 5, u: 60)]
        let model = try await open(parts, places: ["a": PrintPlace(x: 60, y: 60), "b": PrintPlace(x: 90, y: 90, plate: 1)])
        #expect(model.printScene?.plates.count == 2)
        let both = try await estimate(model)
        #expect(both.plates == 2 && both.each.count == 2, "\(both.plates) plates")
        var alone: [PrintEstimate] = []
        for part in parts { alone.append(try await estimate(open([part]))) }
        #expect(abs(both.grams - alone[0].grams - alone[1].grams) < 0.02, "\(both.grams) of \(alone.map(\.grams)) g")
        #expect(abs(both.seconds - alone[0].seconds - alone[1].seconds) < 30, "\(both.seconds) of \(alone.map(\.seconds)) s")
    }

    /// Two mushrooms 8 mm apart with supports fit on the plate as they lie. The supports are drawn under the part they hold.
    @Test(.enabled(if: installed)) func supportsStandWhereThePartsLie() async throws {
        func mushroom(_ id: String, u: Double) -> [Feature] {
            [box(id, 10, 10, 15, u: u), Feature(id: "\(id)t", name: "Top", .primitive(PrimitiveFeature(kind: .box, plane: .face(FaceRef(body: id, face: "\(id).top")), u: "5 mm", v: "5 mm", width: "40 mm",
                                                                                                       length: "40 mm", height: "4 mm", operation: .join)))]
        }
        let model = try await open(mushroom("a", u: 0) + mushroom("b", u: 80), places: ["a": PrintPlace(x: 40, y: 50), "b": PrintPlace(x: 88, y: 50)], supports: true)
        model.mutate("Side") { $0.printDown = ["a": "a.bottom", "b": "b.bottom"] }
        let e = try await estimate(model)
        #expect(e.plates == 1 && e.supportGrams > 0.5, "\(e.supportGrams) g")
        let shell = try #require(model.shownSupports?.shell)
        let xs = stride(from: 0, to: shell.positions.count, by: 3).map { shell.positions[$0] }
        #expect(xs.min()! > 5 && xs.max()! < 123, "\(xs.min()!) to \(xs.max()!)")
        #expect(xs.contains { $0 < 60 } && xs.contains { $0 > 68 }, "under both")
    }

    /// A part put over the plate's edge: Bambu Studio moved it back on, or left it out without a word.
    @Test(.enabled(if: installed)) func aPartOverTheEdgeIsNamed() async throws {
        for x in [5.0, -80] {
            let model = try await open([box("a", 40, 40, 5), box("b", 30, 30, 5, u: 60)], places: ["a": PrintPlace(x: 150, y: 150), "b": PrintPlace(x: x, y: 60)])
            model.renameBody("b", to: "Handle")
            await model.estimatePrint()
            guard case .failed(let why) = model.estimateStatus else { Issue.record("at \(x): \(model.estimateStatus)"); continue }
            #expect(why.contains("Handle") && why.contains("edge"), "\(why)")
        }
    }

    /// Sliced for a smaller printer than is drawn: the plate goes on the middle of that one's bed, and what is too big for it is named.
    @Test(.enabled(if: installed)) func thePlateGoesOnTheBedItIsSlicedFor() async throws {
        actor Seen { var placed: [SlicedObject] = []; func put(_ p: [SlicedObject]) { placed = p } }
        for (width, fits) in [(40.0, true), (200, false)] {
            let model = try await open([box("a", width, 40, 5)]), seen = Seen()
            model.printEstimator.presets = { .init(machine: "Bambu Lab A1 mini 0.4 nozzle", process: "0.20mm Standard @BBL A1M", filaments: ["Bambu PLA Basic @BBL A1M"]) }
            model.printEstimator.slicer = { _, _, placed in
                await seen.put(placed)
                return PrintEstimate(seconds: 60, grams: 1)
            }
            await model.estimatePrint()
            if fits {
                #expect(model.currentEstimate != nil, "\(model.estimateStatus)")
                #expect(await seen.placed == [SlicedObject(name: "Body 1", corner: SIMD3(70, 70, 0), size: SIMD2(40, 40))])
            } else {
                guard case .failed(let why) = model.estimateStatus else { Issue.record("\(model.estimateStatus)"); continue }
                #expect(why.contains(model.bodyName("a")) && why.contains("180 × 180 mm"), "\(why)")
            }
        }
    }

    /// Two colours on a plate need a tower to change them on. It goes where there is room, and counts for the plate that has both.
    @Test(.enabled(if: installed)) func theTowerForTwoColoursStandsBesideTheParts() async throws {
        let red = try #require(BodyColor(hex: "#FF0000")), blue = try #require(BodyColor(hex: "#0000FF"))
        // The first lies where Bambu Studio puts the tower.
        let parts = [box("a", 80, 60, 3), box("b", 30, 30, 3, u: 90)]
        let shared = try await estimate(open(parts, places: ["a": PrintPlace(x: 45, y: 215), "b": PrintPlace(x: 150, y: 60)], colors: ["a": red, "b": blue]))
        #expect(shared.plates == 1 && shared.purgedGrams > 0.5, "\(shared.purgedGrams) g thrown away")
        // On two plates each has one colour, and nothing is thrown away.
        let apart = try await estimate(open(parts, places: ["a": PrintPlace(x: 100, y: 100), "b": PrintPlace(x: 100, y: 100, plate: 1)], colors: ["a": red, "b": blue]))
        #expect(apart.plates == 2 && apart.purgedGrams < 0.05 && apart.grams < shared.grams, "\(apart.purgedGrams) g thrown away")
        // No room for it: said in plain words, not as the slicer's own riddle.
        let full = try await open([box("a", 250, 120, 1), box("b", 250, 120, 1, u: 260)], places: ["a": PrintPlace(x: 128, y: 62), "b": PrintPlace(x: 128, y: 192)], colors: ["a": red, "b": blue])
        await full.estimatePrint()
        guard case .failed(let why) = full.estimateStatus else { Issue.record("\(full.estimateStatus)"); return }
        #expect(why.contains("room") && why.contains("tower"), "\(why)")
    }
}

// What the print check used to miss: rounded undersides, nozzles other than 0.4 mm, big holes lying on their side, and corners that
// lift off the bed.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct PrintBlindSpotTests {
    private func open(_ features: [Feature], line: Double = 0.42, filament: String? = nil) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = features
        if let filament { d.bodyFilaments["a"] = filament }
        let model = DocumentModel(document: d)
        model.printSettings = { BambuStudioProcess(name: "Test", layerHeight: 0.2, lineWidth: line) }
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        return model
    }

    private func box(_ w: Double, _ l: Double, _ h: Double) -> Feature {
        Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "\(w) mm", length: "\(l) mm", height: "\(h) mm")))
    }

    /// A block 40 × 40 × 30 mm with a hole through the middle, from side to side or from top to bottom.
    private func block(hole d: Double, sideways: Bool) async throws -> DocumentModel {
        let box = box(40, 40, 30), name = sideways ? "a.right" : "a.top"
        // Where the middle is in the face's own two directions.
        let frame = try #require(try await open([box]).result?.bodies.first?.body.faceFrame(name))
        let off = (sideways ? SIMD3<Double>(20, 0, 15) : SIMD3(0, 0, 30)) - frame.origin
        let h = HoleFeature(face: FaceRef(body: "a", face: name), u: "\(simd_dot(off, frame.xAxis)) mm",
                            v: "\(simd_dot(off, simd_cross(frame.normal, frame.xAxis))) mm", diameter: "\(d) mm", depth: nil)
        let model = try await open([box, Feature(id: "h", name: "Hole1", .hole(h))])
        model.mutate("Side") { $0.printDown = ["a": "a.bottom"] }  // by itself it is laid with the hole upright
        #expect(DesignChecker.bodyData(of: model)[0].rounds.contains { $0.isHole }, "the hole is there")
        return model
    }

    private func finding(_ code: String, _ model: DocumentModel) -> DesignFinding? { model.printFindings().first { $0.code == code } }

    // MARK: Rounded undersides

    @Test func aBallHangsInTheAir() async throws {
        let model = try await open([Feature(id: "a", name: "Ball", .primitive(PrimitiveFeature(kind: .sphere, plane: .xy, diameter: "40 mm")))])
        let f = finding("ROUND_OVERHANG", model)
        #expect(f?.severity == "warning", "\(model.printFindings().map(\.message))")
        #expect(!PrintCheckPanel.verdict(of: model.printFindings(), anythingToPrint: true).good)
    }

    @Test func aStandingCylinderHasNoRoundUnderside() async throws {
        let model = try await open([Feature(id: "a", name: "Rod", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "20 mm", diameter: "40 mm")))])
        #expect(finding("ROUND_OVERHANG", model) == nil, "\(model.printFindings().map(\.message))")
    }

    /// A threaded rod standing up prints clean, but was said to sag, with the advice to use a chamfer instead. Lying down it does sag.
    @Test func onlyAThreadLyingDownHangs() async throws {
        for (plane, hangs) in [(PlaneRef.xy, false), (.yz, true)] {
            let rod = Feature(id: "a", name: "Rod", .primitive(PrimitiveFeature(kind: .cylinder, plane: plane, height: "30 mm", diameter: "10 mm")))
            let thread = Feature(id: "t", name: "Thread1", .thread(ThreadFeature(face: FaceRef(body: "a", face: "a.side"), size: "M10x1.5")))
            let model = try await open([rod, thread])
            let found = DesignChecker.check(bodies: DesignChecker.bodyData(of: model), errors: [], parameterCount: 1, fixedSizes: [], featureCount: 2,
                                            bed: [180, 180, 180], minWall: 1.2)
                .contains { $0.code == "ROUND_OVERHANG" }
            #expect(found == hangs, "\(plane)")
        }
    }

    // MARK: The nozzle

    @Test func aWallTooThinForAWideNozzleIsLeftOut() async throws {
        let wall = box(40, 0.6, 10)
        #expect(finding("THIN_WALL", try await open([wall]))?.severity == "note", "a 0.4 mm nozzle prints 0.6 mm")
        let wide = finding("THIN_WALL", try await open([wall], line: 0.82))
        #expect(wide?.severity == "warning", "a 0.8 mm nozzle leaves it out: \(wide?.message ?? "none")")
        #expect(wide?.message.contains("0.4 mm nozzle") == false)
    }

    @Test func aFineNozzlePrintsAThinWall() async throws {
        let fine = finding("THIN_WALL", try await open([box(40, 0.3, 10)], line: 0.22))
        #expect(fine?.severity == "note", "a 0.2 mm nozzle prints 0.3 mm: \(fine?.message ?? "none")")
    }

    // MARK: Holes on their side

    @Test func aBigHoleLyingOnItsSideIsNamed() async throws {
        let model = try await block(hole: 16, sideways: true)
        #expect(finding("SIDEWAYS_HOLE", model)?.severity == "warning", "\(model.printFindings().map(\.message))")
        #expect(finding("ROUND_OVERHANG", model) == nil, "said once, as a hole")
    }

    @Test func aSmallHoleOnItsSideAndABigUprightOneAreFine() async throws {
        let small = try await block(hole: 5, sideways: true)
        #expect(finding("SIDEWAYS_HOLE", small) == nil && finding("ROUND_OVERHANG", small) == nil)
        let upright = try await block(hole: 16, sideways: false)
        #expect(finding("SIDEWAYS_HOLE", upright) == nil && finding("ROUND_OVERHANG", upright) == nil)
    }

    // MARK: Lifting corners

    @Test func aLongSharpPlateInASALifts() async throws {
        let asa = finding("WARPING", try await open([box(120, 60, 5)], filament: "ASA"))
        #expect(asa?.severity == "warning")
        #expect(asa?.message.contains("ASA") == true)
        #expect(finding("WARPING", try await open([box(120, 60, 5)])) == nil, "the same plate in PLA stays down")
        #expect(finding("WARPING", try await open([box(30, 30, 5)], filament: "ASA")) == nil, "a small one too")
    }

    @Test func aVeryLongPlateInPLAIsOnlyANote() async throws {
        #expect(finding("WARPING", try await open([box(170, 60, 5)]))?.severity == "note")
    }

    @Test func thePanelKnowsTheNewFindings() {
        for code in ["ROUND_OVERHANG", "SIDEWAYS_HOLE", "WARPING"] {
            #expect(PrintCheckPanel.printCodes.contains(code) && PrintCheckPanel.advice[code] != nil, "\(code)")
        }
    }
}

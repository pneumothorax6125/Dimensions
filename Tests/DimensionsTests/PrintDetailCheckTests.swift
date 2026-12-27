// Bridges, sealed hollows, fine detail and small holes in the print check.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

@MainActor @Suite struct PrintDetailCheckTests {
    private func box(_ id: String, _ w: Double, _ l: Double, _ h: Double, x: Double = 0, on plane: PlaneRef = .xy, _ op: BodyOperation = .newBody) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: plane, u: "\(x) mm", width: "\(w) mm", length: "\(l) mm",
                                                              height: "\(h) mm", operation: op)))
    }

    /// The findings of a part printed exactly as it is drawn.
    private func findings(_ features: [Feature], line: Double = 0.42, layer: Double = 0.2) async throws -> [DesignFinding] {
        var d = CADDocument()
        d.features = features
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        let data = DesignChecker.bodyData(of: model)
        return DesignChecker.check(bodies: data, laidOut: .init(drawn: data, sizes: [:]), errors: [], parameterCount: 1, fixedSizes: [],
                                   featureCount: 1, bed: [180, 180, 180], minWall: 1.2, line: line, layer: layer)
    }

    private func codes(_ f: [DesignFinding]) -> [String] { f.map(\.code) }

    // MARK: Bridges

    /// A block 60 × 40 × 20 mm on two legs, `gap` apart.
    private func gate(_ gap: Double) -> [Feature] { [box("a", 60, 40, 20), box("c", gap, 50, 10, .cut)] }
    private func box(_ id: String, _ w: Double, _ l: Double, _ h: Double, _ op: BodyOperation) -> Feature { box(id, w, l, h, x: 0, on: .xy, op) }

    @Test func aRoofHeldAtBothEndsIsABridge() async throws {
        let f = try await findings(gate(20))
        #expect(!codes(f).contains("OVERHANG"), "\(f.map(\.message))")
        let bridge = f.first { $0.code == "LONG_BRIDGE" }
        #expect(bridge?.severity == "note")
        #expect(bridge?.message.contains("20 mm") == true, "\(bridge?.message ?? "none")")
    }

    @Test func aLongBridgeSagsAndAShortOneIsFine() async throws {
        #expect(try await findings(gate(40)).first { $0.code == "LONG_BRIDGE" }?.severity == "warning")
        #expect(try await codes(findings(gate(8))).contains("SHORT_BRIDGES"))
    }

    @Test func aRoofHeldAtOneEndIsNoBridge() async throws {
        // The cut runs out of the side of the block: a ledge 20 mm deep.
        let f = try await findings([box("a", 60, 40, 20), box("c", 40, 50, 10, x: 30, .cut)])
        #expect(f.first { $0.code == "OVERHANG" }?.severity == "warning", "\(f.map(\.message))")
    }

    private func box(_ id: String, _ w: Double, _ l: Double, _ h: Double, x: Double, _ op: BodyOperation) -> Feature { box(id, w, l, h, x: x, on: .xy, op) }

    // MARK: Hollows

    @Test func aHollowSealedInsideIsNamed() async throws {
        // A pocket from below, and a plug that closes its mouth again.
        func sealed(_ w: Double) -> [Feature] { [box("a", 60, 60, 30), box("c", w, w, 15, x: 0, .cut), box("p", w, w, 3, x: 0, .join)] }
        let wide = try await findings(sealed(40))
        #expect(wide.first { $0.code == "SEALED_HOLLOW" }?.severity == "warning", "its roof spans 40 mm: \(wide.map(\.message))")
        #expect(try await findings(sealed(9)).first { $0.code == "SEALED_HOLLOW" }?.severity == "note", "a roof that bridges needs no supports")
        #expect(try await !codes(findings(Array(sealed(40).dropLast()))).contains("SEALED_HOLLOW"), "open below")
    }

    // MARK: Detail

    private let top = PlaneRef.face(FaceRef(body: "a", face: "a.top"))

    @Test func aRaisedStrokeFinerThanTheNozzleIsNamed() async throws {
        let fine = try await findings([box("a", 30, 30, 5), box("t", 0.3, 10, 0.6, x: 0, on: top, .join)])
        #expect(fine.first { $0.code == "SMALL_DETAIL" }?.message.contains("raised") == true, "\(fine.map(\.message))")
        #expect(try await !codes(findings([box("a", 30, 30, 5), box("t", 1, 10, 0.6, x: 0, on: top, .join)])).contains("SMALL_DETAIL"))
        #expect(try await codes(findings([box("a", 30, 30, 5), box("t", 0.6, 10, 0.6, x: 0, on: top, .join)], line: 0.84)).contains("SMALL_DETAIL"),
                "a wide nozzle can't")
    }

    @Test func aReliefThinnerThanALayerIsNamed() async throws {
        #expect(try await codes(findings([box("a", 30, 30, 5), box("t", 5, 10, 0.1, x: 0, on: top, .join)])).contains("SHALLOW_DETAIL"))
        #expect(try await !codes(findings([box("a", 30, 30, 5), box("t", 5, 10, 0.4, x: 0, on: top, .join)])).contains("SHALLOW_DETAIL"))
    }

    // MARK: Small holes

    private func hole(_ d: Double) -> [Feature] {
        [box("a", 30, 30, 5), Feature(id: "h", name: "h", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "10 mm", diameter: "\(d) mm", operation: .cut)))]
    }

    @Test func smallUprightHolesComeOutSmallOrClose() async throws {
        #expect(try await findings(hole(0.6)).first { $0.code == "SMALL_HOLE" }?.severity == "warning")
        #expect(try await findings(hole(1.5)).first { $0.code == "SMALL_HOLE" }?.severity == "note")
        #expect(try await !codes(findings(hole(3))).contains("SMALL_HOLE"))
    }

    // MARK: Starting in mid-air

    private func level(_ z: Double) -> Feature { Feature(id: "pl", name: "pl", .plane(PlaneFeature(base: .xy, offset: "\(z) mm"))) }

    /// A shelf 30 mm up on a leg, with a peg hanging under its free end.
    private func shelf(peg: Double) -> [Feature] {
        [box("a", 10, 10, 30), box("s", 60, 10, 4, x: 25, on: .face(FaceRef(body: "a", face: "a.top")), .join),
         level(30 - peg), box("p", 4, 4, peg + 1, x: 45, on: .plane("pl"), .join)]
    }

    @Test func aPegUnderAShelfStartsInMidAir() async throws {
        let f = try await findings(shelf(peg: 10)), start = f.first { $0.code == "MID_AIR" }
        #expect(start?.severity == "warning" && start?.message.contains("20 mm above") == true, "\(f.map(\.message))")
        #expect(start?.about.contains { $0.hasPrefix("face:a/p.") } == true, "\(start?.about ?? [])")
        // Down to the bed it is a second leg, and without it only the shelf hangs.
        #expect(try await !codes(findings(shelf(peg: 30))).contains("MID_AIR"))
        #expect(try await !codes(findings(Array(shelf(peg: 10).prefix(2)))).contains("MID_AIR"))
    }

    @Test func aPocketsFloorAndARoofAreNoStart() async throws {
        let f = try await findings([box("a", 30, 30, 20), level(10), box("k", 10, 10, 20, x: 0, on: .plane("pl"), .cut)])
        #expect(!codes(f).contains("MID_AIR"), "\(f.map(\.message))")
        #expect(try await !codes(findings(gate(20))).contains("MID_AIR"), "a roof is held at its ends")
    }

    @Test func thePanelKnowsThem() {
        for code in ["MID_AIR", "LONG_BRIDGE", "SEALED_HOLLOW", "SMALL_DETAIL", "SHALLOW_DETAIL", "SMALL_HOLE"] {
            #expect(PrintCheckPanel.printCodes.contains(code) && PrintCheckPanel.advice[code] != nil, "\(code)")
        }
    }
}

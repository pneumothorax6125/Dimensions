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

    /// A post with an arm `wide` across, 15 mm up. It reaches `reach` mm out, to a second post when it is `held`.
    private func arm(_ id: String = "a", wide: Double = 4, reach: Double = 25, held: Bool = false, x: Double = 0) -> [Feature] {
        [box(id, 10, 10, 30, x: x), box("\(id)w", reach + 0.1, wide, 19, x: x + 5 + reach / 2, .join), box("\(id)c", reach + 10, 20, 15, x: x + 10 + reach / 2, .cut)]
            + (held ? [box("\(id)p", 10, 10, 30, x: x + 10 + reach, .join)] : [])
    }

    /// 4 mm wide and 25 mm out into the air: it was called short enough to bridge, because it is narrow.
    @Test func aNarrowArmHeldAtOneEndIsNoBridge() async throws {
        for (wide, reach) in [(4.0, 25.0), (2, 12)] {
            let f = try await findings(arm(wide: wide, reach: reach))
            #expect(f.first { $0.code == "OVERHANG" }?.severity == "warning", "\(wide) wide, \(reach) out: \(f.map(\.message))")
            #expect(!codes(f).contains("SHORT_BRIDGES"))
        }
    }

    @Test func aNarrowArmHeldAtBothEndsStaysABridge() async throws {
        let short = try await findings(arm(reach: 8, held: true)), long = try await findings(arm(reach: 20, held: true))
        #expect(codes(short).contains("SHORT_BRIDGES") && !codes(short).contains("OVERHANG"), "\(short.map(\.message))")
        #expect(long.first { $0.code == "LONG_BRIDGE" }?.severity == "note" && !codes(long).contains("OVERHANG"), "\(long.map(\.message))")
        // A lip 3 mm deep all along a wall, and a stub no longer than that.
        for lip in [arm(wide: 20, reach: 3), arm(wide: 4, reach: 3)] {
            let f = try await findings(lip)
            #expect(codes(f).contains("SHORT_BRIDGES") && !codes(f).contains("OVERHANG"), "\(f.map(\.message))")
        }
    }

    // MARK: Many findings

    /// Twelve parts that are alike are told about once, and all twelve are named.
    @Test func copiesAreToldAboutOnce() async throws {
        let f = try await findings((0..<12).flatMap { arm("n\($0)", x: 60 * Double($0)) })
        let hanging = f.filter { $0.code == "OVERHANG" }
        #expect(hanging.count == 1, "\(hanging.count) times")
        #expect((0..<12).allSatisfy { n in hanging.first?.about.contains("n\(n)") == true })
        #expect(hanging.first?.message.contains("12") == true, "\(hanging.first?.message ?? "none")")
    }

    /// More findings than are listed: it says how many are missing.
    @Test func whatIsNotListedIsSaid() async throws {
        var d = CADDocument()
        d.features = (0..<30).map { n in box("p\(n)", 0.5 + 0.02 * Double(n), 40, 5, x: 5 * Double(n)) }
        let model = DocumentModel(document: d)
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
        let f = model.printFindings()
        #expect(f.count <= 25 && f.last?.message.contains("not listed") == true, "\(f.count): \(f.last?.message ?? "none")")
    }

    // MARK: Walls

    /// A tab that stands on a post beside a wall, its inner side 0.4 mm further in than the wall's outer side: they only meet corner to corner.
    @Test func facesThatMeetAtACornerAreNoWall() async throws {
        let post = Feature(id: "a", name: "a", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "23 mm", v: "1.5 mm", width: "6 mm", length: "9 mm", height: "10 mm")))
        let wall = Feature(id: "w", name: "w", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "10 mm", v: "1.3 mm", width: "20 mm", length: "2.6 mm", height: "10 mm", operation: .join)))
        let tab = Feature(id: "t", name: "t", .primitive(PrimitiveFeature(kind: .box, plane: .face(FaceRef(body: "a", face: "a.top")), u: "3 mm", v: "7.1 mm", width: "6 mm", length: "3.8 mm",
                                                                          height: "10 mm", operation: .join)))
        let f = try await findings([post, tab, wall])
        #expect(!codes(f).contains("THIN_WALL"), "\(f.map(\.message))")
        #expect(try await codes(findings([box("a", 40, 0.4, 10)])).contains("THIN_WALL"), "a real one is still told")
    }

    // MARK: Hollows

    @Test func aHollowSealedInsideIsNamed() async throws {
        // A pocket from below, and a plug that closes its mouth again.
        func sealed(_ w: Double) -> [Feature] { [box("a", 60, 60, 30), box("c", w, w, 15, x: 0, .cut), box("p", w, w, 3, x: 0, .join)] }
        let wide = try await findings(sealed(40))
        #expect(wide.first { $0.code == "SEALED_HOLLOW" }?.severity == "warning", "its roof spans 40 mm: \(wide.map(\.message))")
        #expect(try await findings(sealed(9)).first { $0.code == "SEALED_HOLLOW" }?.severity == "note", "a roof that bridges needs no supports")
        #expect(try await !codes(findings(Array(sealed(40).dropLast()))).contains("SEALED_HOLLOW"), "open below")
    }

    /// A pocket open at one end only, like a buckle's: supports under its roof stand on its floor, between its walls. A gate's stand on the bed.
    @Test func supportsInsideAPocketAreTold() async throws {
        let pocket = try await findings([box("a", 80, 60, 30), box("c", 80, 40, 15, x: 20, .cut), box("p", 80, 60, 3, x: 0, .join)])
        let roof = pocket.first { ["OVERHANG", "LONG_BRIDGE"].contains($0.code) }
        #expect(roof?.severity == "warning" && roof?.message.contains("inside a pocket") == true, "\(pocket.map(\.message))")
        let open = try await findings(gate(40)).first { $0.code == "LONG_BRIDGE" }
        #expect(open?.message.contains("pocket") == false, "\(open?.message ?? "none")")
        // A shelf over a foot, open on three sides: they come out easily.
        let shelf = try await findings([box("a", 80, 60, 30), box("c", 80, 70, 15, x: 20, .cut), box("p", 80, 60, 3, x: 0, .join)])
        #expect(!shelf.contains { $0.message.contains("pocket") }, "\(shelf.map(\.message))")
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

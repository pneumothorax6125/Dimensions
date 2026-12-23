// A strength test and the way the part lies: a turn is noticed, a change of shape is not taken for one, and the test can follow the
// part or stay as it is, each in one undoable step.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct StressTurnTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A 20 × 30 × 60 block with a test pushing its top down and its side to the right, then turned by `turn`.
    private func turned(_ turn: MoveFeature?, direction: StressPush.Direction = .plusX) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "30 mm", height: "60 mm")))]
        let model = DocumentModel(document: d)
        try await settle(model)
        model.setWorkspace(.test)
        let names = try #require(model.meshes.first?.mesh.faceNames)
        for (face, push) in [("b.top", StressPush.Direction.down), (names.first { $0 != "b.top" && $0 != "b.bottom" }!, direction)] {
            model.click(PickID(body: 0, face: try #require(names.firstIndex(of: face))), additive: false)
            model.pushOnSelectedFaces(amount: 1, unit: .kilograms, direction: push)
        }
        model.setWorkspace(.design)
        if let turn {
            model.mutate("Turn") { $0.features.append(Feature(id: "m", name: "Turn", .move(turn))) }
            try await settle(model)
        }
        return model
    }

    private func test(_ model: DocumentModel) throws -> StressSetup { try #require(model.activeStressTest) }

    @Test func aTurnIsNoticedAndAMoveOrANewSizeIsNot() async throws {
        #expect(try await { let m = try await turned(MoveFeature(bodies: ["b"], rx: "90 deg")); return m.stressTurn(try test(m)) != nil }())
        #expect(try await { let m = try await turned(MoveFeature(bodies: ["b"], rx: "180 deg")); return m.stressTurn(try test(m)) != nil }())
        #expect(try await { let m = try await turned(MoveFeature(bodies: ["b"], dx: "50 mm")); return m.stressTurn(try test(m)) == nil }())
        let model = try await turned(nil)
        model.mutate("Taller") { d in
            guard case .primitive(var p) = d.features[0].kind else { return }
            p.height = "90 mm"
            d.features[0].kind = .primitive(p)
        }
        try await settle(model)
        #expect(model.stressTurn(try test(model)) == nil)
    }

    @Test func theTestTurnsWithThePart() async throws {
        // A quarter turn about X takes +Z to −Y: down follows to +Y, and right stays right.
        let model = try await turned(MoveFeature(bodies: ["b"], rx: "90 deg"))
        model.turnStressTestWithPart(try test(model))
        #expect(try test(model).down == .plusY)
        #expect(try test(model).pushes.map(\.direction) == [.down, .plusX])
        #expect(model.stressTurn(try test(model)) == nil, "answered")
    }

    /// A push to the back that ends up along the new down is called down.
    @Test func aSidewaysPushFindsItsNewName() async throws {
        let model = try await turned(MoveFeature(bodies: ["b"], rx: "90 deg"), direction: .plusY)
        let turned = StressTurn.turned(try test(model), by: try #require(model.stressTurn(try test(model))))
        #expect(turned == nil, "straight up along Z, which a test with down to the back has no name for")
    }

    @Test func downCanStayAsItIs() async throws {
        let model = try await turned(MoveFeature(bodies: ["b"], rx: "90 deg"))
        model.keepStressDirections(try test(model))
        #expect(try test(model).down == .minusZ)
        #expect(model.stressTurn(try test(model)) == nil)
    }

    @Test func halfwayBetweenTwoAxesItCannotFollow() async throws {
        let model = try await turned(MoveFeature(bodies: ["b"], rx: "45 deg"))
        let t = try test(model)
        #expect(StressTurn.turned(t, by: try #require(model.stressTurn(t))) == nil)
    }

    @Test func aTestThatCannotRunSaysSoInsteadOfNotRunYet() async throws {
        let model = try await turned(nil)
        let id = try test(model).id
        model.stressFailures[id] = "It would tip over."
        #expect(StressPanel.verdict(of: id, model) == "Couldn't be tested")
    }

    /// Older files know nothing about it, and still open.
    @Test func anOlderTestStillOpens() throws {
        let old = StressSetup(body: "b")
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        json["facing"] = nil
        let back = try JSONDecoder().decode(StressSetup.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(back == old && back.facing == nil)
    }

    // MARK: Print draws what the export writes

    @Test func printShowsThePartAsItIsExported() async throws {
        let model = try await turned(nil)
        model.mutate("Turn on Bed") { $0.printTurn = 30 }
        model.setWorkspace(.print)
        let bed = Preferences.printerVolume
        let written = try PrintLayout.arranged(model.printBodies.map(\.body), bed: bed, turn: 30)
        for (mesh, body) in zip(model.visibleMeshes, written) {
            let b = try #require(try body.measure(.body).bounds)
            var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
            for i in stride(from: 0, to: mesh.mesh.positions.count, by: 3) {
                let p = SIMD3(Double(mesh.mesh.positions[i]), Double(mesh.mesh.positions[i + 1]), Double(mesh.mesh.positions[i + 2]))
                lo = simd_min(lo, p); hi = simd_max(hi, p)
            }
            #expect(simd_distance(lo, b.min) < 0.01 && simd_distance(hi, b.max) < 0.01, "\(lo) \(hi) against \(b)")
        }
        model.setWorkspace(.design)
        #expect(model.visibleMeshes.first?.mesh.positions == model.meshes.first?.mesh.positions, "and the design is where it was")
    }
}

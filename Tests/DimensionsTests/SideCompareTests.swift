// Print ▸ Compare Sides: what each side down costs in support, strength and looks, and which one it recommends.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@MainActor @Suite struct SideCompareTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// A post 10 × 10 × 50 on the xy plane, fixed at the foot and pushed sideways at the top.
    private func post(tested: Bool) async throws -> DocumentModel {
        var d = CADDocument(features: [Feature(id: "a", name: "Post", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "10 mm", height: "50 mm")))])
        d.printDown = ["a": "a.bottom"]
        let model = DocumentModel(document: d)
        model.printSettings = { BambuStudioProcess(name: "Usual", layerHeight: 0.2, lineWidth: 0.42, wallLoops: 2, infill: 0.15) }
        try await settle(model)
        guard tested else { return model }
        func pick(_ face: String) throws -> PickID {
            PickID(body: 0, face: try #require(model.meshes.first?.mesh.faceNames.firstIndex(of: face)))
        }
        // Its layers hold 69 % of what the plastic does along them.
        model.applyFilament(.init(name: "Test Orange", color: BodyColor(hex: "#F5A623")!, code: "x"), line: "PETG", finish: .basic, to: ["a"])
        model.setWorkspace(.test)
        model.click(try pick("a.bottom"), additive: false)
        model.holdSelectedFaces()
        model.click(try pick("a.top"), additive: false)
        model.pushOnSelectedFaces(amount: 5, unit: .kilograms, direction: .plusX)
        model.mutate("Coarse") { $0.stressTests[0].size = .coarse; $0.stressTests[0].longTerm = false }
        model.runStressTest()
        await model.stressTask?.value
        try #require(model.stressOutcome != nil, "\(model.stressMessage ?? "")")
        return model
    }

    @Test func aPostIsWeakerStandingThanLying() async throws {
        let model = try await post(tested: true)
        let c = try #require(model.sideComparison(of: "a"))
        #expect(c.sides.count == 6 && c.now?.title == "Bottom", "\(c.sides.map(\.title))")
        let now = try #require(c.now?.margin), lying = try #require(c.sides.first { $0.title == "Front" }?.margin)
        // (Folding, which no side down changes, is left out here; the test's own number counts it.)
        #expect(abs(now - (try #require(model.stressOutcome).strengthMargin(longTerm: false))) < 0.01 * now, "the side it lies on has the test's own strength")
        #expect(abs(lying / now - 51.0 / 35) < 0.05, "\(now) standing, \(lying) lying")
        let words = try #require(c.warning)
        #expect(words.hasPrefix("This side down prints clean, but the part holds about 30 % less"), "\(words)")
        #expect(model.sideWarning == words)

        let side = try #require(c.sides.first { $0.title == "Front" }), before = model.document.features
        model.putDown(try #require(side.face), of: "a")
        let after = try #require(model.sideComparison(of: "a"))
        #expect(after.now?.face == side.face && after.now?.margin != nil, "the numbers stay when only the side changes")
        #expect(after.now?.title == "Bottom", "what lies on the bed is the bottom, whichever way it was drawn")
        #expect(after.warning == nil && model.document.features == before)
        #expect(model.stressStale, "the test itself has to be run again")
    }

    @Test func withoutATestThereIsNoStrength() async throws {
        let model = try await post(tested: false)
        let c = try #require(model.sideComparison(of: "a"))
        #expect(c.sides.allSatisfy { $0.margin == nil } && c.warning == nil)
        #expect(c.better.map { $0.contact > 400 } == true, "lying has the most on the bed")
        #expect(!SideComparePanel.words(c.sides[0]).contains("Holds"))
    }

    /// A T: standing on its foot the arms hang, on its head nothing does.
    @Test func whatHangsIsCountedForEachSide() async throws {
        let model = DocumentModel(document: CADDocument(features: [
            Feature(id: "a", name: "Foot", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "20 mm", height: "20 mm"))),
            Feature(id: "t", name: "Top", .primitive(PrimitiveFeature(kind: .box, plane: .face(FaceRef(body: "a", face: "a.top")), u: "5 mm", v: "10 mm",
                                                                       width: "40 mm", length: "20 mm", height: "4 mm", operation: .join))),
        ]))
        try await settle(model)
        let c = try #require(model.sideComparison(of: "a"))
        let bottom = try #require(c.sides.first { $0.down.z < -0.99 }), top = try #require(c.sides.first { $0.down.z > 0.99 })
        #expect(abs(bottom.hanging - 600) < 1 && abs(bottom.contact - 200) < 1, "\(bottom)")
        #expect(top.hanging < 1 && abs(top.contact - 800) < 1 && abs(top.height - 24) < 0.01, "\(top)")
        #expect(SideCompare.best(c.sides) == top)
    }

    /// The face that has to look good must not hang over supports, and the seam goes to the other side.
    @Test func theGoodFaceIsSpared() async throws {
        let model = try await post(tested: false)
        model.setWorkspace(.print)
        model.pickGoodFace()
        #expect(model.sideDownPrompt.contains("look good"))
        let names = model.meshes[0].mesh.faceNames
        model.click(PickID(body: 0, face: try #require(names.firstIndex(of: "a.back"))), additive: false)
        #expect(model.document.printGoodFaces == ["a": "a.back"] && !model.pickingSideDown && model.showSideCompare)
        let c = try #require(model.sideComparison(of: "a"))
        #expect(c.now?.finish == .upright)
        #expect(c.sides.first { $0.title == "Back" }?.finish == .onBed && c.sides.first { $0.title == "Front" }?.finish == .top)

        model.setPrintChoice("Seam") { $0.seam = .back }
        #expect(model.seamIsOnGoodFace(of: "a"))
        model.putSeamBehindGoodFace(of: "a")
        #expect(!model.seamIsOnGoodFace(of: "a"))
        #expect(try #require(model.goodFaceOnBed(of: "a")).y < -0.99, "it looks to the front")
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(model.document))
        #expect(back.printGoodFaces == ["a": "a.back"])
        model.forgetGoodFace(of: "a")
        #expect(model.sideComparison(of: "a")?.now?.finish == nil)
    }

    /// Three plates through each other, like a jack: whichever side is down, one of them hangs. On an edge none does.
    @Test func leaningIsOfferedWhereEveryFlatSideHangs() async throws {
        func plate(_ id: String, _ w: Double, _ l: Double, _ h: Double, z: Double) -> [Feature] {
            [Feature(id: "\(id)p", name: id, .plane(PlaneFeature(base: .xy, offset: "\(z) mm"))),
             Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: .plane("\(id)p"), width: "\(w) mm", length: "\(l) mm", height: "\(h) mm",
                                                                   operation: id == "a" ? .newBody : .join)))]
        }
        let model = DocumentModel(document: CADDocument(features: plate("a", 40, 40, 4, z: 18) + plate("b", 40, 4, 40, z: 0) + plate("c", 4, 40, 40, z: 0)))
        try await settle(model)
        try #require(model.result?.errors.isEmpty == true && model.bodies.count == 1, "\(model.result?.errors ?? [:])")
        let c = try #require(model.sideComparison(of: "a")), lean = try #require(c.better)
        #expect(c.sides.filter { !$0.leans }.allSatisfy { $0.hanging > 1000 }, "\(c.sides)")
        #expect(lean.leans && lean.hanging < 1 && lean.title.hasSuffix("edge"), "\(lean)")
        #expect(SideComparePanel.words(lean).contains("brim"))

        let before = model.document.features
        model.putDown(try #require(lean.face), of: "a")
        #expect(model.document.printChoices.supports == true && model.document.printChoices.brim == .outside, "it can't stand on an edge by itself")
        #expect(model.document.features == before && model.pickedSides == ["a"])
        let pose = try #require(model.printScene?.pose(of: "a"))
        #expect(simd_distance(pose.turn.act(lean.down), SIMD3(0, 0, -1)) < 1e-5)
        #expect(model.printScene?.way(of: "a") == .leaning)
        let now = try #require(model.sideComparison(of: "a")?.now)
        #expect(now.leans && now.face == lean.face && now.hanging < 1)
        let back = try JSONDecoder().decode(CADDocument.self, from: JSONEncoder().encode(model.document))
        #expect(back.printDown == model.document.printDown)
        model.clearPickedSides()
        #expect(model.document.printDown.isEmpty)
    }

    /// A part drawn lying and printed standing on its end was said to lie on its back, while it stood upright on the bed.
    @Test func sidesAreNamedAsThePartLiesOnTheBed() async throws {
        var d = CADDocument(features: [Feature(id: "a", name: "Bar", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "10 mm", length: "50 mm", height: "10 mm")))])
        d.printDown = ["a": "a.back"]
        let model = DocumentModel(document: d)
        try await settle(model)
        let c = try #require(model.sideComparison(of: "a"))
        #expect(c.now?.face == "a.back" && c.now?.title == "Bottom" && abs((c.now?.height ?? 0) - 50) < 0.01, "\(String(describing: c.now))")
        #expect(c.sides.first { $0.face == "a.front" }?.title == "Top", "the other end is on top")
        #expect(Set(c.sides.map(\.title)).count == 6, "\(c.sides.map(\.title))")
        let names = c.sides.map(\.title)
        model.setPrintTurn(20)
        #expect(model.sideComparison(of: "a")?.sides.map(\.title) == names, "a small turn on the bed changes no names")
    }

    /// Every triangle of a curved mesh is a flat face of its own. Print weighed the whole mesh again for each of them, and the app hung
    /// for good on one of 63,501 faces.
    @Test func aCurvedMeshIsComparedInAMoment() async throws {
        // A ball of 40 mm that stands on a flat: 12,800 triangles.
        let n = 80
        func at(_ i: Int, _ j: Int) -> SIMD3<Double> {
            let a = Double(i) * .pi / Double(n), b = Double(j % n) * 2 * .pi / Double(n)
            return SIMD3(20 * sin(a) * cos(b), 20 * sin(a) * sin(b), max(20 * cos(a), -15))
        }
        var text = "solid ball\n"
        for i in 0..<n {
            for j in 0..<n {
                let q = [at(i, j), at(i + 1, j), at(i + 1, j + 1), at(i, j + 1)]
                for t in [[0, 1, 2], [0, 2, 3]] where simd_length(simd_cross(q[t[1]] - q[t[0]], q[t[2]] - q[t[0]])) > 1e-6 {
                    text += "facet normal 0 0 0\nouter loop\n" + t.map { "vertex \(q[$0].x) \(q[$0].y) \(q[$0].z)\n" }.joined() + "endloop\nendfacet\n"
                }
            }
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ball-\(UUID().uuidString).stl")
        try (text + "endsolid ball\n").write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let model = DocumentModel()
        try #require(await model.importSTEP(from: file))
        try await settle(model)
        let id = try #require(model.printBodies.first?.id)
        try #require(try #require(model.result?.body(id)).faceNames.count > 4000)  // (two triangles lie in one plane)
        var c: SideComparison?
        let took = ContinuousClock().measure { c = model.sideComparison(of: id) }
        #expect(took < .seconds(8), "\(took)")
        #expect(c?.sides.contains { $0.down.z < -0.999 && $0.contact > 300 } == true, "its one flat side is found: \(c?.sides ?? [])")
    }

    @Test func aLeanIsKeptAsText() {
        let d = simd_normalize(SIMD3<Double>(-1, 0, -1))
        #expect(PrintLean.direction(PrintLean.text(d)).map { simd_distance($0, d) < 1e-5 } == true)
        #expect(PrintLean.direction("a.bottom") == nil && PrintLean.direction("lean:1,2") == nil && PrintLean.direction("lean:0,0,0") == nil)
    }

    @Test func aHangingGoodFaceCountsAgainstASide() {
        func side(_ t: String, _ hanging: Double, _ finish: FaceFinish?, margin: Double? = nil) -> SideChoice {
            SideChoice(down: SIMD3(0, 0, -1), face: t, title: t, hanging: hanging, contact: 100, height: 10, fits: true, margin: margin, finish: finish)
        }
        #expect(SideCompare.best([side("a", 100, .hanging), side("b", 900, .upright)])?.title == "b")
        #expect(SideCompare.best([side("a", 0, nil, margin: 0.8), side("b", 900, nil, margin: 1.9)])?.title == "b")
        #expect(SideCompare.best([side("a", 0, nil, margin: 4), side("b", 900, nil, margin: 12)])?.title == "a", "strong enough is enough")
        #expect(FaceFinish(out: SIMD3(0, 0, -1), low: false) == .hanging && FaceFinish(out: SIMD3(0, 0, -1), low: true) == .onBed)
    }
}

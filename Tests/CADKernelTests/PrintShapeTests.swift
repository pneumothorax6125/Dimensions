// The Print Shapes as the kernel builds them: sound solids of the right size, and a reason in words where one can't be made.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CKernel
import Foundation
import Testing
import simd
@testable import CADKernel

@Suite struct PrintShapeTests {
    private func box(_ w: Double, _ l: Double, _ h: Double) -> Feature {
        Feature(id: "a", name: "Box", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "\(w) mm", length: "\(l) mm", height: "\(h) mm")))
    }
    private func rod(_ d: Double, _ h: Double) -> Feature {
        Feature(id: "a", name: "Rod", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "\(h) mm", diameter: "\(d) mm")))
    }

    private func build(_ features: [Feature]) -> RegenResult { Regenerator.regenerate(CADDocument(features: features)) }

    /// A hole through a face of the part at a point given in the design.
    private func hole(_ d: Double, in face: String, at p: SIMD3<Double>, of features: [Feature], id: FeatureID = "h", _ change: (inout HoleFeature) -> Void = { _ in }) throws -> Feature {
        let f = try #require(build(features).body("a")).faceFrame(face), off = p - f.origin
        var h = HoleFeature(face: FaceRef(body: "a", face: face), u: "\(simd_dot(off, f.xAxis)) mm", v: "\(simd_dot(off, f.yAxis)) mm", diameter: "\(d) mm", depth: nil)
        change(&h)
        return Feature(id: id, name: "Hole", .hole(h))
    }

    /// `half`: half the face's sides, so that it goes in the middle: positions are counted from the face's corner.
    private func shape(_ style: PrintShapeFeature.Style, _ face: String, half: (Double, Double) = (15, 15), _ change: (inout PrintShapeFeature) -> Void = { _ in }) -> Feature {
        var s = PrintShapeFeature(style: style, face: FaceRef(body: "a", face: face), u: "\(half.0) mm", v: "\(half.1) mm")
        change(&s)
        return Feature(id: "s", name: "Shape", .printShape(s))
    }

    private func roundFace(_ body: KBody, hole: Bool) throws -> String {
        try #require(body.faceNames.first { (try? body.faceCylinder($0))?.isHole == hole })
    }

    /// Builds the shape on these steps, checks that the solid is sound, and gives the body before and after.
    private func made(_ base: [Feature], _ s: Feature) throws -> (before: KBody, after: KBody, r: RegenResult) {
        let before = try #require(build(base).body("a")), r = build(base + [s])
        #expect(r.errors.isEmpty, "\(r.errors)")
        let after = try #require(r.body("a"))
        #expect(after.isValid && r.bodies.count == 1)
        return (before, after, r)
    }

    private func refusal(_ base: [Feature], _ s: Feature) -> String { build(base + [s]).errors["s"] ?? "" }

    @Test func aTeardropPointsTheRoofOfASidewaysHole() throws {
        let base = [box(40, 40, 30)], h = try hole(16, in: "a.right", at: SIMD3(20, 0, 15), of: base)
        let face = try roundFace(#require(build(base + [h]).body("a")), hole: true)
        let (before, after, _) = try made(base + [h], shape(.teardrop, face))
        // The point over a circle: a square's corner less a quarter circle, r²(1 - π/4).
        let more = 64 * (1 - Double.pi / 4) * 40
        #expect(abs(before.volume - after.volume - more) < 0.5, "\(before.volume - after.volume), not \(more)")
        let tip = 15 + 8 * 2.0.squareRoot()
        let top = after.edgeNames.compactMap { try? after.edgeEnds($0) }.filter { abs($0.start.y) < 0.01 && abs($0.end.y) < 0.01 }.map(\.start.z).max()
        #expect(abs((top ?? 0) - tip) < 0.01, "the point is up")
    }

    @Test func aTeardropIsRefusedOnAnUprightHoleAndAShaft() throws {
        let base = [box(40, 40, 30)], h = try hole(16, in: "a.top", at: SIMD3(0, 0, 30), of: base)
        #expect(refusal(base + [h], shape(.teardrop, try roundFace(#require(build(base + [h]).body("a")), hole: true))).contains("points up"))
        #expect(refusal([rod(20, 30)], shape(.teardrop, try roundFace(#require(build([rod(20, 30)]).body("a")), hole: false))).contains("round hole"))
    }

    @Test func aBridgeLayerClosesTheSmallHoleOverTheLedge() throws {
        let base = [box(40, 40, 20)]
        // Upside down: the wide part is at the bottom.
        let h = try hole(3.4, in: "a.bottom", at: .zero, of: base) { $0.kind = .counterbore; $0.headDiameter = "6.5 mm"; $0.headDepth = "4 mm" }
        let body = try #require(build(base + [h]).body("a"))
        let ledge = try #require(body.faceNames.first { n in (try? body.faceFrame(n)).map { abs($0.origin.z - 4) < 0.01 } ?? false && body.faceOpening(n) > 0 })
        let (before, after, _) = try made(base + [h], shape(.bridge, ledge) { $0.depth = "0.2 mm" })
        #expect(abs(after.volume - before.volume - .pi * 1.7 * 1.7 * 0.2) < 0.02)
        #expect(refusal([box(40, 40, 20)], shape(.bridge, "a.top") { $0.depth = "0.2 mm" }).contains("ledge"))
    }

    @Test func gripGroovesGoRoundAShaftAndAcrossAFace() throws {
        let sizes: (inout PrintShapeFeature) -> Void = { $0.gap = "2 mm"; $0.depth = "0.6 mm"; $0.margin = "2 mm" }
        let side = try roundFace(#require(build([rod(20, 30)]).body("a")), hole: false)
        let round = try made([rod(20, 30)], shape(.grip, side, sizes))
        let grooves = 31.0  // 20π / 2
        #expect(abs(round.before.volume - round.after.volume - grooves * 0.36 * 26) < grooves * 26 * 0.03, "\(round.before.volume - round.after.volume)")
        let flat = try made([box(40, 30, 10)], shape(.grip, "a.top", sizes))
        #expect(abs(flat.before.volume - flat.after.volume - 18 * 0.36 * 26) < 1, "\((flat.before.volume - flat.after.volume) / 0.36 / 26) grooves")
        #expect(refusal([box(40, 30, 10)], shape(.grip, "a.top") { $0.gap = "1 mm"; $0.depth = "0.6 mm" }).contains("run into each other"))
    }

    @Test func aHoneycombKeepsItsEdgeSolidAndGoesThrough() throws {
        let (before, after, _) = try made([box(60, 40, 3)], shape(.honeycomb, "a.top") { $0.size = "8 mm"; $0.gap = "1.6 mm"; $0.margin = "3 mm"; $0.depth = "3 mm" })
        let one = 64 * 3.0.squareRoot() / 2 * 3, count = (before.volume - after.volume) / one
        #expect(abs(count - count.rounded()) < 1e-3 && count.rounded() == 13, "\(count): rows of 4, 5 and 4 whole holes")
        #expect(after.faceNames.count == 6 + 6 * Int(count.rounded()), "clean holes right through")
        let box = try #require(after.bounds)
        #expect(simd_length(box.max - box.min - SIMD3(60, 40, 3)) < 1e-6)
        // Round a hole that is there already.
        let base = [self.box(60, 40, 3)], h = try hole(10, in: "a.top", at: SIMD3(0, 0, 3), of: base)
        let round = try made(base + [h], shape(.honeycomb, "a.top") { $0.size = "6 mm"; $0.gap = "1.6 mm"; $0.margin = "2 mm"; $0.depth = "3 mm" })
        let left = (round.before.volume - round.after.volume) / (36 * 3.0.squareRoot() / 2 * 3)
        #expect(abs(left - left.rounded()) < 1e-3 && left >= 10, "\(left)")
        #expect(refusal([self.box(10, 10, 3)], shape(.honeycomb, "a.top") { $0.size = "8 mm"; $0.gap = "1.6 mm"; $0.margin = "3 mm"; $0.depth = "3 mm" }).contains("no hole fits"))
    }

    @Test func aLatticeIsWholeTrianglesWithStrutsBetween() throws {
        let sizes: (inout PrintShapeFeature) -> Void = { $0.size = "10 mm"; $0.gap = "1.6 mm"; $0.margin = "3 mm"; $0.depth = "3 mm" }
        let (before, after, _) = try made([box(60, 40, 3)], shape(.lattice, "a.top", sizes))
        let one = 100 * 3.0.squareRoot() / 4 * 3, count = (before.volume - after.volume) / one
        #expect(abs(count - count.rounded()) < 1e-3 && count.rounded() >= 12, "\(count)")
        #expect(after.faceNames.count == 6 + 3 * Int(count.rounded()), "none run into each other")
        let base = [self.box(60, 40, 3)], h = try hole(4, in: "a.top", at: SIMD3(0, 0, 3), of: base)
        let round = try made(base + [h], shape(.lattice, "a.top", sizes))
        #expect((round.before.volume - round.after.volume) / one < count - 0.5, "the hole keeps its solid ring")
    }

    @Test func aLivingHingeLeavesAThinStrip() throws {
        let (before, after, _) = try made([box(60, 40, 3)], shape(.livingHinge, "a.top", half: (30, 20)) { $0.size = "4 mm"; $0.depth = "0.6 mm" })
        #expect(abs(before.volume - after.volume - 4 * 40 * 2.4) < 0.01)
        let turned = try made([box(60, 40, 3)], shape(.livingHinge, "a.top") { $0.size = "4 mm"; $0.depth = "0.6 mm"; $0.turned = true })
        #expect(abs(turned.before.volume - turned.after.volume - 4 * 60 * 2.4) < 0.01)
        #expect(refusal([box(60, 40, 0.6)], shape(.livingHinge, "a.top") { $0.size = "4 mm"; $0.depth = "0.6 mm" }).contains("thinner"))
    }

    @Test func aBallFitsItsSocketAndIsHeldInIt() throws {
        let ball = try made([box(30, 30, 5)], shape(.ball, "a.top") { $0.size = "12 mm"; $0.depth = "3 mm" })
        #expect(abs(try #require(ball.after.bounds).max.z - (5 + 3 + 4.8 + 6)) < 1e-3)
        let socket = try made([box(30, 30, 5)], shape(.socket, "a.top") { $0.size = "12 mm"; $0.gap = "0.2 mm"; $0.depth = "2 mm" })
        // The ball's middle in the socket: its wall and the hollow's half over the plate.
        let middle = SIMD3(0, 0, 5 + 2 + 6.2)
        func sphere(_ d: Double, at z: Double) throws -> KBody {
            let s = try KBody.primitive(.sphere(diameter: d), on: .xy, featureID: "t"), b = try #require(s.bounds)
            return try s.translated(SIMD3(0, 0, z) - (b.min + b.max) / 2)
        }
        #expect(try socket.after.boolean(sphere(12, at: middle.z), SK_COMMON).volume < 1e-3, "it has room")
        #expect(try socket.after.boolean(sphere(12, at: middle.z + 3), SK_COMMON).volume > 0.5, "and doesn't fall out")
        #expect(refusal([box(30, 30, 5)], shape(.ball, "a.top") { $0.size = "12 mm"; $0.depth = "3 mm"; $0.u = "2 mm" }).contains("over the edge"))
    }

    @Test func aBuriedNutSitsUnderItsCoverAndSaysWhereToPause() throws {
        let base = [box(30, 30, 20)], h = try hole(3.4, in: "a.top", at: SIMD3(0, 0, 20), of: base)
        let wall = try roundFace(#require(build(base + [h]).body("a")), hole: true)
        let nut = shape(.nutPocket, wall) { $0.size = "5.9 mm"; $0.gap = "2.6 mm"; $0.depth = "5 mm"; $0.screw = "M3" }
        let (before, after, r) = try made(base + [h], nut)
        #expect(abs(before.volume - after.volume - (5.9 * 5.9 * 3.0.squareRoot() / 2 - .pi * 1.7 * 1.7) * 2.6) < 0.05)
        let pauses = Regenerator.nutPauses(in: CADDocument(features: base + [h, nut]), r)
        #expect(pauses.count == 1 && pauses[0].screw == "M3")
        #expect(simd_distance(try #require(pauses.first).roof, SIMD3(0, 0, 15)) < 1e-6)
        #expect(refusal(base + [h], shape(.nutPocket, wall) { $0.size = "40 mm"; $0.gap = "2.6 mm"; $0.depth = "5 mm" }).contains("side of the part"))
        #expect(refusal(base + [h], shape(.nutPocket, wall) { $0.size = "5.9 mm"; $0.gap = "2.6 mm"; $0.depth = "18 mm" }).contains("too little"))
    }

    @Test func theSizesFollowParametersAndAreSaved() throws {
        var s = PrintShapeFeature(style: .grip, face: FaceRef(body: "a", face: "a.top"), depth: "Old", gap: "2 * Old", margin: "1 mm")
        var kind = Feature.Kind.printShape(s)
        kind.mapExpressions { $0.replacingOccurrences(of: "Old", with: "New") }
        guard case .printShape(let changed) = kind else { Issue.record("another kind"); return }
        #expect(changed.depth == "New" && changed.gap == "2 * New" && changed.margin == "1 mm")
        s.screw = "M3"
        #expect(try JSONDecoder().decode(PrintShapeFeature.self, from: JSONEncoder().encode(s)) == s)
    }
}

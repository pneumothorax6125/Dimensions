// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd
import Testing
@testable import CADKernel

/// A sketch put on another face or plane: where the drawing lands, which way the steps made from it go, what can't be picked.
@Suite struct SketchReplaneTests {
    private func top(_ body: FeatureID) -> PlaneRef { .face(FaceRef(body: body, face: "\(body).top")) }
    private func side(_ body: FeatureID, _ name: String) -> PlaneRef { .face(FaceRef(body: body, face: "\(body).\(name)")) }

    /// A Ø6 circle held by its sizes, 4 to the right of the sketch's zero point and 2 above it.
    private var circle: Sketch {
        var s = Sketch()
        let c = s.addPoint(4, 2, id: "c")
        s.addCircle(center: c, radius: 3, id: "ring")
        s.dimension(.horizontalDistance("origin", c), "4 mm")
        s.dimension(.verticalDistance("origin", c), "2 mm")
        s.dimension(.radius("ring"), "3 mm")
        return s
    }

    /// Two boxes side by side ("a" 60 × 40 × 10 about the origin, "c" 30 × 30 × 20 at x 100), and a circle on a plane with a step made from it.
    private func part(on plane: PlaneRef, _ operation: BodyOperation = .join, flipped: Bool = false, target: FeatureID? = "a",
                      sketch: Sketch? = nil, extra: [Feature] = []) -> CADDocument {
        var d = CADDocument()
        let profile = ProfileRef(curves: ["ring"], hintU: 4, hintV: 2)
        d.features = [
            Feature(id: "a", name: "Plate", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "10 mm"))),
            Feature(id: "c", name: "Block", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "100 mm", width: "30 mm", length: "30 mm", height: "20 mm"))),
        ] + extra + [
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: plane, sketch: sketch ?? circle))),
            Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk", profiles: [profile], extent: .distance("5 mm"), flipped: flipped,
                                                                       operation: operation, target: target))),
        ]
        return d
    }

    private func drawn(_ d: CADDocument) throws -> SketchReplane.Drawn {
        guard case .sketch(let sf)? = d.features.first(where: { $0.id == "sk" })?.kind else { throw SketchReplane.Refusal.missing }
        return SketchReplane.Drawn(plane: sf.plane, built: try #require(Regenerator.regenerate(d).sketches["sk"]))
    }

    /// Where the circle's middle is in the part.
    private func middle(_ r: RegenResult) throws -> SIMD3<Double> {
        let sk = try #require(r.sketches["sk"], "\(r.errors)"), c = try #require(sk.solved.point("c"))
        return sk.frame.point(c.x, c.y)
    }

    private func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool { simd_length(a - b) < 1e-6 }
    private func volume(_ r: RegenResult, _ body: FeatureID) throws -> Double { try #require(r.body(body)).volume }
    private let disc = Double.pi * 9 * 5

    // MARK: where it lands

    /// The same drawing on a turned face: its middle on the middle of the face, upright, with its own sizes.
    @Test func onATurnedFaceItLandsInTheMiddle() throws {
        let d = part(on: top("a"))
        let moved = try SketchReplane.move("sk", to: side("c", "front"), in: d)
        let r = Regenerator.regenerate(moved.document)
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(near(try middle(r), SIMD3(100, -15, 10)))
        let frame = try #require(r.sketches["sk"]?.frame)
        #expect(near(frame.normal, SIMD3(0, -1, 0)) && near(frame.xAxis, SIMD3(1, 0, 0)) && near(frame.yAxis, SIMD3(0, 0, 1)))
        guard case .sketch(let before) = d.features[2].kind, case .sketch(let after) = moved.document.features[2].kind else { return }
        #expect(before.sketch.dimensions == after.sketch.dimensions && before.sketch.constraints == after.sketch.constraints)
        #expect(moved.lost.isEmpty)
    }

    /// On a face that looks the same way it stays where it was, straight above or below, when there is face there.
    @Test func onAFaceThatLooksTheSameWayItStaysWhereItWas() throws {
        let was = try middle(Regenerator.regenerate(part(on: top("a"))))
        let shelf = Feature(id: "s", name: "Shelf", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "\(was.x + 5) mm", v: "\(was.y - 3) mm",
                                                                                 width: "20 mm", length: "20 mm", height: "30 mm")))
        let d = part(on: top("a"), extra: [shelf])
        let r = Regenerator.regenerate(try SketchReplane.move("sk", to: top("s"), in: d).document)
        #expect(near(try middle(r), SIMD3(was.x, was.y, 30)))
        // The block stands beside it: nothing to stay on, so the middle.
        let far = Regenerator.regenerate(try SketchReplane.move("sk", to: top("c"), in: d).document)
        #expect(near(try middle(far), SIMD3(100, 0, 20)))
    }

    @Test func fromOnePlaneToAnotherItKeepsItsNumbers() throws {
        let r = Regenerator.regenerate(try SketchReplane.move("sk", to: .xz, in: part(on: .xy, .newBody)).document)
        #expect(near(try middle(r), SIMD3(4, 0, 2)))
    }

    /// The body is gone, and nothing is known of where it was: the middle of what is left, on the plane that was picked.
    @Test func withoutItsBodyItGoesToAPlane() throws {
        var d = part(on: side("a", "front"))
        let before = try drawn(d)
        d.features.removeFirst()
        #expect(Regenerator.regenerate(d).errors["sk"] == "the body this sketch is on is missing")
        for known in [nil, before] {
            let r = Regenerator.regenerate(try SketchReplane.move("sk", to: .xy, in: d, drawn: known).document)
            #expect(r.errors.isEmpty, "\(r.errors)")
            #expect(near(try middle(r), SIMD3(100, 0, 0)))
        }
    }

    /// The face it was on is gone and it was built before: the new face looks the same way, so the drawing stays put.
    @Test func aBrokenOneStaysWhereItWasLastBuilt() throws {
        var d = part(on: top("a"))
        let before = try drawn(d), was = try middle(Regenerator.regenerate(d))
        guard case .sketch(var sf) = d.features[2].kind else { return }
        sf.plane = .face(FaceRef(body: "a", face: "a.gone"))
        d.features[2].kind = .sketch(sf)
        let known = SketchReplane.Drawn(plane: sf.plane, built: before.built)
        let r = Regenerator.regenerate(try SketchReplane.move("sk", to: top("a"), in: d, drawn: known).document)
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(near(try middle(r), was))
        #expect(abs(try volume(r, "a") - (24000 + disc)) < 1e-3)
    }

    // MARK: the steps made from it

    @Test func aJoinStandsOnTheNewFaceAndACutGoesIntoIt() throws {
        for (operation, flipped, change) in [(BodyOperation.join, false, disc), (.cut, true, -disc)] {
            let d = part(on: top("a"), operation, flipped: flipped)
            for target in [side("c", "front"), top("c"), side("c", "left")] {
                let r = Regenerator.regenerate(try SketchReplane.move("sk", to: target, in: d).document)
                #expect(r.errors.isEmpty && r.idleCuts.isEmpty, "\(r.errors)")
                #expect(abs(try volume(r, "a") - 24000) < 1e-3)
                #expect(abs(try volume(r, "c") - (18000 + change)) < 1e-3, "\(operation) on \(target)")
            }
        }
    }

    /// Drawn on the floor a cut goes up into the part. On a face it has to go in, and back on the floor up again.
    @Test func aCutTurnsRoundBetweenAPlaneAndAFace() throws {
        let floor = part(on: .xy, .cut)
        #expect(abs(try volume(Regenerator.regenerate(floor), "a") - (24000 - disc)) < 1e-3)
        let onFace = try SketchReplane.move("sk", to: top("a"), in: floor).document
        let r = Regenerator.regenerate(onFace)
        #expect(r.idleCuts.isEmpty)
        #expect(abs(try volume(r, "a") - (24000 - disc)) < 1e-3)
        let back = Regenerator.regenerate(try SketchReplane.move("sk", to: .xy, in: onFace).document)
        #expect(back.idleCuts.isEmpty)
        #expect(abs(try volume(back, "a") - (24000 - disc)) < 1e-3)
    }

    /// A step told to work on the bodies that are gone works on the one the sketch is on now.
    @Test func aStepFollowsToTheNewBody() throws {
        var d = part(on: top("a"))
        guard case .extrude(var e) = d.features[3].kind else { return }
        e.targets = ["a"]
        d.features[3].kind = .extrude(e)
        d.features.removeFirst()
        let r = Regenerator.regenerate(try SketchReplane.move("sk", to: top("c"), in: d).document)
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(abs(try volume(r, "c") - (18000 + disc)) < 1e-3)
    }

    // MARK: edges brought in

    /// The circle's middle held on a line brought in from the top of the plate's front.
    private func withEdge() throws -> CADDocument {
        let r = Regenerator.regenerate(part(on: top("a")))
        let frame = try #require(r.sketches["sk"]?.frame)
        let name = try #require(r.body("a")?.edgeNames.first { $0.contains("a.top") && $0.contains("a.front") })
        let ends = try #require(r.body("a")).edgeEnds(name)
        func uv(_ p: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(p - frame.origin, frame.xAxis), simd_dot(p - frame.origin, frame.yAxis)) }
        var s = Sketch()
        let brought = s.project(ModelSnap(edge: EdgeRef(body: "a", edge: name), start: uv(ends.start), end: uv(ends.end)))
        let mid = (uv(ends.start) + uv(ends.end)) / 2
        let c = s.addPoint(mid.x, mid.y + 10, id: "c")
        s.addCircle(center: c, radius: 3, id: "ring")
        s.dimension(.pointLineDistance(point: c, line: brought.line), "10 mm")
        s.dimension(.radius("ring"), "3 mm")
        return part(on: top("a"), sketch: s)
    }

    @Test func edgesThatCannotFollowStayAsPlainLinesAndAreNamed() throws {
        var d = try withEdge()
        let known = try drawn(d), builtLine = try #require(known.built.solved.projections.first)
        d.features.removeFirst()
        let moved = try SketchReplane.move("sk", to: top("c"), in: d, drawn: known)
        #expect(moved.lost.map(\.edge.body) == ["a"])
        let r = Regenerator.regenerate(moved.document)
        #expect(r.errors.isEmpty, "\(r.errors)")
        let solved = try #require(r.sketches["sk"]?.solved)
        #expect(solved.projections.isEmpty)
        #expect(solved.curve(builtLine.line)?.construction == true, "the line is still there")
        #expect(solved.point("c") == known.built.solved.point("c"), "and the drawing as it was")
        #expect(near(try middle(r), SIMD3(100, 0, 20)))
    }

    /// On a face over the old one, an edge that is still there is still followed.
    @Test func edgesThatAreStillThereStayFollowed() throws {
        var d = try withEdge()
        let was = try middle(Regenerator.regenerate(d))
        d.features.insert(Feature(id: "s", name: "Shelf", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "60 mm", length: "40 mm", height: "30 mm"))), at: 2)
        let moved = try SketchReplane.move("sk", to: top("s"), in: d)
        #expect(moved.lost.isEmpty)
        var r = Regenerator.regenerate(moved.document)
        #expect(near(try middle(r), SIMD3(was.x, was.y, 30)))
        var wider = moved.document
        guard case .primitive(var box) = wider.features[0].kind else { return }
        box.length = "50 mm"  // the front edge comes 5 mm forward
        wider.features[0].kind = .primitive(box)
        r = Regenerator.regenerate(wider)
        #expect(near(try middle(r), SIMD3(was.x, was.y - 5, 30)))
    }

    // MARK: what can't be picked

    @Test func whatComesLaterOrIsRoundIsRefused() throws {
        var d = part(on: top("a"), .newBody, target: nil, extra: [
            Feature(id: "r", name: "Rod", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "-80 mm", height: "20 mm", diameter: "10 mm")))])
        d.features += [Feature(id: "late", name: "Late Box", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "200 mm"))),
                       Feature(id: "p", name: "Plane1", .plane(PlaneFeature(base: .xy, offset: "50 mm")))]
        let r = Regenerator.regenerate(d)
        let end = try #require(r.body("e")?.faceNames.first { $0.contains("end") })
        #expect(throws: SketchReplane.Refusal.notFlat) { try SketchReplane.move("sk", to: side("r", "side"), in: d) }
        #expect(throws: SketchReplane.Refusal.later("late")) { try SketchReplane.move("sk", to: top("late"), in: d) }
        #expect(throws: SketchReplane.Refusal.later("p")) { try SketchReplane.move("sk", to: .plane("p"), in: d) }
        #expect(throws: SketchReplane.Refusal.madeFromSketch("e")) {
            try SketchReplane.move("sk", to: .face(FaceRef(body: "e", face: end)), in: d)
        }
    }

    /// A face the sketch's own step put on an earlier body has that step's name in it.
    @Test func aFaceItsOwnStepMadeIsRefused() throws {
        let d = part(on: top("a"))
        let r = Regenerator.regenerate(d)
        let end = try #require(r.body("a")?.faceNames.first { $0.hasPrefix("e.") && $0.contains("end") }, "\(r.body("a")?.faceNames ?? [])")
        #expect(throws: SketchReplane.Refusal.madeFromSketch("e")) {
            try SketchReplane.move("sk", to: .face(FaceRef(body: "a", face: end)), in: d)
        }
    }
}

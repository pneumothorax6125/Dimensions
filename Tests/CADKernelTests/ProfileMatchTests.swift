// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

/// Sketch edits that change the curves around a profile don't break what's built from it.
@Suite struct ProfileMatchTests {
    /// A 40 × 20 rectangle extruded 5 mm, its profile picked in the middle.
    private func plate() throws -> (CADDocument, rect: (lines: [EntityID], corners: [EntityID])) {
        var s = Sketch()
        let r = s.addRectangle(0, 0, 40, 20)
        var d = CADDocument()
        d.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))]
        let region = try #require(Regenerator.regenerate(d).sketches["sk"]?.regions.first)
        d.features.append(Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk",
            profiles: [ProfileRef(curves: region.tags.split(separator: ",").map(String.init), hintU: 20, hintV: 10)],
            extent: .distance("5 mm")))))
        return (d, r)
    }

    private func edit(_ d: inout CADDocument, _ change: (inout Sketch) -> Void) {
        guard case .sketch(var sf) = d.features[0].kind else { return }
        change(&sf.sketch)
        _ = SketchSolver.solve(&sf.sketch, dimensionValues: [:])
        d.features[0].kind = .sketch(sf)
    }

    @Test func roundingACornerKeepsTheExtrude() throws {
        var (d, r) = try plate()
        edit(&d) { _ = $0.filletCorner(r.corners[2], radius: 4, expression: "4 mm") }
        let result = Regenerator.regenerate(d)
        #expect(result.errors.isEmpty, "\(result.errors)")
        let expected = (800 - (16 - .pi * 4)) * 5.0  // one corner rounded off
        #expect(abs(try #require(result.body("e")).volume - expected) < 1e-3)
    }

    @Test func redrawingTheShapeKeepsTheExtrude() throws {
        var (d, r) = try plate()
        edit(&d) { s in
            s.delete(Set(r.lines))  // every curve gone: nothing of the old profile's curves is left
            s.addRectangle(-5, -5, 30, 30)
        }
        let result = Regenerator.regenerate(d)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(abs(try #require(result.body("e")).volume - 35 * 35 * 5) < 1e-6, "the new shape around the picked point")
    }

    @Test func aMovedShapeIsFoundByItsCurves() throws {
        var (d, r) = try plate()
        edit(&d) { s in
            for p in r.corners { if let i = s.points.firstIndex(where: { $0.id == p }) { s.points[i].x += 100 } }
            _ = s.filletCorner(r.corners[0], radius: 2, expression: "2 mm")  // and not the same curves either
        }
        let result = Regenerator.regenerate(d)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect((result.body("e")?.bounds?.min.x ?? 0) > 99)
    }

    /// Walls: an outline drawn inside the plate covers the picked point. The step stays on what still has the plate's own outline.
    @Test func anOutlineDrawnInsideLeavesTheStepOnTheRim() throws {
        var (d, _) = try plate()
        edit(&d) { $0.addRectangle(2, 2, 38, 18) }
        let result = Regenerator.regenerate(d)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(abs(try #require(result.body("e")).volume - (800 - 36 * 16) * 5) < 1e-6)
    }

    @Test func aLargeCircleDrawnInsideIsAHole() throws {
        var (d, _) = try plate()
        edit(&d) { s in
            let c = s.addPoint(20, 10)
            s.curves.append(SketchCurve(id: "cutout", .circle(center: c, radius: 8)))
        }
        let result = Regenerator.regenerate(d)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(abs(try #require(result.body("e")).volume - (800 - 64 * .pi) * 5) < 1e-3)
    }

    /// Of a disc in a plate, only the disc is extruded. A smaller circle drawn in it leaves two areas that have the disc's circle: the
    /// one inside it is meant, not the plate around it.
    @Test func aPickedDiscKeepsItsOwnSide() throws {
        var (d, _) = try plate()
        edit(&d) { s in s.curves.append(SketchCurve(id: "disc", .circle(center: s.addPoint(20, 10), radius: 8))) }
        let built = try #require(Regenerator.regenerate(d).sketches["sk"])
        let disc = try #require(built.regions.first { $0.tags == "disc" })
        guard case .extrude(var e) = d.features[1].kind else { return }
        e.profiles = [Regenerator.reference(to: disc, in: built)]
        d.features[1].kind = .extrude(e)
        edit(&d) { s in s.curves.append(SketchCurve(id: "bore", .circle(center: s.addPoint(20, 10), radius: 7))) }
        let result = Regenerator.regenerate(d)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(abs(try #require(result.body("e")).volume - (64 - 49) * .pi * 5) < 1e-3)
    }

    /// A line right through the plate leaves two areas with as much of its outline: the picked point says which.
    @Test func thePickedPointDecidesBetweenEqualHalves() throws {
        var (d, _) = try plate()
        edit(&d) { s in
            let a = s.addPoint(25, -5), b = s.addPoint(25, 25)
            s.curves.append(SketchCurve(id: "cut", .line(start: a, end: b)))
        }
        let result = Regenerator.regenerate(d)
        #expect(result.errors.isEmpty, "\(result.errors)")
        #expect(abs(try #require(result.body("e")).volume - 25 * 20 * 5) < 1e-6)
    }

    @Test func somethingUnrelatedStillFails() throws {
        var (d, r) = try plate()
        edit(&d) { s in
            s.delete(Set(r.lines))
            s.addRectangle(100, 100, 120, 120)
        }
        #expect(Regenerator.regenerate(d).errors["e"]?.contains("no longer exists") == true)
    }

    /// A Ø20 circle cut by a line down its middle, so both halves have the same curves. The halves in `pick` are extruded,
    /// and then the whole sketch moves 40 mm. `sides`: picked as today, or as in a file from before a reference knew its side.
    private func movedHalves(sides: Bool, _ pick: (KSketch.Region) -> Bool) throws -> CADDocument {
        var s = Sketch()
        let c = s.addPoint(0, 0), a = s.addPoint(0, -15), b = s.addPoint(0, 15)
        s.curves.append(SketchCurve(id: "round", .circle(center: c, radius: 10)))
        s.curves.append(SketchCurve(id: "line", .line(start: a, end: b)))
        var d = CADDocument()
        d.features = [Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s)))]
        let built = try #require(Regenerator.regenerate(d).sketches["sk"])
        #expect(built.regions.count == 2)
        let refs = built.regions.filter(pick).map { r in
            var ref = Regenerator.reference(to: r, in: built)
            if !sides { ref.sides = nil }
            return ref
        }
        d.features.append(Feature(id: "e", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk", profiles: refs, extent: .distance("1 mm")))))
        edit(&d) { s in for i in s.points.indices { s.points[i].x += 40 } }
        return d
    }

    /// A lamp head lost half of its joint, without a word, when the arm in front of it got longer.
    @Test(arguments: [true, false]) func bothHalvesOfACircleSurviveAMove(sides: Bool) throws {
        let r = Regenerator.regenerate(try movedHalves(sides: sides) { _ in true })
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(abs((r.body("e")?.volume ?? 0) - 100 * .pi) < 1e-3)
    }

    @Test func oneHalfStaysTheSameHalf() throws {
        let right = Regenerator.regenerate(try movedHalves(sides: true) { $0.sample.x > 0 }).body("e")?.bounds
        #expect(abs((right?.min.x ?? 0) - 40) < 1e-3 && abs((right?.max.x ?? 0) - 50) < 1e-3, "\(String(describing: right))")
        let left = Regenerator.regenerate(try movedHalves(sides: true) { $0.sample.x < 0 }).body("e")?.bounds
        #expect(abs((left?.min.x ?? 0) - 30) < 1e-3 && abs((left?.max.x ?? 0) - 40) < 1e-3, "\(String(describing: left))")
    }

    /// A file from before: what a reference means is written down while the sketch is still where it was picked.
    @Test func anOldReferenceLearnsItsSide() throws {
        var d = try movedHalves(sides: false) { $0.sample.x < 0 }
        edit(&d) { s in for i in s.points.indices { s.points[i].x -= 40 } }
        Regenerator.learnSides(&d, from: Regenerator.regenerate(d))
        edit(&d) { s in for i in s.points.indices { s.points[i].x += 40 } }
        let left = Regenerator.regenerate(d).body("e")?.bounds
        #expect(abs((left?.max.x ?? 0) - 40) < 1e-3, "\(String(describing: left))")
    }
}

// The spot that has to fit: the gap found there, the test piece cut out round it, and the parameter that is the gap.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
import simd
@testable import CADKernel

@Suite struct FitPieceTests {
    private let bed = SIMD3<Double>(180, 180, 180)

    private func box(_ id: String, on plane: PlaneRef = .xy, u: String = "0 mm", v: String = "0 mm", _ w: String, _ l: String, _ h: String, cut: String? = nil) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .box, plane: plane, u: u, v: v, width: w, length: l, height: h,
                                                              operation: cut == nil ? .newBody : .cut, target: cut)))
    }

    private func rod(_ id: String, u: String = "0 mm", _ d: String, _ h: String, cut: String? = nil) -> Feature {
        Feature(id: id, name: id, .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: u, height: h, diameter: d,
                                                              operation: cut == nil ? .newBody : .cut, target: cut)))
    }

    /// A peg in the hole of a plate much bigger than the fit.
    private func pegDoc(hole: String = "Peg + 2 * Clearance", at: String = "20 mm", _ more: [Parameter] = [Parameter("Clearance", "0.2 mm")]) -> CADDocument {
        CADDocument(parameters: [Parameter("Peg", "8 mm")] + more,
                    features: [box("plate", "120 mm", "80 mm", "10 mm"), rod("hole", u: "20 mm", hole, "11 mm", cut: "plate"), rod("peg", u: at, "Peg", "40 mm")])
    }

    /// A tile lying in a pocket of a block.
    private func tileDoc(pocket: String = "Tile + 2 * Clearance", tileAt: String = "0 mm", tileLong: String = "20 mm",
                         _ more: [Parameter] = [Parameter("Clearance", "0.2 mm")]) -> CADDocument {
        CADDocument(parameters: [Parameter("Tile", "20 mm")] + more,
                    features: [box("block", "140 mm", "140 mm", "20 mm"), Feature(id: "floor", name: "floor", .plane(PlaneFeature(base: .xy, offset: "15 mm"))),
                               box("pocket", on: .plane("floor"), pocket, tileLong + " + 0.4 mm", "6 mm", cut: "block"),
                               box("tile", on: .plane("floor"), u: tileAt, "Tile", tileLong, "5 mm")])
    }

    private func built(_ doc: CADDocument) throws -> RegenResult {
        let r = Regenerator.regenerate(doc)
        #expect(r.errors.isEmpty, "\(r.errors)")
        return r
    }

    /// The flat face of a body looking along `way`, the one nearest to `near` (mm along it).
    private func face(_ r: RegenResult, _ id: String, _ way: SIMD3<Double>, near: Double) throws -> String {
        let all = FitFinder.flats(of: try #require(r.body(id))).filter { simd_dot($0.normal, way) > 0.999 }
        return try #require(all.min { abs(simd_dot($0.point, way) - near) < abs(simd_dot($1.point, way) - near) }).name
    }

    private func round(_ r: RegenResult, _ id: String) throws -> String {
        let body = try #require(r.body(id))
        return try #require(body.faceNames.first { (try? body.measure(.face($0)).geometry) == .cylinder })
    }

    private func gap(_ r: RegenResult, _ id: String, _ face: String) throws -> FitGap? {
        FitFinder.gap(at: face, of: try #require(r.body(id)), others: r.bodies.filter { $0.id != id }.map { ($0.id, $0.body) })
    }

    private func isMM(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-4 } ?? false }

    // MARK: the gap

    @Test func aPegInAHoleHasHalfTheDifferenceOnEachSide() throws {
        for at in ["20 mm", "20.15 mm"] {  // wherever the peg was drawn in it
            let r = try built(pegDoc(at: at))
            let hole = try #require(try gap(r, "plate", round(r, "plate"))), peg = try #require(try gap(r, "peg", round(r, "peg")))
            #expect(hole.other == "peg" && hole.side == .opening && hole.isRound && isMM(hole.each, 0.2))
            #expect(peg.other == "plate" && peg.side == .insert && isMM(peg.each, 0.2))
        }
        let far = try built(pegDoc(at: "-40 mm"))
        #expect(try gap(far, "plate", round(far, "plate")) == nil, "nothing goes in there")
    }

    @Test func aTileDrawnAgainstOneWallStillHasHalfTheRoom() throws {
        for at in ["0 mm", "0.2 mm", "-0.1 mm"] {
            let r = try built(tileDoc(tileAt: at))
            let wall = try gap(r, "block", face(r, "block", SIMD3(1, 0, 0), near: -10)), side = try gap(r, "tile", face(r, "tile", SIMD3(1, 0, 0), near: 10))
            #expect(isMM(wall?.each, 0.2) && wall?.side == .opening && wall?.across != nil, "\(String(describing: wall))")
            #expect(isMM(side?.each, 0.2) && side?.side == .insert && side?.other == "block", "\(String(describing: side))")
        }
    }

    @Test func theFloorItLiesOnIsNoFit() throws {
        let r = try built(tileDoc())
        #expect(try gap(r, "block", face(r, "block", SIMD3(0, 0, 1), near: 15))?.onlyRests == true)
        #expect(try gap(r, "block", face(r, "block", SIMD3(1, 0, 0), near: -10))?.onlyRests == false)
    }

    // MARK: the piece

    /// Sound, on the bed, and standing on something flat.
    private func check(_ piece: KBody, _ label: String) throws -> SIMD3<Double> {
        let b = try #require(PrintLayout.tightBounds(piece))
        #expect(piece.isValid && piece.volume > 1, "\(label)")
        #expect(try piece.splitIntoParts(featureID: "x").count == 1, "\(label): in one piece")
        #expect(abs(b.min.z) < 1e-6, "\(label): on the bed")
        let bottom = try #require(FitPiece.bottom(of: piece), "\(label): a flat bottom")
        #expect(try piece.measure(.face(bottom)).size > 10, "\(label)")
        return b.max - b.min
    }

    @Test func aPegAndItsHoleAreCutOutSmall() throws {
        let r = try built(pegDoc()), wall = try round(r, "plate")
        let own = FitPiece.Side(body: try #require(r.body("plate"))), other = FitPiece.Side(body: try #require(r.body("peg")))
        let whole = own.body.volume
        let pieces = try FitPiece.cut(own, face: wall, at: SIMD3(repeating: 0.5), gap: try gap(r, "plate", wall), other: other, printsOther: true, bed: bed)
        try #require(pieces.count == 2)
        let a = try check(pieces[0], "hole"), b = try check(pieces[1], "peg")
        #expect(a.x < 15 && a.y < 15 && a.z <= 16, "\(a)")
        #expect(b.x < 9 && b.y < 9 && b.z <= 20, "\(b)")
        #expect(pieces[0].volume + pieces[1].volume < 0.03 * whole)
        // The fit itself is in it, at the sizes it has in the part.
        let hole = try pieces[0].faceCylinder(wall), peg = try pieces[1].faceCylinder(try round(r, "peg"))
        #expect(hole.isHole && isMM(hole.radius, 4.2) && !peg.isHole && isMM(peg.radius, 4))
        #expect(FitFinder.share(pieces[0], wall, hole) > 0.99)
        // Beside each other, not in each other.
        let x = try #require(PrintLayout.tightBounds(pieces[0])), y = try #require(PrintLayout.tightBounds(pieces[1]))
        #expect(y.min.x > x.max.x + 5)
        #expect(own.body.volume == whole)
    }

    @Test func aTileAndItsPocketAreCutOutWithBothWalls() throws {
        let r = try built(tileDoc()), wall = try face(r, "block", SIMD3(1, 0, 0), near: -10)
        let found = try gap(r, "block", wall)
        let pieces = try FitPiece.cut(.init(body: try #require(r.body("block"))), face: wall, at: SIMD3(repeating: 0.5), gap: found,
                                      other: .init(body: try #require(r.body("tile"))), printsOther: true, bed: bed)
        try #require(pieces.count == 2)
        let a = try check(pieces[0], "pocket"), b = try check(pieces[1], "tile")
        #expect(a.x < 27 && a.y < 27 && a.z < 12 && b.x < 20.01 && b.z < 8, "\(a) \(b)")
        let across = try #require(found?.across?.own)
        #expect(pieces[0].hasFace(wall) && pieces[0].hasFace(across))
    }

    /// Clicked near one end of a 100 mm long slot: only a stretch round the click is printed.
    @Test func aLongFitIsShortened() throws {
        let r = try built(tileDoc(tileLong: "100 mm")), wall = try face(r, "block", SIMD3(1, 0, 0), near: -10)
        let pieces = try FitPiece.cut(.init(body: try #require(r.body("block"))), face: wall, at: SIMD3(0.5, 0.9, 0.5), gap: try gap(r, "block", wall),
                                      other: .init(body: try #require(r.body("tile"))), printsOther: true, bed: bed)
        for (p, label) in zip(pieces, ["slot", "tile"]) { #expect(try check(p, label).y < 32) }
        #expect(pieces.count == 2)
    }

    /// Printed on its side, the hole lies down: so it does in the test piece.
    @Test func thePieceStandsTheWayTheBodyPrints() throws {
        let r = try built(pegDoc()), wall = try round(r, "plate"), body = try #require(r.body("plate"))
        let laid = try PrintLayout.laid(body, bed: bed, down: SIMD3(1, 0, 0))
        let pieces = try FitPiece.cut(.init(body: body, pose: laid.pose), face: wall, at: SIMD3(repeating: 0.5), gap: nil, other: nil, printsOther: false, bed: bed)
        try #require(pieces.count == 1)
        _ = try check(pieces[0], "lying hole")
        let axis = try pieces[0].faceCylinder(wall).direction
        #expect(abs(axis.z) < 1e-6)
    }

    /// The pencil is not printed, only the hole for it.
    @Test func aRealThingIsNotInTheTestPiece() throws {
        let r = try built(pegDoc()), wall = try round(r, "plate")
        let pieces = try FitPiece.cut(.init(body: try #require(r.body("plate"))), face: wall, at: SIMD3(repeating: 0.5), gap: try gap(r, "plate", wall),
                                      other: .init(body: try #require(r.body("peg"))), printsOther: false, bed: bed)
        #expect(pieces.count == 1)
    }

    /// With nothing in the pocket the whole of it is taken, not just the wall that was clicked.
    @Test func anEmptyPocketIsCutOutWhole() throws {
        var doc = tileDoc()
        doc.features.removeLast()
        let r = try built(doc), wall = try face(r, "block", SIMD3(1, 0, 0), near: -10)
        #expect(try gap(r, "block", wall) == nil)
        let pieces = try FitPiece.cut(.init(body: try #require(r.body("block"))), face: wall, at: SIMD3(repeating: 0.5), gap: nil, other: nil, printsOther: false, bed: bed)
        let size = try check(try #require(pieces.first), "pocket")
        #expect(size.x > 23 && size.x < 27)
    }

    // MARK: the parameter

    private func remedy(_ doc: CADDocument, _ id: String, _ face: (RegenResult) throws -> String, to target: Double) throws -> FitFinder.Remedy {
        let r = try built(doc), f = try face(r)
        return FitFinder.remedy(in: doc, face: FaceRef(body: id, face: f), gap: try #require(try gap(r, id, f)), to: target)
    }

    @Test func theParameterThatIsTheGapIsFoundBothWays() throws {
        let hole = { (r: RegenResult) in try self.round(r, "plate") }, wall = { (r: RegenResult) in try self.face(r, "block", SIMD3(1, 0, 0), near: -10) }
        #expect(try remedy(pegDoc(), "plate", hole, to: 0.25) == .parameter(name: "Clearance", from: 0.2, to: 0.25, alsoChanges: []))
        #expect(try remedy(pegDoc(), "plate", hole, to: 0.15) == .parameter(name: "Clearance", from: 0.2, to: 0.15, alsoChanges: []))
        #expect(try remedy(tileDoc(), "block", wall, to: 0.25) == .parameter(name: "Clearance", from: 0.2, to: 0.25, alsoChanges: []))
        #expect(try remedy(pegDoc(), "peg", { try self.round($0, "peg") }, to: 0.25) == .parameter(name: "Clearance", from: 0.2, to: 0.25, alsoChanges: []))
        // One that is the room on both sides together.
        let both = pegDoc(hole: "Peg + Play", [Parameter("Play", "0.4 mm")])
        #expect(try remedy(both, "plate", hole, to: 0.25) == .parameter(name: "Play", from: 0.4, to: 0.5, alsoChanges: []))
    }

    @Test func whatElseTheParameterChangesIsSaid() throws {
        var doc = pegDoc()
        doc.features += [box("lid", u: "0 mm", v: "100 mm", "30 mm + Clearance", "10 mm", "5 mm"), box("foot", u: "0 mm", v: "-100 mm", "30 mm", "10 mm", "5 mm")]
        #expect(try remedy(doc, "plate", { try self.round($0, "plate") }, to: 0.25) == .parameter(name: "Clearance", from: 0.2, to: 0.25, alsoChanges: ["lid"]))
    }

    /// The hole's width moves its wall as well, but it is not the gap; and a number that happens to be 0.2 has nothing to do with it.
    @Test func noOtherParameterIsTakenForTheGap() throws {
        let hole = { (r: RegenResult) in try self.round(r, "plate") }
        #expect(try remedy(pegDoc(hole: "HoleWidth", [Parameter("HoleWidth", "8.4 mm")]), "plate", hole, to: 0.25) == .unclear)
        #expect(try remedy(pegDoc(hole: "8.4 mm", [Parameter("Layer", "0.2 mm")]), "plate", hole, to: 0.25) == .unclear)
        #expect(try remedy(pegDoc(hole: "Peg + 2 * (Clearance + Extra)", [Parameter("Clearance", "0.15 mm"), Parameter("Extra", "0.05 mm")]), "plate", hole, to: 0.25) == .unclear)
    }

    /// A gap worked out from the nozzle: neither the nozzle nor the formula is changed.
    @Test func aGapFromAFormulaIsLeftAlone() throws {
        let hole = { (r: RegenResult) in try self.round(r, "plate") }
        let nozzle = pegDoc([Parameter("Nozzle", "0.4 mm"), Parameter("Clearance", "Nozzle / 2")])
        #expect(try remedy(nozzle, "plate", hole, to: 0.25) == .several(["Nozzle", "Clearance"]))
        let formula = pegDoc([Parameter("Line", "0.5 mm"), Parameter("Clearance", "Line * 0.4")])
        #expect(try remedy(formula, "plate", hole, to: 0.25) == .worked("Clearance"))
    }
}

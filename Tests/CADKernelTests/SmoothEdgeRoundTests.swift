// What Fillet and Chamfer say no to: only edges with no corner, and for that reason.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel

@Suite struct SmoothEdgeRoundTests {
    /// A 40 mm block with one upright corner rounded by 5 mm: two smooth seams, where the round meets the flat sides.
    private func block(_ more: [Feature] = []) throws -> (document: CADDocument, body: KBody) {
        var s = Sketch()
        let r = s.addRectangle(-20, -20, 20, 20)
        var d = CADDocument()
        d.features = [
            Feature(id: "sk", name: "Sketch1", .sketch(SketchFeature(plane: .xy, sketch: s))),
            Feature(id: "b", name: "Extrude1", .extrude(ExtrudeFeature(sketch: "sk", profiles: [ProfileRef(curves: r.lines)], extent: .distance("20 mm")))),
        ]
        let sharp = try #require(Regenerator.regenerate(d).body("b"))
        let corner = try #require(sharp.edgeNames.first { !$0.contains("b.start") && !$0.contains("b.end") })
        d.features.append(Feature(id: "r", name: "Fillet1", .fillet(EdgeFeature(edges: [EdgeRef(body: "b", edge: corner)], size: "5 mm"))))
        let body = try #require(Regenerator.regenerate(d).body("b"))
        d.features += more
        return (d, body)
    }

    /// The edges named smooth are the ones a round has nothing to do at, and no others.
    @Test func smoothEdgesAreTheOnesNoRoundTakes() throws {
        let body = try block().body
        let smooth = Set(body.smoothEdges)
        #expect(smooth.count == 2)
        for (i, edge) in body.edgeNames.enumerated() {
            let made = try? body.fillet(edges: [edge], radius: 0.5, featureID: "t")
            #expect((made == nil) == smooth.contains(i), "\(edge)")
        }
    }

    @Test func aSmoothEdgeIsRefusedForWhatItIs() throws {
        let body = try block().body
        let seam = body.edgeNames[try #require(body.smoothEdges.first)]
        func why(_ make: () throws -> KBody) -> String {
            do { _ = try make(); return "made" } catch { return "\(error)" }
        }
        #expect(why { try body.fillet(edges: [seam], radius: 1, featureID: "t") }.contains("there is no corner at these edges"))
        #expect(why { try body.chamfer(edges: [seam], distance: 1, featureID: "t") }.contains("there is no corner at these edges"))
        #expect(why { try body.concaveFillet(edges: [seam], radius: 1, featureID: "t") }.contains("there is no corner at these edges"))
    }

    /// A side with a smooth seam among its edges is rounded all the same, inward too: that was refused for the seam.
    @Test(arguments: [false, true]) func aSideWithASeamIsRoundedAtItsCorners(inward: Bool) throws {
        let (d, body) = try block()
        let seam = body.edgeNames[try #require(body.smoothEdges.first)]
        let side = try #require(try body.edgeFaces(seam).first { !$0.contains("fillet") })
        var with = d
        with.features.append(Feature(id: "f", name: "Fillet2", .fillet(EdgeFeature(edges: [], faces: [FaceRef(body: "b", face: side)], size: "1 mm", concave: inward))))
        let r = Regenerator.regenerate(with)
        #expect(r.errors.isEmpty, "\(r.errors)")
        #expect(try #require(r.body("b")).volume < body.volume - 1)
    }
}

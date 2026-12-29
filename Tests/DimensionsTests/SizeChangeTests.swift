// One size of a real part is changed, and everything after it has to follow without breaking. The part is a computer mouse:
// a curved top and a bottom, both hollow, with screw posts and a lip where they meet.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import CADKernel
@testable import Dimensions

@Suite struct SizeChangeTests {
    static func mouse(_ sizes: [String: String] = [:]) throws -> CADDocument {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Parts/Mouse.dimensions")
        var doc = try CADDocument.decode(Data(contentsOf: file))
        for (name, size) in sizes {
            let at = try #require(doc.parameters.firstIndex { $0.name == name })
            doc.parameters[at].expression = size
        }
        return doc
    }

    /// At 120 mm the lip's side and the wall under it come out a hair apart, and joining them gave a solid with a flaw in it.
    @Test(arguments: ["110 mm", "115 mm", "117 mm", "120 mm", "125 mm"]) func aLongerMouseStaysSound(length: String) throws {
        let r = Regenerator.regenerate(try Self.mouse(["MouseLength": length]))
        #expect(r.errors.isEmpty, "\(r.errors)")
        for body in r.bodies { #expect(body.body.isValid, "\(body.id) at \(length)") }
        let bottom = try #require(r.body("mouse")).volume
        #expect(bottom > 20_000 && bottom < 26_000, "\(bottom)")
    }

    /// A Hollow under a rounded rim on a curved face gives the same shape as hollowing first and rounding both sides by hand.
    @Test(arguments: ["8 mm", "5 mm", "1.5 mm"]) func hollowingAfterRoundingIsTheSameAsBefore(round: String) throws {
        func build(_ order: [String]) throws -> RegenResult {
            var doc = try Self.mouse(["EdgeRound": round])
            doc.features = order.compactMap { id in doc.features.first { $0.id == id } }
            return Regenerator.regenerate(doc)
        }
        let start = ["plan_s", "mouse", "peak_p", "roof_s", "roof", "split_p", "halves"]
        let after = try build(start + ["rim_o", "sh_t"])
        #expect(after.errors.isEmpty, "\(after.errors)")
        let made = try #require(after.body("mouse~halves~1"))
        #expect(made.isValid)
        guard round != "1.5 mm" else { return }  // tighter than the wall: the inside corner stays sharp, as it would by hand
        let before = try build(start + ["sh_t", "rim_i", "rim_o"])
        #expect(before.errors.isEmpty, "\(before.errors)")
        #expect(abs(made.volume - (before.body("mouse~halves~1")?.volume ?? 0)) < 0.5)
    }

    /// The same with the rim rounded before the mouse is cut in two: each half still knows of the round, and one without it hollows too.
    @Test func aHalfOfARoundedBodyHollows() throws {
        func build(_ order: [String], roundWhole: Bool) throws -> RegenResult {
            var doc = try Self.mouse()
            let round = try #require(doc.features.firstIndex { $0.id == "rim_o" })
            if roundWhole, case .fillet(var f) = doc.features[round].kind {
                f.faces = f.faces.map { FaceRef(body: "mouse", face: $0.face) }
                f.edges = f.edges.map { EdgeRef(body: "mouse", edge: $0.edge) }
                doc.features[round].kind = .fillet(f)
            }
            doc.features = order.compactMap { id in doc.features.first { $0.id == id } }
            return Regenerator.regenerate(doc)
        }
        let start = ["plan_s", "mouse", "peak_p", "roof_s", "roof"]
        let whole = try build(start + ["rim_o", "split_p", "halves", "sh_b", "sh_t"], roundWhole: true)
        #expect(whole.errors.isEmpty, "\(whole.errors)")
        let half = try build(start + ["split_p", "halves", "sh_b", "rim_o", "sh_t"], roundWhole: false)
        #expect(half.errors.isEmpty, "\(half.errors)")
        for id in ["mouse", "mouse~halves~1"] {
            let made = try #require(whole.body(id)), known = try #require(half.body(id))
            #expect(made.isValid && abs(made.volume - known.volume) < 0.5, "\(id): \(made.volume) against \(known.volume)")
        }
    }
}

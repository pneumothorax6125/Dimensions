// Add Bolt as it is used: click, change it in the Inspector, save and open, and that nothing bought is ever printed.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
import simd
@testable import Dimensions

@Suite(.serialized) @MainActor struct AddBoltTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func block(_ height: String = "10 mm") -> Feature {
        Feature(id: "b", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "40 mm", length: "40 mm", height: height)))
    }

    private func hole(_ preset: String) throws -> Feature {
        var h = HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "20 mm", v: "20 mm")
        try #require(HolePreset.preset(preset)).apply(to: &h)
        return Feature(id: "h", name: "Hole1", .hole(h))
    }

    private func open(_ features: [Feature]) async throws -> DocumentModel {
        var d = CADDocument()
        d.features = features
        let model = DocumentModel(document: d)
        try await settle(model)
        return model
    }

    /// A click with Add Bolt straight down (or up) at a point of the plate; `pick`: what the viewport says is there.
    private func click(_ model: DocumentModel, x: Double, y: Double, up: Bool = false, on face: String?) async throws {
        model.run(.bolt)
        #expect(model.pendingTool == .bolt)
        model.clickRay = (SIMD3(x, y, up ? -50 : 100), SIMD3(0, 0, up ? 1 : -1))
        model.clickRayNext = (SIMD3(x + 0.01, y, up ? -50 : 100), SIMD3(0, 0, up ? 1 : -1))
        let pick = try face.map { name in
            let body = try #require(model.meshes.firstIndex { $0.id == "b" })
            return PickID(body: body, face: try #require(model.meshes[body].mesh.faceNames.firstIndex(of: name)))
        }
        model.click(pick, additive: false)
        try await settle(model)
    }

    private func bolt(_ model: DocumentModel) throws -> (id: FeatureID, bolt: BoltFeature) {
        try #require(model.document.features.lazy.compactMap { f in if case .bolt(let b) = f.kind { (f.id, b) } else { nil } }.first)
    }

    private func change(_ model: DocumentModel, _ id: FeatureID, _ edit: @escaping (inout BoltFeature) -> Void) async throws {
        model.updateFeature(id, "Change Bolt") { f in
            if case .bolt(var b) = f.kind { edit(&b); f.kind = .bolt(b) }
        }
        try await settle(model)
    }

    /// Tight unless it is set to turn, which is kept with the part; a part that never was set reads and writes as before.
    @Test func aBoltCanBeSetToTurn() async throws {
        let model = try await open([block()])
        try await click(model, x: 5, y: -5, on: "b.top")
        let (id, bolt) = try bolt(model)
        let undo = UndoManager()
        model.undoManager = undo
        #expect(bolt.turns == nil && model.document.turningBolt(id) == nil)
        #expect(!String(decoding: try JSONEncoder().encode(bolt), as: UTF8.self).contains("turns"), "nothing new in a file where it is tight")
        try await change(model, id) { $0.turns = true }
        #expect(model.document.turningBolt(id) == id && model.document.turningBolt("\(id)~nut~1") == id && model.document.turningBolt("b") == nil)
        let kept = try JSONDecoder().decode(BoltFeature.self, from: JSONEncoder().encode(try self.bolt(model).bolt))
        #expect(kept.turns == true)
        // A copy of it that a pattern makes turns too.
        var copied = model.document
        copied.features.append(Feature(id: "p", name: "Pattern1", .pattern(PatternFeature(kind: .linear, bodies: [id], operation: .newBody))))
        #expect(copied.turningBolt("p~\(id)~2") == id)
        undo.undo()
        #expect(try self.bolt(model).bolt.turns == nil)
    }

    @Test func aClickOnAFaceAddsABoltWithItsHole() async throws {
        let model = try await open([block()])
        let undo = UndoManager()
        model.undoManager = undo
        let whole = try #require(model.result?.body("b")).volume
        try await click(model, x: 5, y: -5, on: "b.top")
        let (id, bolt) = try bolt(model)
        #expect(model.pendingTool == nil && model.selectedFeature == id, "it is selected, to be changed in the Inspector")
        #expect(!bolt.inHole && bolt.size == "M3" && bolt.head == .socket && bolt.hold == .passes)
        let at = try #require(model.result?.body(id)?.bounds)
        #expect(abs((at.min.x + at.max.x) / 2 - 5) < 0.02 && abs((at.min.y + at.max.y) / 2 + 5) < 0.02, "where it was clicked")
        #expect(try #require(model.result?.body("b")).volume < whole - 80, "drilled")
        #expect(model.displayMaterial(of: id) == .metal && model.displayColor(of: id) == DocumentModel.steel)
        // The hole follows a change of the bolt.
        let m3 = try #require(model.result?.body("b")).volume
        try await change(model, id) { $0.setSize(BoltSize.named("M5")!) }
        #expect(try #require(model.result?.body("b")).volume < m3 - 100)
        // And Undo takes it all back.
        while undo.canUndo { undo.undo() }
        try await settle(model)
        #expect(model.bodies.map(\.id) == ["b"] && model.result?.body("b")?.volume == whole)
    }

    @Test func aClickOnAHoleTakesTheBoltThatFits() async throws {
        for (preset, size, head) in [("m4-clearance", "M4", BoltHead.socket), ("m3-socket-head", "M3", .socket), ("m5-flat-head", "M5", .flat),
                                     ("m3-insert", "M3", .socket), ("m4-into-plastic", "M4", .socket)] {
            let model = try await open([block("20 mm"), try hole(preset)])
            let before = try #require(model.result?.body("b")).volume
            // Straight down the middle: nothing behind it, or the hole's floor.
            try await click(model, x: 0, y: 0, on: nil)
            let (id, bolt) = try bolt(model)
            #expect(model.errorText(of: id) == nil)
            #expect(bolt.inHole && bolt.size == size && bolt.head == head, "\(preset): \(bolt.size) \(bolt.head)")
            #expect(try #require(model.result?.body("b")).volume == before, "the hole stays as it is")
            let z = try #require(model.result?.body(id)?.bounds)
            #expect(z.max.z > 16 && z.min.z < 19, "\(preset): the head at the end that was clicked")
        }
    }

    @Test func clickedFromBelowTheHeadIsBelow() async throws {
        let model = try await open([block(), try hole("m3-clearance")])
        try await click(model, x: 0.5, y: 0, up: true, on: "h.hole.wall")
        let z = try #require(model.result?.body(try bolt(model).id)?.bounds)
        #expect(abs(z.min.z + 3) < 0.01)
    }

    /// Most of what shows of such a hole is its sunk part. Clicking that said "That face isn't flat", or put a second bolt on the ledge.
    @Test(arguments: [("m5-flat-head", 4.0), ("m5-socket-head", 3.6)]) func theSunkPartOfAHoleIsTheHole(preset: String, x: Double) async throws {
        let model = try await open([block(), try hole(preset)])
        let shape = try #require(model.result?.body("b"))
        // Straight down onto the sunk part: the highest of the hole's own faces under the click.
        let face = try #require(shape.faceNames.filter { $0.hasPrefix("h.") }.compactMap { name in
            shape.faceHit(name, origin: SIMD3(x, 0, 100), direction: SIMD3(0, 0, -1)).map { (name, $0.z) }
        }.max { $0.1 < $1.1 }).0
        try await click(model, x: x, y: 0, on: face)
        #expect(model.alert == nil, "\(model.alert?.title ?? "")")
        let made = try bolt(model).bolt
        #expect(made.inHole && made.size == "M5", "\(face): \(made)")
    }

    /// Two pieces that lie on each other, b (10 mm) under c (20 mm), with holes through the middle: `low` in b, and in c a wide one 8 mm up
    /// from below and a narrow one right through.
    /// `tip`: how pointed the bottom of the wide one is.
    private func pieces(low: Double, wide: Double?, narrow: Double, tip: String = "0 deg") async throws -> DocumentModel {
        let top = Feature(id: "c", name: "Top", .primitive(PrimitiveFeature(kind: .box, plane: .face(FaceRef(body: "b", face: "b.top")), u: "20 mm", v: "20 mm",
                                                                            width: "40 mm", length: "40 mm", height: "20 mm")))
        let bare = try await open([block(), top])
        // Each face measures from a corner of its own.
        func hole(_ id: String, in body: String, _ face: String, _ diameter: Double, _ depth: String?) throws -> Feature {
            let frame = try #require(bare.result?.body(body)).faceFrame("\(body).\(face)"), off = SIMD3(0, 0, frame.origin.z) - frame.origin
            var h = HoleFeature(face: FaceRef(body: body, face: "\(body).\(face)"), u: "\(simd_dot(off, frame.xAxis)) mm", v: "\(simd_dot(off, frame.yAxis)) mm")
            h.diameter = "\(diameter) mm"; h.depth = depth; h.tipAngle = tip
            return Feature(id: id, name: id, .hole(h))
        }
        var features = [block(), top, try hole("s", in: "c", "top", narrow, "20 mm")]
        if let wide { features.append(try hole("r2", in: "c", "bottom", wide, "8 mm")) }
        features.append(try hole("r1", in: "b", "bottom", low, "10 mm"))
        let model = try await open(features)
        try #require(model.result?.errors.isEmpty == true && model.bodies.count == 2, "\(model.result?.errors ?? [:])")
        // What the test is about is there: each hole in the middle, in its own piece.
        func widths(_ id: String) throws -> [Double] {
            let body = try #require(model.result?.body(id))
            let holes = body.faceNames.compactMap { try? body.faceCylinder($0) }.filter { $0.isHole && abs($0.start.x) < 0.01 && abs($0.start.y) < 0.01 }
            return holes.map { (200 * $0.radius).rounded() / 100 }.sorted()
        }
        let expected: [Double] = ([narrow] + (wide.map { [$0] } ?? [])).map { (100 * $0).rounded() / 100 }
        let inB = try widths("b"), inC = try widths("c")
        try #require(inB == [(100 * low).rounded() / 100] && inC == expected, "\(inB) \(inC)")
        return model
    }

    /// Every size, with its head's recess in one piece and its screw hole in the next, and with the recess going on into the next. A base
    /// split in two between an M3's recess and its hole got M6 bolts, which stuck out.
    @Test(arguments: BoltSize.all, [false, true]) func everySizeIsFoundThroughARecessInAnotherPiece(size: BoltSize, goesOn: Bool) async throws {
        let head = try #require(size.heads[.socket])
        for (room, tip) in [(0.5, 0.0), (1.0, 0), (0.5, 118)] {
            let model = try await pieces(low: head.width + room, wide: goesOn ? head.width + room : nil, narrow: size.clearance, tip: "\(tip) deg")
            try await click(model, x: 0, y: 0, up: true, on: nil)
            let (id, made) = try bolt(model)
            #expect(model.errorText(of: id) == nil && made.inHole && made.size == size.name && made.face.body == "c", "\(size.name): \(made)")
            // The head lies on the ledge, inside the recess, or on the cone at its bottom, where that is as wide as the head.
            let ledge = goesOn ? 18.0 : 10.0, cone = goesOn && tip > 0 ? room / 2 / tan(tip / 2 * .pi / 180) : 0
            let z = try #require(model.result?.body(id)?.bounds), above = z.min.z - (ledge - head.height)
            // And the Inspector says how far in it is, not that it stands on the ledge.
            let fit = try #require(await model.boltFits().first), stands = try #require(fit.stands)
            #expect(abs(stands + z.min.z) < 0.05, "\(size.name): \(fit.headWords ?? "")")
            // The print check has nothing to say about where the app itself put it.
            let wrong = fit.issues.filter { $0.code != .short }
            #expect(wrong.isEmpty, "\(size.name) \(goesOn) \(tip): \(wrong.map(\.message))")
            #expect(abs(above - cone) < 0.05,"\(size.name): from \(z.min.z) to \(z.max.z), flipped \(made.flipped), cover \(made.throughCover ?? false)")
        }
    }

    /// A lid the bolt goes through on a part it cuts into: the lid's hole is no recess, and says the size, from either side.
    @Test(arguments: BoltSize.all) func aLidsHoleIsNotTakenForARecess(size: BoltSize) async throws {
        for (up, narrow) in [(true, size.pilot), (false, size.pilot), (true, size.clearance), (false, size.clearance)] {
            let model = try await pieces(low: size.clearance, wide: nil, narrow: narrow)
            try await click(model, x: 0, y: 0, up: up, on: nil)
            let (id, made) = try bolt(model)
            #expect(model.errorText(of: id) == nil && made.size == size.name && made.face.body == (up ? "b" : "c"), "\(size.name) \(up) \(narrow): \(made)")
        }
    }

    /// A second click on the same hole put a second bolt inside the first.
    @Test func aHoleTakesOneBoltFromEachEnd() async throws {
        let model = try await open([block("40 mm"), try hole("m3-clearance")])
        func bolts() -> Int { model.document.features.filter { if case .bolt = $0.kind { true } else { false } }.count }
        try await click(model, x: 0, y: 0, on: nil)
        #expect(bolts() == 1 && model.alert == nil)
        try await click(model, x: 0, y: 0, on: nil)
        #expect(bolts() == 1 && model.alert?.title == "There is a bolt in this hole already", "\(model.alert?.title ?? "")")
        model.alert = nil
        model.cancelTool()
        try await click(model, x: 0, y: 0, up: true, on: nil)
        #expect(bolts() == 2 && model.alert == nil, "the other end is free")
    }

    @Test func aHoleNoBoltFitsSaysSo() async throws {
        var h = HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "20 mm", v: "20 mm")
        h.diameter = "20 mm"; h.depth = nil
        let model = try await open([block(), Feature(id: "h", name: "Hole1", .hole(h))])
        try await click(model, x: 0, y: 0, on: nil)
        #expect(model.alert?.title == "No bolt fits this hole" && model.pendingTool == .bolt)
        #expect(model.document.features.count == 2)
    }

    @Test func aRoundedInsideCornerIsNotAHole() async throws {
        // An L cut with a rounded inside corner: a click on that corner is not a click on a hole.
        let cut = Feature(id: "c", name: "Cut", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "15 mm", v: "15 mm", width: "30 mm", length: "30 mm",
                                                                            height: "10 mm", operation: .cut, target: "b")))
        let model = try await open([block(), cut])
        let edges = try #require(model.result?.body("b")).edgeNames.filter { $0.contains("c.") && $0.contains("left") && $0.contains("front") }
        let edge = try #require(edges.first)
        let round = Feature(id: "f", name: "Fillet", .fillet(EdgeFeature(edges: [EdgeRef(body: "b", edge: edge)], size: "3 mm")))
        let rounded = try await open([block(), cut, round])
        #expect(rounded.result?.errors.isEmpty == true)
        let body = try #require(rounded.result?.body("b"))
        #expect(body.faceNames.contains { $0.hasPrefix("f.") })
        #expect(rounded.boltHole(nil, ray: (SIMD3(1, 1, 100), SIMD3(0, 0, -1))) == nil)
    }

    @Test func aPartTooThickToGoThroughGetsAHoleTheBoltCutsInto() async throws {
        let model = try await open([block("60 mm")])
        try await click(model, x: 0, y: 0, on: "b.top")
        let (id, bolt) = try bolt(model)
        #expect(bolt.hold == .plastic && model.warningText(of: id) == nil)
    }

    @Test func boughtPartsAreNeverPrintedExportedOrCounted() async throws {
        let model = try await open([block()])
        let bare = try await open([block(), Feature(id: "h", name: "Hole1", .hole(HoleFeature(face: FaceRef(body: "b", face: "b.top"), u: "20 mm", v: "20 mm", diameter: "3.4 mm")))])
        try await click(model, x: 0, y: 0, on: "b.top")
        let (id, _) = try bolt(model)
        try await change(model, id) { $0.nut = .surface; $0.washer = true }
        #expect(model.bodies.count == 5 && model.ownBodies.map(\.id) == ["b"] && model.referenceIDs.count == 4)
        #expect(model.bodiesToExport(nil).map(\.id) == ["b"] && model.printBodies.map(\.id) == ["b"])
        #expect(model.bodiesToExport([id]).isEmpty && model.onlyReferences([id]) != nil, "not even when asked for by name")
        let grams = try #require(model.filamentGrams()), without = try #require(bare.filamentGrams())
        #expect(abs(grams - without) < 0.02, "only the drilled plate counts: \(grams) \(without)")
        // There is no making it part of the print.
        model.setReference([id, "\(id)~nut~1"], false)
        try await settle(model)
        #expect(model.ownBodies.map(\.id) == ["b"] && model.document.printedPieces.isEmpty)
        #expect(model.onlyBody?.id == "b", "Split and Mold take the plate without asking")
    }

    @Test func copiesOfABoltAreBoughtToo() async throws {
        let model = try await open([block()])
        try await click(model, x: -10, y: 0, on: "b.top")
        let (id, _) = try bolt(model)
        model.repeatFeature(id, .circular)
        try await settle(model)
        #expect(model.result?.errors.isEmpty == true, "\(model.result?.errors ?? [:])")
        #expect(model.bodies.count == 5 && model.ownBodies.map(\.id) == ["b"], "four bolts and the plate")
        let mirrored = Feature(id: "m", name: "Mirror", .mirror(MirrorFeature(bodies: [id], plane: .yz, operation: .newBody)))
        var doc = model.document
        doc.features.append(mirrored)
        let again = DocumentModel(document: doc)
        try await settle(again)
        #expect(again.bodies.count == 6 && again.ownBodies.map(\.id) == ["b"])
        #expect(again.displayMaterial(of: "m") == .metal)
    }

    /// The plate and its bolt copied together: the plate's copy is printed, with its hole open; the bolt's copy is not.
    @Test func aPartCopiedWithItsBoltIsPrintedWithoutIt() async throws {
        let model = try await open([block()])
        try await click(model, x: 5, y: 0, on: "b.top")
        let (id, _) = try bolt(model)
        try await change(model, id) { $0.hold = .plastic; $0.length = "8 mm" }
        var doc = model.document
        doc.features.append(Feature(id: "n", name: "Bolts", .mirror(MirrorFeature(bodies: [id], plane: .xz, operation: .newBody))))
        doc.features.append(Feature(id: "m", name: "Mirror", .mirror(MirrorFeature(bodies: ["b", id, "n"], plane: .yz, operation: .newBody))))
        let copied = DocumentModel(document: doc)
        try await settle(copied)
        #expect(copied.result?.errors.isEmpty == true, "\(copied.result?.errors ?? [:])")
        let part = try #require(copied.result?.body("b")).volume, copy = try #require(copied.result?.body("m")).volume
        #expect(abs(part - copy) < 0.01, "no bolt in the printed copy: \(part) \(copy)")
        #expect(copied.ownBodies.map(\.id) == ["b", "m"] && copied.printBodies.map(\.id) == ["b", "m"])
        #expect(copied.bodiesToExport(nil).map(\.id) == ["b", "m"])
        let grams = try #require(copied.filamentGrams()), one = try #require(model.filamentGrams())
        #expect(abs(grams - 2 * one) < 0.02, "two plates: \(grams) \(one)")
        let bought = copied.bodies.map(\.id).filter { !["b", "m"].contains($0) }
        #expect(bought.count == 4 && bought.allSatisfy { copied.displayMaterial(of: $0) == .metal })
        #expect(copied.result?.fastened("m~\(id)~1", "m") == true, "the Motion test knows the copy is screwed in")
    }

    @Test func aFileWithABoltOpensAgainAndOlderOnesStillDo() async throws {
        let model = try await open([block()])
        try await click(model, x: 0, y: 0, on: "b.top")
        let (id, _) = try bolt(model)
        try await change(model, id) { $0.nut = .squareSlot; $0.fit = .slip; $0.length = "20 mm"; $0.head = .button; $0.slotSide = 1 }
        let data = try JSONEncoder().encode(model.document)
        let back = try JSONDecoder().decode(CADDocument.self, from: data)
        #expect(back == model.document)
        let opened = DocumentModel(document: back)
        try await settle(opened)
        #expect(opened.bodies.map(\.name) == model.bodies.map(\.name) && opened.ownBodies.count == 1)
        // What a file from before bolts holds is written and read just as it was.
        var old = CADDocument()
        old.features = [block(), try hole("m3-clearance")]
        let text = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        #expect(!text.contains("bolt"))
        #expect(try JSONDecoder().decode(CADDocument.self, from: Data(text.utf8)) == old)
    }

    @Test func aBoltFollowsAParameter() async throws {
        let model = try await open([block()])
        try await click(model, x: 0, y: 0, on: "b.top")
        let (id, _) = try bolt(model)
        var doc = model.document
        doc.parameters = [Parameter("BoltLength", "20 mm")]
        if let i = doc.index(of: id), case .bolt(var b) = doc.features[i].kind { b.length = "BoltLength"; doc.features[i].kind = .bolt(b) }
        try doc.renameParameter("BoltLength", to: "ScrewLength")
        let renamed = DocumentModel(document: doc)
        try await settle(renamed)
        #expect(renamed.result?.bolts[id]?.length == 20)
    }

    @Test func theDotMovesABoltOverItsFace() async throws {
        let model = try await open([block()])
        try await click(model, x: 0, y: 0, on: "b.top")
        let (id, _) = try bolt(model)
        #expect(model.holeMoveDot != nil)
        model.beginHoleMove()
        model.moveHole(rayOrigin: SIMD3(8, 6, 100), direction: SIMD3(0, 0, -1), pointsPerMM: nil)
        model.endHoleMove()
        try await settle(model)
        let at = try #require(model.result?.body(id)?.bounds)
        #expect(abs((at.min.x + at.max.x) / 2 - 8) < 0.02 && abs((at.min.y + at.max.y) / 2 - 6) < 0.02)
    }

    /// A bolt that cuts into the plastic is in its part on purpose; the same bolt running into another part is not.
    @Test func theMotionTestLeavesABoltInItsPart() throws {
        var d = CADDocument()
        d.parameters = [Parameter("Slide", "0 mm")]
        let other = Feature(id: "o", name: "Other", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "60 mm", width: "40 mm", length: "40 mm", height: "14 mm")))
        d.features = [block("20 mm"), other,
                      Feature(id: "s", name: "Bolt", .bolt(BoltFeature(face: FaceRef(body: "b", face: "b.top"), u: "39 mm", v: "20 mm", hold: .plastic))),
                      Feature(id: "up", name: "Lift", .move(MoveFeature(bodies: ["o"], dz: "10 mm"))),
                      Feature(id: "m", name: "Move", .move(MoveFeature(bodies: ["o"], dx: "0 mm - Slide")))]
        let still = try MotionCheck.run(d, parameter: "Slide", from: "0", to: "10", steps: 2, pairs: [])
        #expect(!still.clashes, "\(still.steps.flatMap(\.clashes))")
        let hits = try MotionCheck.run(d, parameter: "Slide", from: "0", to: "24", steps: 4, pairs: [])
        #expect(hits.runs.contains { $0.pair.joins("s", "o") }, "the other part runs into the bolt's head")
    }

    /// The bolt check in the bolt's Inspector and in the print check, following a change of the bolt.
    @Test func theCheckSaysWhenABoltIsTooShort() async throws {
        let model = try await open([block()])
        try await click(model, x: 0, y: 0, on: "b.top")
        let (id, _) = try bolt(model)
        func note() -> String? { model.result?.bolts[id]?.note }
        try await change(model, id) { $0.nut = .surface }
        var fits = await model.boltFits()
        let fine = try #require(BoltFit.summary(fits, step: id, note: note()))
        #expect(fine.issues.isEmpty && fine.head == "The head stands 3 mm above the surface.")
        #expect(!model.printFindings(bolts: fits).contains { $0.code == "BOLT_FIT" })

        try await change(model, id) { $0.length = "10 mm" }
        fits = await model.boltFits()
        let finding = try #require(model.printFindings(bolts: fits).first { $0.code == "BOLT_FIT" })
        #expect(finding.severity == "warning" && finding.message.contains("too short"))
        #expect(PrintCheckPanel.advice(for: finding, model)?.isEmpty == false && PrintCheckPanel.remedy(finding, model) != nil)
        #expect(model.picks(for: finding).count == 2, "a click on it shows the bolt and its nut")
        // The Inspector says it once: the warning at its top is about the same.
        #expect(note() != nil && BoltFit.summary(fits, step: id, note: note())?.issues.isEmpty == true)
        // A hidden bolt is left out of the print check, like any hidden body.
        model.setHidden([id], true)
        #expect(!model.printFindings(bolts: fits).contains { $0.code == "BOLT_FIT" })
    }

    @Test func aPartWithoutBoltsHasNothingToCheck() async throws {
        let model = try await open([block()])
        #expect(await model.boltFits().isEmpty)
    }

    @Test func theHeadIsDescribedInWords() {
        func words(_ stands: Double?) -> String? { BoltFit(step: "s", body: "s", name: "Bolt", stands: stands).headWords }
        #expect(words(nil) == nil && words(0.01) == "The head is level with the surface.")
        #expect(words(-0.5) == "The head is 0.5 mm below the surface." && words(3) == "The head stands 3 mm above the surface.")
    }

    @Test func theToolIsBesideHoleOnShiftB() {
        let i = DesignTool.modifiers.firstIndex(of: .hole)!
        #expect(DesignTool.modifiers[i + 1] == .bolt)
        #expect(ShortcutCommand.tool(.bolt).defaultChord?.label == "⇧B" && ShortcutCommand.tool(.rib).defaultChord?.label == "B")
        #expect(ToolGlyphs.table[DesignTool.bolt.symbol] != nil)
    }
}

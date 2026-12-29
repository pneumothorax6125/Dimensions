// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

/// The Mold workspace's model: a mold is made around a body, follows it, is edited and deleted, and shows its halves.
@Suite(.serialized) @MainActor struct MoldStudioTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// Waits for the molds to be worked out.
    private func settleMolds(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<2000 where model.moldBuilding || model.moldResults.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// Models made by the test in hand: each is let finish what it started before the test ends (a rebuild still on its thread when
    /// the process exits crashes it).
    private static var made: [DocumentModel] = []

    /// Runs `body`, then lets every model it made finish what it started.
    private func withMoldEnabled(_ body: () async throws -> Void) async throws {
        try await body()
        for model in Self.made {
            try await Task.sleep(for: .milliseconds(5))
            for _ in 0..<2000 where model.moldBuilding || model.isRegenerating { try await Task.sleep(for: .milliseconds(5)) }
        }
        Self.made = []
        // The build's thread is still letting go of its bodies when the model says it is done: give it the moment it needs.
        try await Task.sleep(for: .milliseconds(150))
    }

    private func part() async throws -> DocumentModel {
        var d = CADDocument()
        d.parameters = [Parameter("w", "30 mm")]
        d.features = [Feature(id: "box", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "w", length: "20 mm", height: "20 mm")))]
        let model = DocumentModel(document: d)
        Self.made.append(model)
        try await settle(model)
        return model
    }

    @Test func goingFromMoldToRenderShowsTheBodyAloneOnItsOwnFloor() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            try await settleMolds(model)
            let inMold = try #require(model.explodedSceneBounds)  // the viewport asks for it on every update, and the answer is kept
            #expect(inMold.min.z < -0.5, "the mold block reaches under the body")
            model.setWorkspace(.render)
            #expect(model.workspace == .render && model.renderView)
            #expect(model.visibleMeshes.map(\.id) == ["box"], "Render shows the body, not the halves")
            #expect(model.explodeOffsets.isEmpty, "the halves' opening does not move anything in Render")
            let bounds = try #require(model.explodedSceneBounds)
            #expect(abs(bounds.min.z) < 1e-3 && abs(bounds.max.z - 20) < 1e-3, "the floor is under the body, not under the halves")
            // The Render button, the menu and the palette go through the same change.
            model.setWorkspace(.mold)
            model.setRenderView(true)
            #expect(model.workspace == .render && model.visibleMeshes.map(\.id) == ["box"])
            model.setRenderView(false)
            #expect(model.workspace == .mold)
        }
    }

    /// Two boxes side by side, so a click can tell them apart.
    private func twoBodies() async throws -> DocumentModel {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "20 mm", length: "20 mm", height: "20 mm"))),
                      Feature(id: "b", name: "Box2", .primitive(PrimitiveFeature(kind: .box, plane: .xy, u: "60 mm", width: "20 mm", length: "20 mm", height: "20 mm")))]
        let model = DocumentModel(document: d)
        Self.made.append(model)
        try await settle(model)
        return model
    }

    /// A ray straight down onto the middle of a body.
    private func ray(onto id: FeatureID, in model: DocumentModel) throws -> (SIMD3<Double>, SIMD3<Double>) {
        let mesh = try #require(model.meshes.first { $0.id == id }).mesh
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for i in stride(from: 0, to: mesh.positions.count - 2, by: 3) {
            let v = SIMD3(mesh.positions[i], mesh.positions[i + 1], mesh.positions[i + 2])
            lo = pointwiseMin(lo, v); hi = pointwiseMax(hi, v)
        }
        let mid = (lo + hi) / 2
        return (SIMD3(Double(mid.x), Double(mid.y), 500), SIMD3(0, 0, -1))
    }

    @Test func theMoldWorkspaceShowsEveryBodyUntilOneIsClicked() async throws {
        try await withMoldEnabled {
            let model = try await twoBodies()
            model.setWorkspace(.mold)
            #expect(model.choosingWorkspaceBody)
            #expect(Set(model.visibleMeshes.map(\.id)) == ["a", "b"], "every body is there to click")
            #expect(model.picksWholeBodies && model.document.molds.isEmpty)
            let (o, d) = try ray(onto: "b", in: model)
            model.chooseWorkspaceBody(origin: o, direction: d)
            #expect(!model.choosingWorkspaceBody && model.document.molds.first?.body == "b")
            try await settleMolds(model)
            #expect(!model.visibleMeshes.map(\.id).contains("a"), "the other body is left out once one is chosen")
            // "Pick in 3D View" brings them all back, and a click on a body that has a mold shows that mold instead of making another.
            model.startChoosingWorkspaceBody()
            #expect(Set(model.visibleMeshes.map(\.id)) == ["a", "b"])
            let (o2, d2) = try ray(onto: "b", in: model)
            model.chooseWorkspaceBody(origin: o2, direction: d2)
            #expect(model.document.molds.count == 1 && !model.choosingWorkspaceBody)
            // Losing the only mold goes back to choosing.
            model.deleteMold(try #require(model.document.molds.first).id)
            #expect(model.choosingWorkspaceBody && Set(model.visibleMeshes.map(\.id)) == ["a", "b"])
        }
    }

    @Test func makingAMoldOpensTheWorkspaceAndBuildsTheHalves() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            #expect(model.workspace == .mold)
            let mold = try #require(model.document.molds.first)
            #expect(mold.body == "box" && mold.name == "Body1 mold" && model.activeMoldID == mold.id)
            try await settleMolds(model)
            let result = try #require(model.moldResults[mold.id])
            #expect(result.isBuilt, "\(result.error ?? "")")
            // The viewport draws the body, then the two halves, and the halves carry their tints.
            #expect(model.visibleMeshes.map(\.id) == ["box", mold.halfIDs.behind, mold.halfIDs.front, "mold~\(mold.id)~gate"], "the body, the halves and a marker at the gate")
            #expect(model.displayOpacity(of: "box") < 1)
            #expect(model.displayColor(of: mold.halfIDs.behind) != model.displayColor(of: mold.halfIDs.front))
            // Leaving it brings the part's own scene back.
            model.setWorkspace(.design)
            #expect(model.visibleMeshes.map(\.id) == ["box"])
            #expect(model.displayOpacity(of: "box") == 1)
        }
    }

    @Test func aPlasterMoldShowsItsTwoPoursAndThePlaster() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            try await settleMolds(model)
            let id = try #require(model.activeMold?.id)
            model.setMoldKind(id, .plaster)
            try await settleMolds(model)
            let mold = try #require(model.activeMold)
            #expect(mold.kind == .plaster && mold.wall == "25 mm")
            #expect(model.moldResults[id]?.isBuilt == true, "\(model.moldResults[id]?.error ?? "")")
            let walls = [mold.wallIDs.0, mold.wallIDs.1]
            #expect(model.visibleMeshes.map(\.id) == [mold.halfIDs.behind] + walls, "\(model.visibleMeshes.map(\.id))")
            model.showMoldPlaster(.pour2)
            #expect(model.visibleMeshes.map(\.id) == [mold.halfIDs.front] + walls)
            model.moldOpenAmount = 0.7
            #expect(model.moldOpenOffsets.count == 3 && model.moldOpenOffsets[1] == -model.moldOpenOffsets[2] && model.moldOpenOffsets[1] != .zero)
            model.showMoldPlaster(.plaster)
            #expect(model.visibleMeshes.map(\.id) == ["box", "mold~\(id)~plaster~behind", "mold~\(id)~plaster~front", "mold~\(id)~gate"])
            #expect(model.moldOpenOffsets[1] != .zero && model.moldOpenOffsets[1] == -model.moldOpenOffsets[2])
            model.toggleMoldPick(.gate)
            #expect(model.visibleMeshes.map(\.id) == ["box", "mold~\(id)~gate"])
        }
    }

    @Test func fourPiecesAreDrawnTintedAndOpenInBothDirections() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            let id = try #require(model.activeMold?.id)
            model.updateMold(id, "Four Pieces") { $0.pieces = 4 }
            try await settleMolds(model)
            for _ in 0..<2000 where model.activeMoldResult?.pieces.count != 4 { try await Task.sleep(for: .milliseconds(5)) }
            let mold = try #require(model.activeMold)
            let result = try #require(model.activeMoldResult)
            #expect(result.isBuilt, "\(result.error ?? "")")
            #expect(model.visibleMeshes.map(\.id) == ["box"] + mold.pieceIDs + ["mold~\(mold.id)~gate"], "\(model.visibleMeshes.map(\.id))")
            // Four tints, all different.
            #expect(Set(mold.pieceIDs.compactMap { model.displayColor(of: $0) }.map { "\($0)" }).count == 4)
            // Opened, the pieces move apart along both planes' normals: no two end up in the same place.
            model.moldOpenAmount = 0.5
            let offsets = model.moldOpenOffsets
            #expect(offsets.count == model.moldShownMeshes.count)
            let moved = zip(model.moldShownMeshes, offsets).filter { MoldSetup.isPiece($0.0.id) }.map(\.1)
            #expect(moved.count == 4 && Set(moved.map { "\($0)" }).count == 4, "\(moved)")
            #expect(moved.allSatisfy { $0.x != 0 || $0.y != 0 }, "each moves along the second plane's normal too: \(moved)")
            // The Check view and the marker picks leave the pieces out.
            model.toggleMoldCheck()
            #expect(model.moldShownMeshes.allSatisfy { !MoldSetup.isPiece($0.id) })
        }
    }

    /// A disc with a stem comes out of a mold that opens at the disc, up and down; halfway up the disc's own top would catch.
    @Test func aNewMoldOpensWhereNothingCatches() async throws {
        try await withMoldEnabled {
            var d = CADDocument()
            d.features = [
                Feature(id: "disc", name: "Disc", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "6 mm", diameter: "44 mm"))),
                Feature(id: "stem", name: "Stem", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "30 mm", diameter: "12 mm", operation: .join, target: "disc"))),
            ]
            let model = DocumentModel(document: d)
            Self.made.append(model)
            try await settle(model)
            model.makeMold(of: "disc")
            let mold = try #require(model.document.molds.first)
            #expect(mold.parting == .middle(.z))
            let height = 15 + (try #require(Double(mold.partingOffset.dropLast(3))))  // "-11 mm" from the middle of 30
            #expect(height > 0 && height < 6, "through the disc: \(mold.partingOffset)")
            try await settleMolds(model)
            #expect(model.activeMoldResult?.analysis?.hasUndercuts == false)
            // Turned to another side by hand, the seam is where that side catches least, not where the last one was moved to.
            model.setMoldSeam(mold.id, .middle(.x))
            #expect(model.document.molds.first?.partingOffset == "0 mm")
        }
    }

    @Test func theShortestSideIsWhatTheMoldIsPartedAcross() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            #expect(model.document.molds.first?.parting == .middle(.y) || model.document.molds.first?.parting == .middle(.z))
        }
    }

    @Test func aSettingChangeRebuildsTheMoldAndIsOneUndoableChange() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            try await settleMolds(model)
            let id = try #require(model.activeMold?.id)
            let before = try #require(model.moldResults[id]).blockSize
            model.updateMold(id, "Change Wall") { $0.wall = "15 mm" }
            #expect(model.document.molds.first?.wall == "15 mm")
            try await settleMolds(model)
            for _ in 0..<2000 where model.moldResults[id]?.blockSize == before { try await Task.sleep(for: .milliseconds(5)) }
            let after = try #require(model.moldResults[id]).blockSize
            #expect(after.x > before.x, "a thicker wall makes a bigger block: \(before) → \(after)")
        }
    }

    @Test func theMoldFollowsItsBodyWhenAParameterChanges() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            try await settleMolds(model)
            let id = try #require(model.activeMold?.id)
            let before = try #require(model.moldResults[id]).blockSize.x
            model.setParameter("w", expression: "50 mm")
            try await settle(model)
            for _ in 0..<2000 where model.moldResults[id]?.blockSize.x == before { try await Task.sleep(for: .milliseconds(5)) }
            let after = try #require(model.moldResults[id]).blockSize.x
            #expect(abs(after - 70) < 1e-6, "50 mm body + 2 × 10 mm wall, was \(before) → \(after)")
        }
    }

    @Test func aMoldWhoseBodyIsGoneSaysSo() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.mutate("Make Mold") { $0.molds = [MoldSetup(id: "m", name: "Lost", body: "nothing")] }
            model.setWorkspace(.mold)
            try await settleMolds(model)
            #expect(model.moldResults["m"]?.error?.contains("gone") == true, "\(String(describing: model.moldResults["m"]?.error))")
            #expect(model.moldStatusText.contains("gone"))
        }
    }

    @Test func deletingAMoldTakesItsHalvesAway() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            try await settleMolds(model)
            let id = try #require(model.activeMold?.id)
            model.deleteMold(id)
            #expect(model.document.molds.isEmpty && model.moldResults[id] == nil && model.moldMeshSets[id] == nil)
            #expect(model.choosingWorkspaceBody && model.moldShownMeshes.map(\.id) == ["box"], "back to choosing: the body, to click")
        }
    }

    @Test func aSecondMoldOfTheSameBodyGetsAnotherName() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            model.makeMold(of: "box")
            #expect(model.document.molds.map(\.name) == ["Body1 mold", "Body1 mold 2"])
        }
    }

    @Test func vendsAreAddedAtThePickedSpotAndTheGateCanBePlaced() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            try await settleMolds(model)
            model.toggleMoldPick(.vent)
            #expect(model.moldShownMeshes.map(\.id) == ["box", "mold~\(model.activeMold!.id)~gate"], "only the body and the marker while a spot is picked")
            model.placeMoldPoint(SIMD3(5, 3, 20))
            #expect(model.document.molds.first?.vents == [MoldPoint(5, 3, 20)])
            #expect(model.moldPicking == .vent, "the next click makes another vent")
            model.toggleMoldPick(.gate)
            model.placeMoldPoint(SIMD3(-4, 2, 20))
            #expect(model.document.molds.first?.gatePoint == MoldPoint(-4, 2, 20))
            #expect(model.moldPicking == nil, "the gate is one click")
        }
    }

    @Test func theCheckViewShowsTheBodyAloneColouredByRelease() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            try await settleMolds(model)
            model.toggleMoldCheck()
            #expect(model.moldShownMeshes.map(\.id).first == "box" && !model.moldShownMeshes.contains { $0.id.hasSuffix("~front") })
            #expect(model.displayOpacity(of: "box") == 1, "solid, so its colours can be read")
            let looks = model.faceLooks(for: model.visibleMeshes)
            #expect(looks.first?.count == model.meshes.first?.mesh.faceNames.count, "every face has a colour: \(looks.first?.count ?? -1)")
            #expect(Set(looks.first?.values.compactMap(\.color) ?? []).count >= 2, "the top and the sides differ")
            #expect(model.moldStatusText.contains("Green"))
            model.setWorkspace(.design)
            #expect(!model.moldCheckView, "leaving the workspace turns the view off")
        }
    }

    @Test func automaticVentsGoAtTheLobesTheGateDoesNotReach() async throws {
        try await withMoldEnabled {
            var d = CADDocument()
            d.features = [
                Feature(id: "b", name: "B", .primitive(PrimitiveFeature(kind: .box, plane: .xy, width: "50 mm", length: "20 mm", height: "10 mm"))),
                Feature(id: "p1", name: "P1", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "-12 mm", height: "25 mm", diameter: "6 mm", operation: .join, target: "b"))),
                Feature(id: "p2", name: "P2", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, u: "12 mm", height: "21 mm", diameter: "6 mm", operation: .join, target: "b"))),
            ]
            let model = DocumentModel(document: d)
            Self.made.append(model)
            try await settle(model)
            model.makeMold(of: "b")
            try await settleMolds(model)
            model.addAutomaticVents()
            let mold = try #require(model.activeMold)
            #expect(mold.vents.count == 1 && abs(mold.vents[0].x - 12) < 0.5 && abs(mold.vents[0].z - 21) < 0.2, "\(mold.vents)")
            try await settleMolds(model)
            for _ in 0..<2000 where model.moldResults[mold.id]?.ventPoints.count != 1 { try await Task.sleep(for: .milliseconds(5)) }
            #expect(model.moldShownMeshes.contains { $0.id.contains("~vent") }, "a marker for the vent")
            model.addAutomaticVents()
            #expect(model.document.molds.first?.vents.count == 1 && model.moldNote?.contains("already") == true)
        }
    }

    @Test func aBodyWithOneTopSaysNoVentsAreNeeded() async throws {
        try await withMoldEnabled {
            let model = try await part()
            model.makeMold(of: "box")
            try await settleMolds(model)
            model.addAutomaticVents()
            #expect(model.document.molds.first?.vents.isEmpty == true)
            #expect(model.moldNote?.contains("No trapped air") == true && model.moldStatusText.contains("No trapped air"))
        }
    }

    @Test func rigidResinRefusesAnUndercutAndTheCheckViewStillShowsIt() async throws {
        try await withMoldEnabled {
            var d = CADDocument()
            d.features = [
                Feature(id: "disc", name: "Disc", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "5 mm", diameter: "40 mm"))),
                Feature(id: "stem", name: "Stem", .primitive(PrimitiveFeature(kind: .cylinder, plane: .xy, height: "20 mm", diameter: "10 mm", operation: .join, target: "disc"))),
            ]
            let model = DocumentModel(document: d)
            Self.made.append(model)
            try await settle(model)
            model.makeMold(of: "disc")
            let id = try #require(model.activeMold?.id)
            model.updateMold(id, "Parting") { $0.parting = .middle(.z); $0.partingOffset = "0 mm"; $0.casting = .resin }
            for _ in 0..<2000 where model.moldBuilding || model.moldResults[id]?.error == nil { try await Task.sleep(for: .milliseconds(5)) }
            let r = try #require(model.moldResults[id])
            #expect(r.error?.contains("can not be released") == true, "\(r.error ?? "")")
            #expect(r.analysis?.hasUndercuts == true)
            #expect(DocumentModel.moldAnswer(r).tone == .bad)
            // Silicone can be peeled off it: the mold is made, but never called free of problems.
            model.updateMold(id, "Casting") { $0.casting = .silicone }
            for _ in 0..<2000 where model.moldBuilding || model.moldResults[id]?.isBuilt != true { try await Task.sleep(for: .milliseconds(5)) }
            #expect(DocumentModel.moldAnswer(try #require(model.moldResults[id])).tone == .caution)
            model.toggleMoldCheck()
            let looks = model.faceLooks(for: model.visibleMeshes)
            let red = Renderer.FaceLook(color: DocumentModel.releaseColor(.undercut), material: 0, roughness: -1)
            #expect(looks.first?.values.contains(red) == true, "the undercut face is red")
        }
    }
}

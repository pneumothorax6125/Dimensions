// create_mold, get_mold and export_mold through the AI interface; the tools come with the Mold workspace.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct AIMoldTests {
    private typealias Rig = (service: CADService, id: String, model: DocumentModel, rig: AIServiceTests.Rig)

    private func open() async throws -> Rig {
        let rig = AIServiceTests.Rig()
        let (id, model) = await rig.open(CADDocument())
        model.undoManager = UndoManager()
        _ = try await rig.service.change(documentID: id, expectedRevision: nil,
                                         try AIOperationParser.parse(tool: "create_box", arguments: ["width": 30, "length": 20, "height": 20, "id": "b"]))
        return (rig.service, id, model, rig)
    }

    private func args(_ pairs: [String: JSONValue]) -> AIArguments { AIArguments(.object(pairs)) }

    private func withMoldEnabled(_ body: () async throws -> Void) async throws { try await body() }

    @Test func theMoldToolsAndGuideAreOffered() async throws {
        let t = try await open()
        let names = AITools.make(service: t.service).map(\.name)
        #expect(names.contains("create_mold") && names.contains("get_mold") && names.contains("export_mold"))
        #expect(AIDesignGuide.topic("make_a_mold") != nil)
    }

    @Test func aMoldIsMadeReadAndChanged() async throws {
        try await withMoldEnabled {
            let t = try await open()
            let made = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["body_id": "b"]))
            let mold = try #require(made.mold)
            #expect(made.success && mold.status == "built" && mold.error == nil, "\(made.message)")
            #expect((mold.siliconeMl ?? 0) > 12 && (mold.siliconeMl ?? 0) < 20, "a 30 × 20 × 20 body is 12 mL: \(String(describing: mold.siliconeMl))")
            #expect(mold.halves?.count == 2 && mold.wall == "10 mm" && mold.keys)
            #expect(t.model.document.molds.count == 1)
            #expect(made.revision == t.model.documentRevision)

            // Changed by its id: only what is sent changes.
            let changed = try await t.service.createMold(documentID: t.id, expectedRevision: nil,
                                                         args(["mold_id": .string(mold.id), "wall": 14, "vents": [[3, 0, 18]], "pour": "+z", "keys": false]))
            let after = try #require(changed.mold)
            #expect(after.wall == "14 mm" && !after.keys && after.vents == [[3, 0, 18]] && after.name == mold.name && after.status == "built")
            #expect((after.blockMm?[0] ?? 0) > (mold.blockMm?[0] ?? 0))

            let read = try await t.service.getMolds(documentID: t.id)
            #expect(read.molds.map(\.id) == [mold.id] && read.molds.first?.siliconeMl == after.siliconeMl)

            let gone = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["mold_id": .string(mold.id), "delete": true]))
            #expect(gone.mold == nil && t.model.document.molds.isEmpty)
        }
    }

    @Test func aMoldIsMadeInFourPieces() async throws {
        try await withMoldEnabled {
            let t = try await open()
            let made = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["body_id": "b", "pieces": 4, "parting": "z"]))
            let mold = try #require(made.mold)
            #expect(mold.status == "built" && mold.pieces == 4 && mold.cross == nil, "\(made.message)")
            #expect(mold.halves?.count == 4 && mold.crossNormal != nil && mold.crossPoint != nil)
            #expect(made.message.contains("four pieces"), "\(made.message)")
            // The second plane is named, then back to automatic, then back to two halves.
            let named = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["mold_id": .string(mold.id), "cross": "y"]))
            #expect(named.mold?.cross == "y" && named.mold?.crossNormal == [0, 1, 0], "\(String(describing: named.mold?.crossNormal))")
            let auto = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["mold_id": .string(mold.id), "cross": "auto"]))
            #expect(auto.mold?.cross == nil)
            let two = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["mold_id": .string(mold.id), "pieces": 2]))
            #expect(two.mold?.pieces == 2 && two.mold?.halves?.count == 2 && two.mold?.crossNormal == nil)
            await #expect(throws: AIError.self) {
                _ = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["mold_id": .string(mold.id), "pieces": 3]))
            }
            await #expect(throws: AIError.self) {
                _ = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["mold_id": .string(mold.id), "cross": "w"]))
            }
        }
    }

    @Test func aMoldThatCannotBeBuiltIsSavedWithItsReason() async throws {
        try await withMoldEnabled {
            let t = try await open()
            let made = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["body_id": "b", "parting": "x", "parting_offset": 100]))
            #expect(made.success && made.mold?.status == "failed" && made.mold?.error?.contains("does not cut") == true, "\(made.message)")
            #expect(t.model.document.molds.count == 1, "kept so it can be fixed")
        }
    }

    @Test func aPlasterMoldIsMadeAndExported() async throws {
        try await withMoldEnabled {
            let rig = try await open()
            let made = try await rig.service.createMold(documentID: rig.id, expectedRevision: nil,
                                                        args(["body_id": "b", "type": "plaster", "shrinkage": 12]))
            let info = try #require(made.mold)
            #expect(info.status == "built" && info.type == "plaster" && info.wall == "25 mm", "\(made.message)")
            #expect(info.plasterG?.count == 2 && info.siliconeMl == nil && info.halves?.count == 4)
            let file = try await rig.service.exportMold(documentID: rig.id, moldID: nil, format: "stl", fileName: "plaster-test-\(UUID().uuidString)")
            #expect(file.bodies.count == 4)
            try FileManager.default.removeItem(atPath: file.path)
        }
    }

    @Test func mistakesAreSaidInWords() async throws {
        try await withMoldEnabled {
            let t = try await open()
            func refusal(_ pairs: [String: JSONValue]) async -> AIError? {
                do { _ = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(pairs)) } catch { return error as? AIError }
                return nil
            }
            #expect(await refusal(["body_id": "nothing"])?.code == .featureNotFound)
            #expect(await refusal(["mold_id": "nothing"])?.code == .featureNotFound)
            #expect(await refusal([:])?.code == .invalidArguments, "neither a body nor a mold")
            #expect(await refusal(["body_id": "b", "pour": "sideways"])?.code == .invalidArguments)
            #expect(await refusal(["body_id": "b", "parting": "diagonal"])?.code == .invalidArguments)
            #expect(await refusal(["body_id": "b", "gate_point": [1, 2]])?.code == .invalidArguments)
            #expect(await refusal(["body_id": "b", "colour": "red"])?.code == .invalidArguments, "an unknown argument is refused")
            #expect(t.model.document.molds.isEmpty, "nothing is left behind by a refused call")
            let stale = try? await t.service.createMold(documentID: t.id, expectedRevision: -5, args(["body_id": "b"]))
            #expect(stale == nil)
        }
    }

    @Test func theHalvesAreExportedLaidOutForPrinting() async throws {
        try await withMoldEnabled {
            let t = try await open()
            _ = try await t.service.createMold(documentID: t.id, expectedRevision: nil, args(["body_id": "b"]))
            let name = "moldtest-\(UUID().uuidString.prefix(8))"
            let out = try await t.service.exportMold(documentID: t.id, moldID: nil, format: "stl", fileName: name)
            defer { try? FileManager.default.removeItem(atPath: out.path) }
            #expect(out.success && out.bytes > 1000 && out.path.hasSuffix("\(name).stl") && out.bodies.count == 2, "\(out)")
            let none = try? await t.service.exportMold(documentID: t.id, moldID: nil, format: "dxf", fileName: nil)
            #expect(none == nil)
        }
    }

    @Test func castingAndTheUndercutReportGoThroughTheTools() async throws {
        try await withMoldEnabled {
            let rig = AIServiceTests.Rig()
            let (id, model) = await rig.open(CADDocument())
            model.undoManager = UndoManager()
            let steps: [any AIOperation] = [
                try AIOperationParser.parse(tool: "create_box", arguments: ["width": 40, "length": 40, "height": 5, "id": "disc"]),
            ]
            _ = try await rig.service.batch(documentID: id, expectedRevision: nil, label: "Disc", steps)
            _ = try await rig.service.change(documentID: id, expectedRevision: nil,
                                             try AIOperationParser.parse(tool: "create_box", arguments: ["width": 10, "length": 10, "height": 20, "id": "stem", "operation": "join"]))
            let silicone = try await rig.service.createMold(documentID: id, expectedRevision: nil, args(["body_id": "disc", "parting": "z"]))
            let s = try #require(silicone.mold)
            #expect(s.casting == "silicone" && s.undercutFaces?.isEmpty == false && (s.undercutPercent ?? 0) > 1 && s.warnings.contains { $0.contains("undercut") }, "\(silicone.message)")
            #expect(s.status == "built")
            let resin = try await rig.service.createMold(documentID: id, expectedRevision: nil, args(["mold_id": .string(s.id), "casting": "resin"]))
            let r = try #require(resin.mold)
            #expect(r.status == "failed" && r.error?.contains("can not be released") == true && r.undercutFaces == s.undercutFaces, "\(resin.message)")
            do { _ = try await rig.service.createMold(documentID: id, expectedRevision: nil, args(["mold_id": .string(s.id), "casting": "rubber"])); Issue.record("accepted") }
            catch { #expect((error as? AIError)?.code == .invalidArguments) }
        }
    }
}

// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import CADKernel
import Foundation
import Testing
@testable import Dimensions

@Suite @MainActor struct ExportDialogTests {
    private func settle(_ model: DocumentModel) async throws {
        try await Task.sleep(for: .milliseconds(5))
        for _ in 0..<1000 where model.isRegenerating || model.result == nil { try await Task.sleep(for: .milliseconds(5)) }
    }

    private func twoBoxes() -> CADDocument {
        var d = CADDocument()
        d.features = [Feature(id: "a", name: "Box1", .primitive(PrimitiveFeature(kind: .box, plane: .xy))),
                      Feature(id: "b", name: "Box2", .primitive(PrimitiveFeature(kind: .box, plane: .xy, operation: .newBody)))]
        return d
    }

    private func tempFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dimensions-export-dialog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func individualPartsGetOneFileEachNamedAfterTheBody() async throws {
        let model = DocumentModel(document: twoBoxes())
        try await settle(model)
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        for format in ExportFormat.allCases {
            let written = model.writeIndividually(model.bodies, format: format, into: dir)
            #expect(written.map(\.lastPathComponent).sorted() == ["Body1.\(format.fileExtension)", "Body2.\(format.fileExtension)"])
            for url in written { #expect((try? Data(contentsOf: url).count) ?? 0 > 100) }
        }
    }

    @Test func fileNamesAreSafeDifferentAndNeverOverExistingFiles() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("x".utf8).write(to: dir.appendingPathComponent("Lid.stl"))
        let urls = DocumentModel.exportFileURLs(for: ["Lid", "Base", "base", "a/b"], extension: "stl", in: dir)
        #expect(urls.map(\.lastPathComponent) == ["Lid 2.stl", "Base.stl", "base 2.stl", "b.stl"])
    }

    @Test func cancellingTheDialogWritesNothing() async throws {
        let model = DocumentModel(document: twoBoxes())
        try await settle(model)
        var asked: Int?
        var offered: Bool?
        model.exportChoice = { count, layOut, _ in asked = count; offered = layOut; return nil }
        model.exportWithDialog()
        #expect(asked == 2 && offered == true)
        #expect(model.alert == nil)
        #expect(model.savedFiles == nil, "nothing was saved, so nothing says so")
    }

    /// Print writes what it shows: the hidden body stays out, and there is no asking how it should lie.
    @Test func inPrintTheExportIsWhatIsShown() async throws {
        let model = DocumentModel(document: twoBoxes())
        try await settle(model)
        model.setHidden([model.bodies[0].id], true)
        model.setWorkspace(.print)
        var asked: (Int, Bool)?
        model.exportChoice = { count, layOut, _ in asked = (count, layOut); return nil }
        model.exportWithDialog()
        #expect(asked?.0 == 1 && asked?.1 == false)

        model.setHidden([model.bodies[1].id], true)
        asked = nil
        model.exportWithDialog()
        #expect(asked == nil && model.alert?.title == "Every body is hidden")
    }

    /// The note that says where the file went is only true while the part is still the one in the file.
    @Test func theSavedNoteGoesWhenThePartChanges() async throws {
        let model = DocumentModel(document: twoBoxes())
        try await settle(model)
        let file = URL(fileURLWithPath: "/tmp/hook.stl")
        model.lastExport = (model.documentRevision, [file])
        #expect(model.savedFiles == [file])
        #expect(model.savedFilesWords([file]).hasPrefix("Saved hook.stl in "))
        #expect(model.savedFilesWords([file, file]).hasPrefix("Saved 2 files in "))
        model.mutate("Change") { $0.features[0].name = "Other" }
        #expect(model.savedFiles == nil)
    }

    @Test func nothingToExportSaysSoWithoutAsking() async throws {
        let model = DocumentModel(document: CADDocument())
        try await settle(model)
        var asked = false
        model.exportChoice = { _, _, _ in asked = true; return nil }
        model.exportWithDialog()
        #expect(!asked && model.alert?.title == "There's nothing to export")
    }
}

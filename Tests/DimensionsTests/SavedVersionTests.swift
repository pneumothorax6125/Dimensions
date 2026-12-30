// An assistant saved a part, changed it, and saved it under another name. Meanwhile macOS's own saving had written the change into the
// first file, and nobody was told. These tests use a real document with macOS's own saving, in a temporary folder and without a window.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import Foundation
import Testing
@testable import Dimensions

@Suite(.serialized) @MainActor struct SavedVersionTests {
    /// The window's document, as SwiftUI makes it: macOS saves it by itself into its own file.
    final class PartFile: NSDocument {
        var model: DocumentModel?
        override class var autosavesInPlace: Bool { true }
        override class var readableTypes: [String] { ["io.github.pneumothorax6125.dimensions.document"] }
        override class var writableTypes: [String] { readableTypes }
        override class func isNativeType(_ type: String) -> Bool { true }
        override func data(ofType typeName: String) throws -> Data { try #require(model).document.encoded() }
        override func read(from data: Data, ofType typeName: String) throws {}
    }

    @MainActor final class Trial {
        let folder: URL
        let rig = AIServiceTests.Rig()
        let id: String
        let model: DocumentModel
        let file = PartFile()
        let undoManager = UndoManager()

        init() async throws {
            // Not the system's temporary folder: macOS keeps no versions of files in there. Made for this test and removed by it.
            folder = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("dimensions-test-saved-version-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var part = CADDocument()
            part.parameters = [Parameter("Side", "10 mm")]
            (id, model) = await rig.open(part)
            file.model = model
            file.hasUndoManager = false  // without a window's events it misses changes, so they are counted here
            undoManager.groupsByEvent = false
            model.undoManager = undoManager
            let file = file
            model.hostDocument = { file }
        }

        func clean() { file.close(); try? FileManager.default.removeItem(at: folder) }
        func path(_ name: String) -> String { folder.appendingPathComponent(name + ".dimensions").path }
        func bytes(_ name: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path(name))) }
        func side(_ name: String) throws -> String? { try CADDocument.decode(bytes(name)).parameters.first?.expression }

        /// One change, as one undo step.
        func set(_ side: String) {
            undoManager.beginUndoGrouping()
            model.mutate("Change Parameter") { $0.parameters[0].expression = side }
            undoManager.endUndoGrouping()
            file.updateChangeCount(.changeDone)
        }

        func undo() {
            undoManager.undo()
            file.updateChangeCount(.changeUndone)
        }

        /// What macOS does by itself some 15 seconds after a change.
        func macOSSaves() async throws {
            try await Task.sleep(for: .seconds(2))  // it keeps no version of a file that was written only just now
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                file.autosave(withImplicitCancellability: false) { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                }
            }
        }

        /// save_document, as an assistant calls it; gives back its message.
        @discardableResult func save(_ arguments: [String: JSONValue]) async throws -> String {
            var all = arguments
            all["document_id"] = .string(id)
            let tool = try #require(AITools.make(service: rig.service).first { $0.name == "save_document" })
            return try await tool.handler(.object(all))["message"]?.string ?? ""
        }
    }

    @Test func aSaveUnderAnotherNameSaysTheFirstFileTookTheChange() async throws {
        let t = try await Trial()
        defer { t.clean() }
        try await t.save(["path": .string(t.path("first"))])
        t.set("20 mm")
        try await t.macOSSaves()
        #expect(try t.side("first") == "20 mm", "macOS saved the change by itself, as it should")
        t.set("30 mm")
        let before = try t.bytes("first")
        let message = try await t.save(["path": .string(t.path("second"))])
        #expect(try t.side("second") == "30 mm")
        #expect(try t.bytes("first") == before, "saving under another name doesn't touch the first file")
        #expect(message.contains("first.dimensions") && message.contains("saved_version"), "and the assistant is told: \(message)")
    }

    @Test func theVersionSavedOnPurposeCanBeWrittenToAFileOfItsOwn() async throws {
        let t = try await Trial()
        defer { t.clean() }
        try await t.save(["path": .string(t.path("first"))])
        t.set("20 mm")
        try await t.macOSSaves()
        let before = try t.bytes("first")
        try await t.save(["path": .string(t.path("as saved")), "saved_version": true])
        #expect(try t.side("as saved") == "10 mm")
        #expect(try t.bytes("first") == before)
        #expect(t.file.fileURL?.lastPathComponent == "first.dimensions" && t.model.document.parameters[0].expression == "20 mm", "the part stays as it is, on its own file")

        // Also after it has moved on to another file: that is when somebody notices.
        try await t.save(["path": .string(t.path("second"))])
        try await t.save(["path": .string(t.path("first as saved")), "saved_version": true, "of": .string(t.path("first"))])
        #expect(try t.side("first as saved") == "10 mm")
        #expect(try t.side("second") == "20 mm")
        await #expect(throws: AIError.self, "never over another file") {
            try await t.save(["path": .string(t.path("second")), "saved_version": true])
        }
        #expect(try t.side("second") == "20 mm")
    }

    /// A trial that was undone: macOS may have saved it in the meantime, and after Undo the part counts as unchanged.
    @Test func anUndoneTrialIsNotTakenForTheSavedVersion() async throws {
        let t = try await Trial()
        defer { t.clean() }
        try await t.save(["path": .string(t.path("first"))])
        t.set("20 mm")
        try await t.macOSSaves()
        t.undo()
        #expect(try t.side("first") == "20 mm")
        t.set("40 mm")
        try await t.macOSSaves()
        try await t.save(["path": .string(t.path("as saved")), "saved_version": true])
        #expect(try t.side("as saved") == "10 mm")
    }

    @Test func aSaveByHandCountsAsWell() async throws {
        let t = try await Trial()
        defer { t.clean() }
        try await t.save(["path": .string(t.path("first"))])
        t.set("20 mm")
        try await t.macOSSaves()
        t.set("30 mm")
        t.file.save(nil)  // ⌘S
        t.model.savedByHand = t.file.fileURL
        for _ in 0..<100 where try t.side("first") != "30 mm" { try await Task.sleep(for: .milliseconds(20)) }
        t.set("40 mm")
        try await t.macOSSaves()
        #expect(try t.side("first") == "40 mm")
        try await t.save(["path": .string(t.path("as saved")), "saved_version": true])
        #expect(try t.side("as saved") == "30 mm")

        let item = NSMenuItem(title: "Save…", action: nil, keyEquivalent: "s")
        #expect(SavedByHand.isSave(item))
        item.keyEquivalentModifierMask = [.command, .shift]
        #expect(!SavedByHand.isSave(item), "⇧⌘S is Duplicate")
    }

    @Test func normalSavingIsAsBefore() async throws {
        let t = try await Trial()
        defer { t.clean() }
        try await t.save(["path": .string(t.path("first"))])
        t.set("20 mm")
        #expect(try await t.save([:]) == "Saved to \(t.path("first")).")
        #expect(try t.side("first") == "20 mm" && !t.file.isDocumentEdited)
        // Saved on purpose again: that is the version that counts now, and nothing has happened to it since.
        t.set("30 mm")
        #expect(try await t.save(["path": .string(t.path("second"))]) == "Saved to \(t.path("second")).")
        #expect(try t.side("first") == "20 mm" && t.side("second") == "30 mm")
        try await t.save(["path": .string(t.path("as saved")), "saved_version": true])
        #expect(try t.side("as saved") == "30 mm")
    }
}
#endif

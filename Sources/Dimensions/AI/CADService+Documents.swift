// Making and saving parts: an assistant can open a new, empty part window and save a part to a file, as File ▸ New and File ▸ Save
// would, so the user does not have to do either by hand before and after a design.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import UniformTypeIdentifiers

struct DocumentFileResult: Encodable, Equatable {
    var success = true
    var documentId: String
    var message: String
    /// Where the part is saved; nil while it has never been saved.
    var path: String?
}

extension CADService {
    /// Opens a new, empty part in a window (a tab beside the front one) and gives back its id once it is ready. `name` names it until
    /// it is saved.
    func newDocument(name: String?) async throws -> DocumentFileResult {
        let before = Set(registry.documents.map(\.id))
        PartWindows.open { NSDocumentController.shared.newDocument(nil) }
        for _ in 0..<200 {
            if let made = registry.documents.first(where: { !before.contains($0.id) }), made.model.hostDocument() != nil {
                if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { made.model.nameHostDocument(name) }
                registry.activate(made.model)
                return DocumentFileResult(documentId: made.id, message: "A new part is open" + (name.map { " as \"\($0)\"" } ?? "")
                                          + ". Build in it with document_id \(made.id); save it with save_document.", path: nil)
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw AIError(.internalError, "The new part's window did not open.", reason: "Ask the user to open a new tab (⌘N) and try list_documents.")
    }

    /// Saves a part: to `path` (a new file, which then becomes the part's file), or to the file it already has.
    func saveDocument(documentID: String?, path: String?) async throws -> DocumentFileResult {
        let (id, model) = try resolve(documentID)
        await model.rebuilt()
        guard let document = model.hostDocument() else {
            throw AIError(.internalError, "The part's window was not found, so it cannot be saved from here.", reason: "Ask the user to press ⌘S.")
        }
        let target: URL
        let operation: NSDocument.SaveOperationType
        if let path {
            var url = try Self.savePath(path)
            if !["dimensions", "simplmaker"].contains(url.pathExtension.lowercased()) { url.appendPathExtension("dimensions") }
            guard url != document.fileURL else { return try await saveDocument(documentID: id, path: nil) }
            guard !FileManager.default.fileExists(atPath: url.path) else {
                throw AIError(.invalidArguments, "There is already a file at \(url.path).", reason: "Pick another name: a part is never saved over another file.")
            }
            target = url
            operation = .saveAsOperation
        } else {
            guard let url = document.fileURL else {
                throw AIError(.invalidArguments, "The part has never been saved, so it needs a path.",
                              reason: "Pass path, an absolute path such as \"/Users/<name>/Documents/Key holder.dimensions\". Ask the user where they keep their parts.")
            }
            target = url
            operation = .saveOperation
        }
        // A new file takes the type its name says; saving in place keeps the part's own (an old .simplmaker stays one).
        let type = operation == .saveAsOperation
            ? (target.pathExtension.lowercased() == "simplmaker" ? UTType.simplMakerPart : UTType.dimensionsPart).identifier
            : document.fileType ?? UTType.dimensionsPart.identifier
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            document.save(to: target, ofType: type, for: operation) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        return DocumentFileResult(documentId: id, message: "Saved to \(target.path).", path: target.path)
    }

    /// An absolute path to save to, in a folder that exists.
    static func savePath(_ text: String) throws -> URL {
        let expanded = (text as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else {
            throw AIError(.invalidArguments, "path must be absolute, such as \"/Users/<name>/Documents/Part.dimensions\".")
        }
        let url = URL(fileURLWithPath: expanded)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isFolder), isFolder.boolValue else {
            throw AIError(.invalidArguments, "The folder \(url.deletingLastPathComponent().path) does not exist.")
        }
        return url
    }
}

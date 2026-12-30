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
                if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { made.model.namePart(name) }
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
        let earlier = operation == .saveAsOperation ? document.fileURL : nil
        let type = operation == .saveAsOperation
            ? (target.pathExtension.lowercased() == "simplmaker" ? UTType.simplMakerPart : UTType.dimensionsPart).identifier
            : document.fileType ?? UTType.dimensionsPart.identifier
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            document.save(to: target, ofType: type, for: operation) { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
        }
        model.savedOnPurpose(to: target)
        var message = "Saved to \(target.path)."
        if let earlier, model.tookLaterChanges(earlier) {
            message += " \(earlier.lastPathComponent) was left alone, but it already holds changes made after it was last saved: macOS saves by itself. "
                + (await model.savedVersion(of: earlier) == nil
                    ? "The version that was saved could not be found."
                    : "To get the version that was saved, call save_document with saved_version true, of \"\(earlier.path)\" and a new path.")
        }
        return DocumentFileResult(documentId: id, message: message, path: target.path)
    }

    /// Writes the version of a part that was last saved on purpose to a new file: not the part as it is now, nor what macOS has saved by
    /// itself since. The part stays as it is, on its own file. `of` is one of the files it was saved as; left out, the one it has.
    func writeSavedVersion(documentID: String?, of file: String?, path: String?) async throws -> DocumentFileResult {
        let (id, model) = try resolve(documentID)
        guard let path else { throw AIError(.invalidArguments, "saved_version needs path, the new file to write that version to.") }
        let target = try Self.newFile(path)
        guard let source = file.map({ URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }) ?? model.hostDocument()?.fileURL else {
            throw AIError(.invalidArguments, "The part has never been saved, so there is no saved version of it.")
        }
        guard let version = await model.savedVersion(of: source) else {
            throw AIError(.invalidArguments, "The saved version of \(source.path) could not be found.",
                          reason: "Only files this part was saved as since it was opened are known here. The user can look in File ▸ Revert To.")
        }
        try Data(contentsOf: version).write(to: target, options: .withoutOverwriting)
        return DocumentFileResult(documentId: id, message: "Wrote the version of \(source.lastPathComponent) that was last saved on purpose to \(target.path). "
                                  + "The open part and its own file are unchanged.", path: target.path)
    }

    /// The file for a path that is to be written new, with its extension.
    static func newFile(_ path: String) throws -> URL {
        var url = try savePath(path)
        if !["dimensions", "simplmaker"].contains(url.pathExtension.lowercased()) { url.appendPathExtension("dimensions") }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw AIError(.invalidArguments, "There is already a file at \(url.path).", reason: "Pick another name: a part is never saved over another file.")
        }
        return url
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

// Which version of a part was saved on purpose. macOS saves a changed part by itself into the same file, so what the file holds may be
// newer than what somebody saved. The version saved on purpose stays in macOS's own store of versions (File ▸ Revert To shows it);
// this remembers which one it is, by the file's date. Nothing here writes to a file.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import Foundation

extension DocumentModel {
    static func dateOnDisk(_ file: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// Called before every change. The first one after opening the part, or after saving it with ⌘S, finds in the file what was saved on
    /// purpose; later ones may find what macOS has saved since. (`isDocumentEdited` can't tell: macOS's own saving clears it too.)
    func noteSavedVersion() {
        guard let file = hostDocument()?.fileURL, savedVersions[file] == nil || savedByHand == file, let date = Self.dateOnDisk(file) else { return }
        savedVersions[file] = date
        savedByHand = nil
    }

    /// The part was just saved to `file` on purpose.
    func savedOnPurpose(to file: URL) {
        savedVersions[file] = Self.dateOnDisk(file)
        savedByHand = nil
    }

    /// The part's file was renamed or moved (not saved under another name: then the old one is still there).
    func savedVersionMoved(from old: URL?, to new: URL?) {
        guard let old, let new, old != new, !FileManager.default.fileExists(atPath: old.path) else { return }
        if let saved = savedVersions.removeValue(forKey: old) { savedVersions[new] = saved }
        if savedByHand == old { savedByHand = new }
    }

    /// Whether macOS has written later changes into `file` since it was saved on purpose; false when that isn't known.
    func tookLaterChanges(_ file: URL) -> Bool {
        guard savedByHand != file, let saved = savedVersions[file], let now = Self.dateOnDisk(file) else { return false }
        return now != saved
    }

    /// Where the version of `file` that was saved on purpose can be read: the file itself, or macOS's copy of it. Nil if it isn't there.
    /// macOS files its copy a moment after it has saved, so this waits for it a little.
    func savedVersion(of file: URL) async -> URL? {
        for _ in 0..<20 {
            if let found = savedVersionNow(of: file) { return found }
            guard savedVersions[file] != nil else { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private func savedVersionNow(of file: URL) -> URL? {
        guard savedByHand != file, let saved = savedVersions[file] else {
            return hostDocument()?.fileURL == file ? file : nil  // nothing changed since it was opened or saved
        }
        if Self.dateOnDisk(file) == saved { return file }
        return (NSFileVersion.otherVersionsOfItem(at: file) ?? [])
            .filter { abs(($0.modificationDate ?? .distantPast).timeIntervalSince(saved)) < 0.01 }
            .first { FileManager.default.isReadableFile(atPath: $0.url.path) }?.url
    }
}

/// Hears File ▸ Save (⌘S), which goes straight from the menu to the window's document.
@MainActor final class SavedByHand {
    static let shared = SavedByHand()
    private var watcher: (any NSObjectProtocol)?

    /// By its action, or by its key where SwiftUI has put an action of its own in front.
    static func isSave(_ item: NSMenuItem) -> Bool {
        item.action == #selector(NSDocument.save(_:))
            || item.keyEquivalent == "s" && item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == .command
    }

    func start() {
        guard watcher == nil else { return }
        watcher = NotificationCenter.default.addObserver(forName: NSMenu.didSendActionNotification, object: nil, queue: .main) { note in
            nonisolated(unsafe) let sent = note.userInfo?["MenuItem"] as? NSMenuItem
            MainActor.assumeIsolated {
                guard let sent, Self.isSave(sent), let document = NSDocumentController.shared.currentDocument else { return }
                for (_, model) in DocumentRegistry.shared.documents where model.hostDocument() === document { model.savedByHand = document.fileURL }
            }
        }
    }
}
#endif

// What the app says when a file can't be written: what to do about it, not the system's or the kernel's own words. Shared by the Mac
// and the iPad app.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADKernel
import Foundation

extension AlertInfo {
    /// Why `file` was not written, as far as can be told from its folder.
    static func notSaved(_ file: URL, because error: (any Error)? = nil) -> AlertInfo {
        let folder = file.deletingLastPathComponent()
        let title = "\(file.lastPathComponent) couldn't be saved"
        if let open = error as? KernelError, open.isOpenMesh { return AlertInfo(title: title, message: open.message + ".") }
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            return AlertInfo(title: title, message: "Its folder is gone, or nothing can be saved in it. Export again and choose another folder.")
        }
        return AlertInfo(title: title, message: "Check that the disk isn't full and that the part has no step with a problem, then try again. "
            + "Another file format may work too.")
    }
}

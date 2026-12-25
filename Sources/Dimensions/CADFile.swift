// The document type for SwiftUI's DocumentGroup. It wraps the window's DocumentModel, so
// macOS provides New/Open/Open Recent/Save/Duplicate/Rename/Revert, autosave, versions and the
// "unsaved changes" prompt. The document is marked edited whenever the model registers undo.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import os
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A part saved by Dimensions (.dimensions).
    static let dimensionsPart = UTType(exportedAs: "io.github.pneumothorax6125.dimensions.document", conformingTo: .json)
    /// A part saved by SimplMaker, or by Dimensions before it had its own type (.simplmaker): the same JSON. Opened, and saved
    /// back as it is, so a part keeps its file.
    static let simplMakerPart = UTType(importedAs: "com.simplmaker.document", conformingTo: .json)
    /// Both, for open panels and file drops.
    static let parts: [UTType] = [.dimensionsPart, .simplMakerPart]
}

final class CADFile: ReferenceFileDocument, @unchecked Sendable {
    typealias Snapshot = CADDocument

    /// The first is the type of a new part.
    static var readableContentTypes: [UTType] { UTType.parts }

    /// The document as read from disk (or the template for a new document).
    private let initial: CADDocument
    @MainActor private var modelStorage: DocumentModel?
    /// The model's latest document, readable from any thread. SwiftUI takes snapshots on a
    /// background thread, where touching the main-actor model would crash.
    private let latest: OSAllocatedUnfairLock<CADDocument>
    /// The window opens with the tutorial's card showing (the Start page's tutorial link, or Help ▸ Tutorial).
    private let startsTutorial: Bool
    /// The window opens in Design, not on the Start page (a part made on purpose, from the Start page's New Part, ⌘N or a new tab).
    private let startsInDesign: Bool
    /// A STEP or STL file the new part is to import once its window is up (the part was opened from that file).
    private let importing: URL?
    @MainActor private var guideStorage: TutorialGuide?
    /// A picture of the part (PNG), stored in the file for Finder's Quick Look: the one read from the file until the part changes,
    /// then the latest drawn. Readable from any thread, like `latest`.
    private let thumbnail = OSAllocatedUnfairLock<Data?>(initialState: nil)
    @MainActor private var thumbnailTask: Task<Void, Never>?
    /// The file this document is shown from (nil until it is saved), where the Start page's recent parts keep the latest picture (see `RecentPictures`).
    @MainActor var fileURL: URL?

    init(document: CADDocument = CADDocument(), tutorial: Bool = false, startsInDesign: Bool = false, importing: URL? = nil) {
        initial = document
        startsTutorial = tutorial
        self.startsInDesign = startsInDesign || importing != nil
        self.importing = importing
        latest = OSAllocatedUnfairLock(initialState: document)
    }

    /// A document from a file's bytes. `tutorial` opens it with the tutorial's card showing.
    init(data: Data, tutorial: Bool = false) throws {
        initial = try CADDocument.decode(data)
        startsTutorial = tutorial
        startsInDesign = false
        importing = nil
        latest = OSAllocatedUnfairLock(initialState: initial)
        thumbnail.withLock { $0 = CADDocument.thumbnail(in: data) }
    }

    convenience init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        try self.init(data: data)
    }

    /// The file's bytes as they are now, for an app that writes the file itself (the iPad's, which has no DocumentGroup).
    /// Readable from any thread, like `snapshot`.
    func encodedData() throws -> Data {
        try latest.withLock { $0 }.encoded(thumbnail: thumbnail.withLock { $0 })
    }

    /// The live model for this document's window, created on first use.
    @MainActor var model: DocumentModel {
        if let m = modelStorage { return m }
        let m = DocumentModel(document: initial)
        m.renderKeeper.join(m)
        if startsInDesign { m.workspace = .design }
        m.pendingImport = importing
        m.onDocumentChange = { [weak self, latest] doc in
            latest.withLock { $0 = doc }
            Task { @MainActor in self?.scheduleThumbnail() }
        }
        #if os(macOS)
        if AIFeature.isAvailable { DocumentRegistry.shared.register(m) }  // the AI interface can now name this document
        #endif
        m.thumbnailPNG = thumbnail.withLock { $0 }  // the picture stored in the file, until a new one is drawn
        modelStorage = m
        return m
    }

    /// The tutorial's guide for this document's window (showing only when asked for).
    @MainActor var guide: TutorialGuide {
        if let g = guideStorage { return g }
        let g = TutorialGuide(active: startsTutorial)
        guideStorage = g
        return g
    }

    /// A picture of the part drawn by the platform's own viewport (the iPad's), to be stored in the file the next time it is saved.
    func updateThumbnail(_ png: Data?) { thumbnail.withLock { $0 = png } }

    /// Draws a new picture of the part now that its window is up (opened, or saved for the first time): the picture in an opened file is
    /// as old as its last save, and a file from an older version has none. The recent parts list shows this one.
    @MainActor func captureThumbnailOnOpen() { scheduleThumbnail(after: .milliseconds(400)) }

    /// Draws a new thumbnail once the part has been left alone for a moment (drawing is not free, and every edit changes it).
    @MainActor private func scheduleThumbnail(after delay: Duration = .seconds(1)) {
        thumbnailTask?.cancel()
        thumbnailTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let model = modelStorage else { return }
            await model.rebuilt()
            guard !Task.isCancelled else { return }
            #if os(macOS)
            let image = try? await ViewportSnapshot.render(model, direction: .iso, width: 512, height: 512, axes: false)
            guard !Task.isCancelled else { return }
            thumbnail.withLock { $0 = image?.png }  // nothing to show (an empty part) means no picture
            model.thumbnailPNG = image?.png
            if let fileURL { RecentPictures.store(image?.png, for: fileURL) }
            // A second picture on the dark palette, for the recent parts list in dark mode (the one stored in the file stays light).
            if let fileURL {
                var dark = SnapshotOptions()
                dark.dark = true
                let darkImage = try? await ViewportSnapshot.render(model, direction: .iso, width: 512, height: 512, axes: false, options: dark)
                RecentPictures.store(darkImage?.png, for: fileURL, dark: true)
            }
            #endif
        }
    }

    // SwiftUI calls snapshot on a background thread (autosave, Save), so it reads the locked copy.
    func snapshot(contentType: UTType) throws -> CADDocument {
        latest.withLock { $0 }
    }

    func fileWrapper(snapshot: CADDocument, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try snapshot.encoded(thumbnail: thumbnail.withLock { $0 }))
    }
}

extension FocusedValues {
    /// The model of the frontmost document window, for menu commands.
    @Entry var documentModel: DocumentModel?
    /// The tutorial guide of the frontmost document window, for Help ▸ Tutorial.
    @Entry var tutorialGuide: TutorialGuide?
}

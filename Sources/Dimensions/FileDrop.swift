// Dropping files on the window: a STEP, STL, SVG or DXF file dragged from Finder is imported the same way as
// File ▸ Import does it.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import os
import SwiftUI
import UniformTypeIdentifiers

/// The kinds of file the window takes by drop, and what each becomes.
enum DroppedFileKind {
    case model   // STEP, STL or 3MF: a body of its own
    case drawing // SVG or DXF: a sketch

    static let modelExtensions = ["step", "stp", "stl", "3mf"]
    static let drawingExtensions = ["svg", "dxf"]
    static let allExtensions = modelExtensions + drawingExtensions
    /// Parts (SimplMaker's too): opened in a window of their own rather than imported.
    static let partExtensions = ["dimensions", "simplmaker"]

    init?(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if Self.modelExtensions.contains(ext) { self = .model }
        else if Self.drawingExtensions.contains(ext) { self = .drawing }
        else { return nil }
    }
}

extension DocumentModel {
    /// Imports the dropped files one after the other, each as File ▸ Import would, and opens dropped parts as File ▸ Open does.
    /// Files of other kinds are named in an alert.
    func importDropped(_ urls: [URL]) {
        let urls = urls.filter(\.isFileURL)
        guard !urls.isEmpty else { return }
        let known = urls.filter { DroppedFileKind($0) != nil }
        #if os(macOS)
        let parts = urls.filter { DroppedFileKind.partExtensions.contains($0.pathExtension.lowercased()) }
        #else
        let parts: [URL] = []
        #endif
        let unknown = urls.filter { !known.contains($0) && !parts.contains($0) }
        if !unknown.isEmpty {
            let names = unknown.prefix(3).map(\.lastPathComponent).joined(separator: ", ")
            alert = AlertInfo(title: unknown.count <= 3 ? "\(names) can't be imported" : "\(names) and \(unknown.count - 3) more can't be imported",
                              message: "Dimensions opens its own parts, and imports STEP (.step, .stp), STL (.stl) and 3MF (.3mf) files as bodies, and SVG and DXF files as sketches.")
        }
        #if os(macOS)
        if !parts.isEmpty { openParts(parts) }
        #endif
        guard !known.isEmpty else { return }
        Task {
            for url in known {
                switch DroppedFileKind(url) {
                case .model?: await importSTEP(from: url)
                case .drawing?: await importSVG(from: url)
                case nil: break
                }
            }
        }
    }

    /// Reads the file URLs out of what was dropped, then imports them. True if there was anything to read.
    func importDropped(providers: [NSItemProvider]) -> Bool {
        let providers = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                let url: URL? = await withCheckedContinuation { continuation in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                        continuation.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                    }
                }
                if let url { urls.append(url) }
            }
            importDropped(urls)
        }
        return true
    }
}

/// A frame round the window while files are dragged over it that can be imported.
struct FileDropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: DS.Radius.xl2)
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .background(Color.accentColor.opacity(0.06))
            .padding(4)
            .allowsHitTesting(false)
            .transition(.opacity)
    }
}

#if os(macOS)
/// Files to open: from File ▸ Open…, a double-click or Open With in Finder, a drop on the Dock icon. A STEP or STL file becomes a
/// new, unsaved part with the file imported in it (the file is only read, never written); anything else is a part to open.
enum OpenedFiles {
    /// STEP and STL files waiting for the new part that takes them. Locked: the DocumentGroup makes new parts off the main thread.
    private static let waiting = OSAllocatedUnfairLock<[URL]>(initialState: [])

    static func nextModel() -> URL? { waiting.withLock { $0.isEmpty ? nil : $0.removeFirst() } }

    /// File ▸ Open… and the Start page's Open…. The system's own panel only offers parts, so this one stands in for it.
    @MainActor static func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = UTType.parts + DroppedFileKind.modelExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { open(panel.urls) }
    }

    @MainActor static func open(_ urls: [URL]) {
        for url in urls {
            if DroppedFileKind(url) == .model {
                waiting.withLock { $0.append(url) }
                PartWindows.open { NSDocumentController.shared.newDocument(nil) }
            } else {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error { Task { @MainActor in _ = NSApp.presentError(error) } }
                }
            }
        }
    }
}
#endif

// Edit ▸ Copy and Paste for bodies. A copied body travels as a STEP file on the pasteboard, so it can be
// pasted into the same part, another part or another window, and comes back as an Import body (its
// history stays behind, as with any imported part).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import CADCore
import CADKernel
import simd

#if os(macOS)
typealias BodyPasteboard = NSPasteboard

extension NSPasteboard.PasteboardType {
    /// Bodies copied from Dimensions: a JSON list of `CopiedBody`.
    static let dimensionsBodies = NSPasteboard.PasteboardType("io.github.pneumothorax6125.dimensions.bodies")
}

extension NSPasteboard {
    var bodiesData: Data? { data(forType: .dimensionsBodies) }
    func setBodiesData(_ data: Data) { clearContents(); setData(data, forType: .dimensionsBodies) }
}
#else
typealias BodyPasteboard = UIPasteboard

extension UIPasteboard {
    /// Bodies copied from Dimensions: a JSON list of `CopiedBody`.
    static let dimensionsBodiesType = "io.github.pneumothorax6125.dimensions.bodies"
    var bodiesData: Data? { data(forPasteboardType: Self.dimensionsBodiesType) }
    func setBodiesData(_ data: Data) { setData(data, forPasteboardType: Self.dimensionsBodiesType) }
}
#endif

/// One body on the pasteboard.
struct CopiedBody: Codable {
    var name: String
    var color: BodyColor?
    /// Plastic, metal, glass or wood (absent when it was plain, and in anything copied before materials existed).
    var material: BodyMaterial?
    /// The roughness it was given (absent: its material's own).
    var roughness: Double?
    /// How see-through it was (absent: solid).
    var opacity: Double?
    /// It stands for a real thing and is never printed (absent: part of the print).
    var reference: Bool?
    /// The filament chosen for it (absent: none).
    var filament: String?
    /// The looks of its own faces, by the face's place in the STEP file: the copy's faces have names of their own.
    var faces: [Int: FaceAppearance]?
    /// The body as a STEP file.
    var step: Data
    /// The part file it was copied from and its id there, for pasting it linked (absent: that part had no file yet).
    var file: String?
    var body: FeatureID?
}

/// A body on its way into the part: what it is called and looks like, and the import step that makes it.
struct BroughtBody: Sendable {
    var id: FeatureID
    var copy: CopiedBody
    var step: ImportFeature
}

extension DocumentModel {
    /// The bodies a copy takes, in the order they were made: the ones selected whole, or owning a picked
    /// face or edge; else the body of the feature open for editing.
    var copyableBodies: [FeatureID] {
        var ids = Set<FeatureID>()
        for pick in selection where pick.isFace || pick.isEdge {
            if let id = meshes[safe: pick.body]?.id { ids.insert(id) }
        }
        if ids.isEmpty, let id = selectedFeature, document.features.first(where: { $0.id == id })?.createsBody == true { ids.insert(id) }
        return (result?.bodies ?? []).map(\.id).filter(ids.contains)
    }

    static func pasteboardHasBodies(_ pasteboard: BodyPasteboard = .general) -> Bool {
        pasteboard.bodiesData != nil
    }

    /// Puts the selected bodies on the pasteboard. False if there are none to take (nothing is changed then).
    @discardableResult
    func copyBodies(to pasteboard: BodyPasteboard = .general) -> Bool {
        guard sketchSession == nil else { return false }
        let wanted = copyableBodies.compactMap { id in bodies.first { $0.id == id } }
        guard !wanted.isEmpty else { return false }
        do {
            let copied = try wanted.map { b in
                let step = try Self.stepData(of: b.body)
                return CopiedBody(name: b.name, color: document.bodyColors[b.id], material: document.bodyMaterials[b.id], roughness: document.bodyRoughness[b.id], opacity: document.bodyOpacity[b.id],
                                  reference: isReference(b.id) ? true : nil, filament: filamentLine(of: b.id),
                                  faces: Self.faceLooks(document.faceAppearance[b.id] ?? [:], of: b.body, in: step), step: step,
                                  file: fileURL?.path, body: fileURL == nil ? nil : b.id)
            }
            pasteboard.setBodiesData(try JSONEncoder().encode(copied))
            return true
        } catch {
            alert = AlertInfo(title: "The bodies couldn't be copied", message: "\(error)")
            return false
        }
    }

    /// Adds the bodies on the pasteboard to the timeline, where they were (on top of the originals, if
    /// those are still there), and opens the Move tool on them. False if the pasteboard holds none.
    @discardableResult
    func pasteBodies(from pasteboard: BodyPasteboard = .general) -> Bool {
        guard sketchSession == nil, let data = pasteboard.bodiesData,
              let copied = try? JSONDecoder().decode([CopiedBody].self, from: data), !copied.isEmpty else { return false }
        pendingTool = nil
        var pasted: [BroughtBody] = []
        for body in copied {
            let id = IDs.make()
            guard (try? Regenerator.importedBody(body.step, featureID: id)) != nil else { continue }  // not a body we can read
            pasted.append(BroughtBody(id: id, copy: body, step: ImportFeature(fileName: "\(body.name).step", data: body.step)))
        }
        guard !pasted.isEmpty else { return false }
        return bringIn(pasted, named: "Import", action: pasted.count == 1 ? "Paste Body" : "Paste Bodies")
    }

    /// Adds bodies from elsewhere to the timeline, each as an import step called `stepName`, with their names and looks.
    @discardableResult
    func bringIn(_ brought: [BroughtBody], named stepName: String, action: String, note: String? = nil) -> Bool {
        var taken = Set(bodies.map(\.name))
        // Straight into Move, so the bodies can be slid off the originals right away: one step to undo, or to cancel.
        let move = Feature(name: document.nextName(DesignTool.move.rawValue), .move(MoveFeature(
            bodies: brought.map(\.id), sketches: [], arrow: .x, rotating: false)))
        add(move, action: action, bringing: brought.map(\.id), note: note) { doc in
            for item in brought {
                let id = item.id, body = item.copy
                var name = body.name, n = 1
                while taken.contains(name) { n += 1; name = "\(body.name) copy" + (n > 2 ? " \(n - 1)" : "") }
                taken.insert(name)
                doc.insertAtMarker(Feature(id: id, name: doc.nextName(stepName), .importBody(item.step)))
                doc.bodyNames[id] = name
                if let color = body.color { doc.bodyColors[id] = color }
                if let material = body.material { doc.bodyMaterials[id] = material }
                if let roughness = body.roughness { doc.bodyRoughness[id] = roughness }
                if let opacity = body.opacity { doc.bodyOpacity[id] = opacity }
                if body.reference == true { doc.referenceBodies.insert(id) }
                if let filament = body.filament { doc.bodyFilaments[id] = filament }
                if let faces = body.faces, let names = (try? Regenerator.importedBody(body.step, featureID: id, faceNames: item.step.faceNames))?.faceNames {
                    for (i, look) in faces { if let name = names[safe: i] { doc.faceAppearance[id, default: [:]][name] = look } }
                }
            }
        }
        return document.index(of: move.id) != nil
    }

    /// The looks of a body's faces, by the place each face has in the body's STEP file: found by where the face lies, as its name isn't
    /// in the file. Nil when there are none.
    private static func faceLooks(_ looks: [String: FaceAppearance], of body: KBody, in step: Data) -> [Int: FaceAppearance]? {
        guard !looks.isEmpty, let copy = try? Regenerator.importedBody(step, featureID: "copied") else { return nil }
        let places = copy.faceNames.map { try? copy.faceCenter($0) }
        var out: [Int: FaceAppearance] = [:]
        for (name, look) in looks {
            guard let here = try? body.faceCenter(name) else { continue }
            let far = places.map { $0.map { simd_distance($0, here) } ?? .infinity }
            if let i = far.indices.min(by: { far[$0] < far[$1] }), far[i] < 0.01 { out[i] = look }
        }
        return out.isEmpty ? nil : out
    }

    /// A body written out as STEP and read back as bytes.
    nonisolated static func stepData(of body: KBody) throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).step")
        defer { try? FileManager.default.removeItem(at: url) }
        try KBody.exportSTEP([body], to: url)
        return try Data(contentsOf: url)
    }
}

#if os(macOS)
/// Edit ▸ Cut, Copy, Paste and Select All. A text field being typed in gets them first, as it always did;
/// otherwise Copy and Paste work on the bodies.
@MainActor
enum EditCommands {
    private static var typingInText: Bool { NSApp.keyWindow?.firstResponder is NSText }

    static func copy(_ model: DocumentModel?) {
        if typingInText { send("copy:") } else if model?.copyBodies() != true { NSSound.beep() }
    }

    static func paste(_ model: DocumentModel?) {
        if typingInText { send("paste:") } else if model?.pasteBodies() != true { NSSound.beep() }
    }

    /// Bodies only; `pasteLinked` says itself why it can't.
    static func pasteLinked(_ model: DocumentModel?) {
        guard !typingInText, let model, model.sketchSession == nil, DocumentModel.pasteboardHasBodies() else { NSSound.beep(); return }
        Task { await model.pasteLinked() }
    }

    /// Cut is for text. A body is made by its step in the timeline, which other steps build on, so it isn't taken out this way: the
    /// beep says that nothing was cut.
    static func cut() {
        if !send("cut:") { NSSound.beep() }
    }

    /// False when nobody took it.
    @discardableResult
    static func send(_ action: String) -> Bool {
        NSApp.sendAction(Selector(action), to: nil, from: nil)
    }
}
#endif

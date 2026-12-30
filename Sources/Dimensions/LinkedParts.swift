// Linked parts: bodies of another part file, brought in as copies that can follow their original. A linked part is an import step that
// also knows where it came from (`PartLink`): the shape is in this document, so it opens in full without the original, and everything
// that works on an import works on it. The app only looks whether the original has changed (when the part opens and when its window
// comes to the front); the copy changes when the user says so, and the original is only ever read. Mac only: the iPad shows a linked
// part as the import it is.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import CADKernel
import CryptoKit
import simd
import SwiftUI
import UniformTypeIdentifiers

/// Where a link points: links to the same place are looked up once.
struct LinkPlace: Hashable, Sendable {
    var path: String
    var relativePath: String?
}

extension PartLink {
    var place: LinkPlace { LinkPlace(path: path, relativePath: relativePath) }

    /// Points the link at a file, for a part saved at `own` (nil: not saved yet).
    mutating func point(to url: URL, from own: URL?) {
        path = (url.standardizedFileURL.path as NSString).abbreviatingWithTildeInPath
        relativePath = own.map { LinkedParts.relativePath(to: url, from: $0.deletingLastPathComponent()) }
    }
}

/// What the last look at an original found.
struct SeenOriginal: Equatable, Sendable {
    /// When the file was written and how big it is: the same as last time means it needn't be read again.
    struct Stamp: Equatable, Sendable { var written: Date; var size: Int }
    /// Nil: there is no such file.
    var url: URL?
    var stamp: Stamp?
    var fileMark: String?
    /// Nil when the file is, byte for byte, the version that was taken: then there was no need to work it out.
    var designMark: String?
    /// Why the file can't be read.
    var problem: String?
}

/// How a linked part stands against its original.
enum LinkState: Equatable {
    case unchecked, current, changed, missing
    case unreadable(String)
}

/// Said when a linked part can't be brought in, updated or pointed to another file.
struct LinkProblem: Error { var message: String }

/// The file side of linked parts. Nothing here touches the window, so it all runs off the main thread: an original can be large.
enum LinkedParts {
    /// An original as it is on disk.
    struct Original: Sendable {
        var url: URL
        var stamp: SeenOriginal.Stamp?
        var document: CADDocument
        var fileMark: String
        var designMark: String
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    /// A body taken from an original, with what its faces are called there.
    struct Taken: Sendable {
        var id: FeatureID
        var faceNames: [String]
        var copy: CopiedBody
    }

    // MARK: finding the file

    /// The file a link points to, seen from the part's own file: beside it first (both may have been moved, or copied, together), then
    /// where it was. Nil when it is in neither place.
    static func find(_ place: LinkPlace, from own: URL?) -> URL? {
        var places: [URL] = []
        if let own, let relative = place.relativePath {
            places.append(own.deletingLastPathComponent().appendingPathComponent(relative).standardizedFileURL)
        }
        places.append(URL(fileURLWithPath: (place.path as NSString).expandingTildeInPath))
        return places.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// "../Phone/Case.dimensions": the way from a folder to a file.
    static func relativePath(to file: URL, from folder: URL) -> String {
        let to = file.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        let from = folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        var shared = 0
        while shared < min(to.count, from.count), to[shared] == from[shared] { shared += 1 }
        return (Array(repeating: "..", count: from.count - shared) + to[shared...]).joined(separator: "/")
    }

    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        if a.resolvingSymlinksInPath().standardizedFileURL.path == b.resolvingSymlinksInPath().standardizedFileURL.path { return true }
        func identity(_ url: URL) -> (any NSObjectProtocol)? { (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier }
        guard let x = identity(a), let y = identity(b) else { return false }
        return x.isEqual(y)
    }

    static func stamp(of url: URL) -> SeenOriginal.Stamp? {
        // Asked of the file system each time: a URL remembers its resource values.
        guard let found = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
              let written = found[.modificationDate] as? Date, let size = found[.size] as? Int else { return nil }
        return .init(written: written, size: size)
    }

    // MARK: reading it

    static func mark(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// A mark of the design alone: names, colours, what is hidden, notes and the picture in the file leave it as it is.
    static func designMark(_ document: CADDocument) throws -> String {
        var design = document.ignoringPresentation
        for i in design.parameters.indices {
            design.parameters[i].comment = ""
            design.parameters[i].toMeasure = false
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return mark(try encoder.encode(design))
    }

    static func read(_ url: URL) throws -> Original {
        let stamp = stamp(of: url)  // before the reading: saved meanwhile, it is looked at again
        let data = try Data(contentsOf: url)
        let document = try CADDocument.decode(data)
        return Original(url: url, stamp: stamp, document: document, fileMark: mark(data), designMark: try designMark(document))
    }

    /// Why a file couldn't be used, in a sentence.
    static func reason(_ error: any Error) -> String {
        switch error {
        case let e as LinkProblem: return e.message
        case is CADDocument.NewerFileError: return "It was saved by a newer version of Dimensions. Update Dimensions, then try again."
        case is DecodingError: return "The file is damaged, or it isn't a Dimensions part."
        case let e as KernelError: return "Its shape couldn't be read: \(e.message)."
        default: return error.localizedDescription
        }
    }

    /// Looks at an original. `known` is what the last look found, `taken` the marks of the versions that were taken from it.
    static func look(_ place: LinkPlace, from own: URL?, known: SeenOriginal?, taken: Set<String>) -> SeenOriginal {
        guard let url = find(place, from: own) else { return SeenOriginal() }
        let stamp = stamp(of: url)
        if let known, known.url == url, let stamp, known.stamp == stamp,
           known.problem != nil || known.designMark != nil || taken.allSatisfy({ $0 == known.fileMark }) { return known }
        var seen = SeenOriginal(url: url, stamp: stamp)
        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            seen.stamp = nil  // it may only be out of reach for now: tried again next time
            seen.problem = reason(error)
            return seen
        }
        seen.fileMark = mark(data)
        guard !taken.allSatisfy({ $0 == seen.fileMark }) else { return seen }
        do { seen.designMark = try designMark(CADDocument.decode(data)) } catch { seen.problem = reason(error) }
        return seen
    }

    /// Whether a part is made with a linked copy of the file at `own`, itself or through the parts linked in it.
    static func leadsBack(_ document: CADDocument, at url: URL, to own: URL) -> Bool {
        var seen: Set<String> = [url.standardizedFileURL.path]
        func search(_ document: CADDocument, at url: URL) -> Bool {
            for place in Set(document.partLinks.map(\.link.place)) {
                guard let next = find(place, from: url) else { continue }
                if sameFile(next, own) { return true }
                guard seen.insert(next.standardizedFileURL.path).inserted,
                      let deeper = (try? Data(contentsOf: next)).flatMap({ try? CADDocument.decode($0) }) else { continue }
                if search(deeper, at: next) { return true }
            }
            return false
        }
        return search(document, at: url)
    }

    /// Reads a file that is to be linked into the part at `own`: not that part itself, nor one made with it.
    static func readForLinking(_ url: URL, into own: URL?) throws -> Original {
        if let own, sameFile(url, own) {
            throw LinkProblem(message: "A part can't be linked to itself. Use Paste for a copy in the same part, or Pattern or Mirror for one that follows.")
        }
        let original = try read(url)
        if let own, leadsBack(original.document, at: url, to: own) {
            throw LinkProblem(message: "“\(original.name)” is itself made with a linked copy of this part. The two would follow each other in circles.")
        }
        return original
    }

    // MARK: taking bodies

    /// Builds the original and takes bodies of it: the ones asked for, or all it shows.
    static func take(_ wanted: Set<FeatureID>? = nil, of original: Original) throws -> [Taken] {
        guard KernelActivity.shared.begin() else { throw CancellationError() }  // the app is quitting
        defer { KernelActivity.shared.end() }
        let document = original.document
        let bodies = Regenerator.regenerate(document).bodies.filter {
            (wanted?.contains($0.id) ?? !document.hidden.contains($0.id)) && !$0.body.isEmpty
        }
        return try bodies.map { b in
            let step = try DocumentModel.stepData(of: b.body)
            let names = try sourceNames(of: b.body, in: step)
            let looks = document.faceAppearance[b.id] ?? [:]
            var faces: [Int: FaceAppearance] = [:]
            for (i, name) in names.enumerated() { if let look = looks[name] { faces[i] = look } }
            // "Body1" says nothing in another part: a body without a name of its own is called after its file.
            let name = document.bodyNames[b.id] ?? (bodies.count == 1 ? original.name : "\(original.name) \(b.name)")
            let copy = CopiedBody(name: name, color: document.bodyColors[b.id], material: document.bodyMaterials[b.id],
                                  roughness: document.bodyRoughness[b.id], opacity: document.bodyOpacity[b.id],
                                  reference: document.isReference(b.id) ? true : nil, filament: document.bodyFilaments[b.id],
                                  faces: faces.isEmpty ? nil : faces, step: step)
            // "|" stands between the two faces of an edge's name.
            return Taken(id: b.id, faceNames: names.map { $0.replacingOccurrences(of: "|", with: "+") }, copy: copy)
        }
    }

    /// What the faces of a body's STEP file are called in the body, in the file's order. They normally come back in the body's own
    /// order; it is checked by where each face lies and how big it is, since a wrong name would move a later step to another face.
    static func sourceNames(of body: KBody, in step: Data) throws -> [String] {
        typealias Place = (center: SIMD3<Double>, area: Double)
        func places(_ body: KBody) -> [Place?] {
            body.faceNames.map { name in
                guard let center = try? body.faceCenter(name), let area = try? body.measure(.face(name)).size else { return nil }
                return (center, area)
            }
        }
        func same(_ a: Place?, _ b: Place?) -> Bool {
            guard let a, let b else { return false }
            return simd_distance(a.center, b.center) < 0.01 && abs(a.area - b.area) < 0.01 + 0.001 * max(a.area, b.area)
        }
        let names = body.faceNames, own = places(body), read = places(try KBody.importModel(step, featureID: "taken"))
        if own.count == read.count, zip(own, read).allSatisfy({ same($0, $1) }) { return names }
        var free = Array(names.indices)
        return read.enumerated().map { i, place in
            guard let at = free.firstIndex(where: { same(own[$0], place) }) else { return "face\(i + 1)" }
            return names[free.remove(at: at)]
        }
    }
}

extension CADDocument {
    /// The steps that are linked parts, in timeline order.
    var partLinks: [(id: FeatureID, link: PartLink)] {
        features.compactMap { f in
            guard case .importBody(let i) = f.kind, let link = i.link else { return nil }
            return (f.id, link)
        }
    }

    mutating func updateLink(of id: FeatureID, _ change: (inout ImportFeature) -> Void) {
        guard let i = index(of: id), case .importBody(var f) = features[i].kind else { return }
        change(&f)
        features[i].kind = .importBody(f)
    }
}

extension DocumentModel {
    // MARK: bringing one in

    /// Asks for a part file and brings in the bodies it shows, linked.
    func insertLinkedPart() {
        guard !importInProgress(), let url = Self.choosePart("Insert", "Choose a Dimensions part. The bodies it shows are brought in as copies that can follow it.") else { return }
        Task { await insertLinkedPart(from: url) }
    }

    static func choosePart(_ prompt: String, _ message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = UTType.parts
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Brings in bodies of a part file (all it shows, unless told which) as linked parts, with the Move tool open on them. They stand
    /// as they do in their own part, also to each other. False if it can't be done (an alert says why).
    @discardableResult
    func insertLinkedPart(from url: URL, bodies wanted: Set<FeatureID>? = nil) async -> Bool {
        guard !importInProgress() else { return false }
        let name = url.deletingPathExtension().lastPathComponent
        isImporting = true
        importProgress = ImportProgress(title: "Bringing in the part…", detail: name, fraction: nil)
        defer { isImporting = false; importProgress = nil }
        let own = fileURL
        do {
            let (original, steps) = try await Task.detached(priority: .userInitiated) {
                let original = try LinkedParts.readForLinking(url, into: own)
                let taken = try LinkedParts.take(wanted, of: original)
                if let wanted, taken.count < wanted.count {
                    throw LinkProblem(message: "What you copied isn't in the saved file yet. Save “\(original.name)”, then paste again.")
                }
                guard !taken.isEmpty else { throw LinkProblem(message: "There are no bodies showing in “\(original.name)”.") }
                return (original, try taken.map { body in
                    var link = PartLink(path: "", body: body.id, fileMark: original.fileMark, designMark: original.designMark)
                    link.point(to: url, from: own)
                    let id = IDs.make()
                    _ = try Regenerator.importedBody(body.copy.step, featureID: id, faceNames: body.faceNames)  // kept for the rebuild
                    return BroughtBody(id: id, copy: body.copy, step: ImportFeature(fileName: url.lastPathComponent, data: body.copy.step,
                                                                                    faceNames: body.faceNames, link: link))
                })
            }.value
            if sketchSession != nil { finishSketch() }
            bringIn(steps, named: "Linked Part", action: "Insert Linked Part",
                    note: originalIsUnsaved(url) ? "“\(name)” is open with changes that aren't saved yet. This is the saved version." : nil)
            remember(original, for: steps.compactMap(\.step.link?.place))
            return true
        } catch {
            alert = AlertInfo(title: "“\(name)” couldn't be linked", message: LinkedParts.reason(error))
            return false
        }
    }

    /// Edit ▸ Paste as Linked Part: the bodies copied in another part, taken from its saved file.
    @discardableResult
    func pasteLinked(from pasteboard: BodyPasteboard = .general) async -> Bool {
        guard sketchSession == nil, let data = pasteboard.bodiesData,
              let copied = try? JSONDecoder().decode([CopiedBody].self, from: data), !copied.isEmpty else { return false }
        guard let file = copied.first?.file else {
            alert = AlertInfo(title: "This can't be linked yet", message: "The part it was copied from has no file to follow. Save that part, copy again, then paste.")
            return false
        }
        return await insertLinkedPart(from: URL(fileURLWithPath: file), bodies: Set(copied.compactMap(\.body)))
    }

    // MARK: noticing a change

    /// Looks whether the originals of the linked parts have changed: when the part opens and when its window comes to the front. A file
    /// that hasn't been written since the last look isn't read again.
    func checkOriginals() async {
        guard !document.partLinks.isEmpty else { return }
        guard !checkingOriginals else { checkOriginalsAgain = true; return }
        checkingOriginals = true
        defer { checkingOriginals = false }
        repeat {
            checkOriginalsAgain = false
            var taken: [LinkPlace: Set<String>] = [:]
            for (_, link) in document.partLinks { taken[link.place, default: []].insert(link.fileMark) }
            let places = taken, known = originals, own = fileURL
            let found = await Task.detached(priority: .utility) {
                var found: [LinkPlace: SeenOriginal] = [:]
                for (place, marks) in places { found[place] = LinkedParts.look(place, from: own, known: known[place], taken: marks) }
                return found
            }.value
            if found != originals { originals = found }
        } while checkOriginalsAgain
    }

    func linkState(_ link: PartLink) -> LinkState {
        guard let seen = originals[link.place] else { return .unchecked }
        guard seen.url != nil else { return .missing }
        if let problem = seen.problem { return .unreadable(problem) }
        return seen.fileMark == link.fileMark || seen.designMark == link.designMark ? .current : .changed
    }

    /// The originals with a newer version than the one that is in here.
    var changedOriginals: [URL] {
        var urls: [URL] = []
        for (_, link) in document.partLinks where linkState(link) == .changed {
            if let url = originals[link.place]?.url, !urls.contains(url) { urls.append(url) }
        }
        return urls
    }

    /// The ones to tell about: not those the user has put off, until they change again.
    var originalsToTell: [URL] {
        changedOriginals.filter { url in !originals.values.contains { $0.url == url && $0.fileMark == originalsPutOff[url] } }
    }

    func putOffOriginals() {
        for url in originalsToTell { originalsPutOff[url] = originals.values.first { $0.url == url }?.fileMark }
    }

    private func remember(_ original: LinkedParts.Original, for places: [LinkPlace]) {
        for place in places {
            originals[place] = SeenOriginal(url: original.url, stamp: original.stamp, fileMark: original.fileMark, designMark: original.designMark)
        }
    }

    // MARK: updating

    /// Brings the copies of these originals up to date (all that have changed, unless told which), as one step to undo. Every body from
    /// the same original is updated with it, so there are never two versions of one part side by side. Where the user put them, their
    /// colours and names stay. False if nothing was updated.
    @discardableResult
    func updateLinkedParts(_ urls: [URL]? = nil) async -> Bool {
        guard !importInProgress() else { return false }
        let urls = urls ?? changedOriginals
        guard !urls.isEmpty else { return false }
        isImporting = true
        let own = fileURL, brokenBefore = Set(brokenSteps)
        var fresh: [(original: LinkedParts.Original, steps: [FeatureID: ImportFeature])] = [], problems: [String] = []
        for url in urls {
            let name = url.deletingPathExtension().lastPathComponent
            importProgress = ImportProgress(title: "Updating the linked part…", detail: name, fraction: nil)
            let links = document.partLinks.filter { originals[$0.link.place]?.url == url }
            do {
                let (original, steps) = try await Task.detached(priority: .userInitiated) {
                    let original = try LinkedParts.readForLinking(url, into: own)
                    let taken = try LinkedParts.take(Set(links.map(\.link.body)), of: original)
                    var steps: [FeatureID: ImportFeature] = [:]
                    for (id, old) in links {
                        guard let body = taken.first(where: { $0.id == old.body }) else { continue }
                        _ = try Regenerator.importedBody(body.copy.step, featureID: id, faceNames: body.faceNames)  // kept for the rebuild
                        var link = old
                        link.point(to: url, from: own)
                        link.fileMark = original.fileMark
                        link.designMark = original.designMark
                        steps[id] = ImportFeature(fileName: url.lastPathComponent, data: body.copy.step, faceNames: body.faceNames, link: link)
                    }
                    return (original, steps)
                }.value
                let gone = links.filter { steps[$0.id] == nil }.map { "“\(bodyName($0.id))”" }
                if !gone.isEmpty {
                    problems.append("\(ListFormatter.localizedString(byJoining: gone)) \(gone.count == 1 ? "is" : "are") no longer in “\(name)”. "
                                    + "The copy here stays as it was.")
                }
                fresh.append((original, steps))
            } catch {
                problems.append("“\(name)”: \(LinkedParts.reason(error)) The copy here stays as it was.")
            }
        }
        isImporting = false
        importProgress = nil
        let count = fresh.reduce(0) { $0 + $1.steps.count }
        if count > 0 {
            if sketchSession != nil { finishSketch() }
            pendingTool = nil
            let turningPoints = turningPoints(of: Set(fresh.flatMap(\.steps.keys)))
            mutate(urls.count == 1 ? "Update Linked Part" : "Update Linked Parts") { doc in
                for (id, point) in turningPoints {
                    guard let i = doc.index(of: id), case .move(var m) = doc.features[i].kind else { continue }
                    m.pivot = [point.x, point.y, point.z].map { formatDimension($0, kind: .length) }
                    doc.features[i].kind = .move(m)
                }
                for (_, steps) in fresh {
                    // A link broken, or a step deleted, while the file was being read stays that way.
                    for (id, step) in steps { doc.updateLink(of: id) { if $0.link != nil { $0 = step } } }
                }
            }
            keepQuietAboutSteps()  // named below, with what else the update found
            for (original, steps) in fresh { remember(original, for: steps.values.compactMap(\.link?.place)) }
            await rebuilt()
            // A step that lost its face says so in the timeline, as after any change; here the update is why.
            let lost = brokenSteps.filter { !brokenBefore.contains($0) }.map(featureName)
            if !lost.isEmpty {
                problems.append("\(ListFormatter.localizedString(byJoining: lost)) \(lost.count == 1 ? "doesn't" : "don't") work with the new version. "
                                + "Click \(lost.count == 1 ? "it" : "them") in the timeline to see why, or undo the update.")
            }
        }
        if !problems.isEmpty {
            alert = AlertInfo(title: count > 0 ? "Updated, but something needs a look" : "The linked part wasn't updated",
                              message: problems.joined(separator: "\n\n"))
        }
        return count > 0
    }

    /// Where the moves that turn these bodies about their middle turn them now. A new version with another middle would come out
    /// shifted, though nobody moved it: the update keeps them turning about the point they did.
    private func turningPoints(of bodies: Set<FeatureID>) -> [FeatureID: SIMD3<Double>] {
        var points: [FeatureID: SIMD3<Double>] = [:]
        for feature in document.features {
            guard case .move(let m) = feature.kind, m.pivot == nil, transformValues(m).turn != .zero,
                  m.bodies.contains(where: { bodies.contains(Regenerator.rootBody($0)) }), let middle = moveInputMiddle(feature.id) else { continue }
            points[feature.id] = middle
        }
        return points
    }

    // MARK: changing the link

    /// Makes a linked part a plain copy: it stays as it is, and no longer follows anything.
    func breakLink(_ id: FeatureID) {
        mutate("Break Link") { doc in
            doc.updateLink(of: id) { $0.link = nil }  // the faces keep their names: later steps go by them
            if let i = doc.index(of: id), doc.features[i].name.hasPrefix("Linked Part") { doc.features[i].name = doc.nextName("Import") }
        }
    }

    /// Asks where the original of a linked part is now.
    func findOriginal(_ id: FeatureID) {
        guard let link = link(of: id), let url = Self.choosePart("Choose", "Choose the part “\(Self.fileName(link))” is now, wherever it was moved or whatever it is called.") else { return }
        Task { await findOriginal(id, at: url) }
    }

    /// Points a linked part, and the others from the same original, at another file. Their shapes stay as they are; when the file
    /// holds another version, the app says so and offers to update.
    @discardableResult
    func findOriginal(_ id: FeatureID, at url: URL) async -> Bool {
        guard let place = link(of: id)?.place else { return false }
        let own = fileURL, links = document.partLinks.filter { $0.link.place == place }, name = url.deletingPathExtension().lastPathComponent
        do {
            try await Task.detached(priority: .userInitiated) {
                let original = try LinkedParts.readForLinking(url, into: own)
                // A body goes by the id of the step that made it, which stays through copying and renaming the file.
                let steps = Set(original.document.features.map(\.id))
                guard links.contains(where: { steps.contains(Regenerator.rootBody($0.link.body)) }) else {
                    throw LinkProblem(message: "This is another part: the linked body isn't in it. To use it anyway, insert it as a linked part of its own.")
                }
            }.value
        } catch {
            alert = AlertInfo(title: "“\(name)” can't be the original", message: LinkedParts.reason(error))
            return false
        }
        mutate("Find Original") { doc in
            for (id, _) in links { doc.updateLink(of: id) { $0.link?.point(to: url, from: own) } }
        }
        await checkOriginals()
        return true
    }

    func link(of id: FeatureID) -> PartLink? { document.partLinks.first { $0.id == id }?.link }

    static func fileName(_ link: PartLink) -> String { ((link.path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// The part was saved for the first time, saved elsewhere or moved while open: its links find their originals from the new place.
    /// Not something to undo; the file is saved once more with it.
    func fileMoved(from old: URL?, to new: URL?) {
        guard let new, new != old else { return }
        savedVersionMoved(from: old, to: new)
        var changed = false
        for (id, link) in document.partLinks {
            // Only being opened, not saved: it knows its way from here already.
            if old == nil, let relative = link.relativePath,
               FileManager.default.fileExists(atPath: new.deletingLastPathComponent().appendingPathComponent(relative).path) { continue }
            guard let original = LinkedParts.find(link.place, from: old) else { continue }  // both moved: the way between them still holds
            var moved = link
            moved.point(to: original, from: new)
            guard moved != link else { continue }
            originals[moved.place] = originals[link.place]
            setPresentation(id) { f in
                guard case .importBody(var i) = f.kind else { return }
                i.link = moved
                f.kind = .importBody(i)
            }
            changed = true
        }
        if changed { hostDocument()?.updateChangeCount(.changeDone) }
    }
}

// MARK: - what the window shows

/// Says that the original of a linked part has changed, over the view. Update is the only thing that changes the copy.
struct LinkedPartNotice: View {
    let model: DocumentModel

    /// Not while something else is in hand: a sketch, a step being sized, a file being read.
    static func shows(_ model: DocumentModel) -> Bool {
        !model.originalsToTell.isEmpty && model.workspace != .start && model.sketchSession == nil && model.newFeature == nil
            && !model.isImporting && !model.uiHidden
    }

    static func text(_ urls: [URL]) -> String {
        let names = urls.map { "“\($0.deletingPathExtension().lastPathComponent)”" }
        return ListFormatter.localizedString(byJoining: names)
            + (names.count == 1 ? " has changed since it was put in here." : " have changed since they were put in here.")
    }

    var body: some View {
        let urls = model.originalsToTell
        PanelMessage(Self.text(urls), tone: .plain) {
            HStack {
                Button(urls.count == 1 ? "Update" : "Update All") { Task { await model.updateLinkedParts(urls) } }
                    .help("Take the new version. The copy stays where you put it, and it is one step to undo.")
                Button("Not Now") { model.putOffOriginals() }
                    .help("Keep the version that is here. The linked part's step in the timeline offers the update again.")
            }
        }
        .padding(DS.Spacing.space5)
        .frame(maxWidth: 380)
        .fixedSize(horizontal: false, vertical: true)
        .floatingMaterial(in: .rect(cornerRadius: DS.Radius.window))
    }
}

/// A linked part's own rows in the Inspector: where it is from, whether that has changed, and what can be done about it.
struct LinkedPartInspector: View {
    let model: DocumentModel
    let id: FeatureID
    let link: PartLink

    static func words(_ state: LinkState) -> (text: String, tone: PanelTone) {
        switch state {
        case .unchecked: return ("Not checked yet", .plain)
        case .current: return ("Up to date", .good)
        case .changed: return ("The original has changed", .caution)
        case .missing: return ("The original isn't there any more. The copy here stays as it is.", .plain)
        case .unreadable(let why): return ("The original can't be read. \(why) The copy here stays as it is.", .caution)
        }
    }

    var body: some View {
        let state = model.linkState(link), words = Self.words(state), url = model.originals[link.place]?.url
        Section("Linked Part") {
            LabeledContent("Original", value: DocumentModel.fileName(link)).help(link.path)
            Label(words.text, systemImage: words.tone.symbol)
                .foregroundStyle(words.tone == .plain ? AnyShapeStyle(.secondary) : AnyShapeStyle(words.tone.color))
                .fixedSize(horizontal: false, vertical: true)
            if let url, model.originalIsUnsaved(url) {
                Text("It is open with changes that aren't saved yet. Save it to be able to take them.").font(.caption).foregroundStyle(.secondary)
            }
            if let url {
                Button("Update") { Task { await model.updateLinkedParts([url]) } }
                    .disabled(state != .changed || model.isImporting)
                    .help("Take the new version, for every body from this original. The copy stays where you put it.")
                Button("Open Original") { OpenedFiles.open([url]) }
            }
            Button("Find Original…") { model.findOriginal(id) }
                .help("Say where the original is now, when it was moved or has another name")
            Button("Break Link") { model.breakLink(id) }
                .help("Keep this copy as it is, and stop following the original")
            Text("The copy is kept in this part, so it opens without the original. It only changes when you click Update. Move places it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
#endif

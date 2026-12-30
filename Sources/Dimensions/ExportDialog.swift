// The Export dialog: file format and one part or many, for STEP and STL alike.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
import CADKernel
import UniformTypeIdentifiers

/// What the Export dialog asks for.
struct ExportChoice: Equatable {
    enum Grouping: String { case onePart, individualParts }
    var format: ExportFormat
    var grouping: Grouping
    /// Each body turned onto its best side, set on the bed and placed beside the others (STL and 3MF; STEP keeps the part as modelled).
    var layOut = false
    /// The hidden bodies go into the file too. Asked each time, never remembered.
    var includeHidden = false

    var fileExtension: String { format.fileExtension }
    /// Whether the bodies are laid out for printing in this export.
    var laysOut: Bool { layOut && format != .step }

    private static let formatKey = "exportFormat"
    private static let groupingKey = "exportGrouping"
    private static let layOutKey = "exportLayOutForPrinting"

    /// What was chosen last time, or STL with one part the first time.
    static var remembered: ExportChoice {
        let defaults = UserDefaults.standard
        return ExportChoice(format: ExportFormat(rawValue: defaults.string(forKey: formatKey) ?? "") ?? .stl,
                            grouping: Grouping(rawValue: defaults.string(forKey: groupingKey) ?? "") ?? .onePart,
                            layOut: defaults.bool(forKey: layOutKey))
    }

    func remember() {
        UserDefaults.standard.set(format.rawValue, forKey: Self.formatKey)
        UserDefaults.standard.set(grouping.rawValue, forKey: Self.groupingKey)
        UserDefaults.standard.set(layOut, forKey: Self.layOutKey)
    }
}

/// Runs a closure when one of the dialog's menus changes (STEP turns the lay-out choice off, hidden bodies add to the files).
private final class FormatTarget: NSObject {
    let changed: (NSPopUpButton) -> Void
    init(_ changed: @escaping (NSPopUpButton) -> Void) { self.changed = changed }
    @objc func chosen(_ sender: NSPopUpButton) { changed(sender) }
}

extension DocumentModel {
    /// File ▸ Export…: asks for a format and for one part or one part per body, then for where to write.
    func exportWithDialog() {
        // Print writes what it shows: the shown bodies, the way up they lie on the bed. There is nothing to ask about that.
        let asShown = workspace == .print
        var all = printBodies
        let hidden = asShown ? 0 : ownBodies.count - all.count
        guard !all.isEmpty else {
            alert = onlyReferences(nil) ?? (!bodies.isEmpty ? Self.everyBodyHidden
                : AlertInfo(title: "There's nothing to export", message: "Create a body first, for example by extruding a sketch."))
            return
        }
        guard readyToGoOut() else { return }
        guard var choice = exportChoice(all.count, !asShown, hidden) else { return }
        choice.remember()
        if asShown { choice.layOut = true } else if choice.includeHidden { all = ownBodies }
        switch choice.grouping {
        case .onePart:
            export(bodies: all.map(\.id), name: partName, format: choice.format, layOut: choice.laysOut, asked: true)
        case .individualParts:
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "Export"
            panel.message = "Choose where to put the \(all.count) \(choice.fileExtension.uppercased()) files, one for each body."
            if !choice.laysOut, let note = standsAnotherWay(all, format: choice.format) { panel.message += "\n" + note }
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            let written = writeIndividually(all, format: choice.format, into: folder, layOut: choice.laysOut)
            if written.count == filesApart(all).count { lastExport = (documentRevision, written) }
        }
    }

    /// The bodies as they go into files of their own: one each, but parts on one hinge together.
    private func filesApart(_ bodies: [BodyResult]) -> [[BodyResult]] { printGroups(bodies)?.map { $0.map { bodies[$0] } } ?? bodies.map { [$0] } }

    /// Writes the pieces of a split or a mold, already laid out for printing, as one file or one each. The panel then says where they went.
    func exportPieces(_ placed: [BodyResult], name: String, noun: String) {
        guard !placed.isEmpty, readyToGoOut(), let choice = Self.askExportChoice(bodyCount: placed.count, noun: noun) else { return }
        choice.remember()
        switch choice.grouping {
        case .onePart:
            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(CADService.safeFileName(name)).\(choice.fileExtension)"
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url, write(placed, format: choice.format, to: url) else { return }
            lastExport = (documentRevision, [url])
        case .individualParts:
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = "Export"
            panel.message = "Choose where to put the \(placed.count) \(noun) of \(name), one file each."
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            let written = writeIndividually(placed, format: choice.format, into: folder)
            if written.count == placed.count { lastExport = (documentRevision, written) }
        }
    }

    /// The files the last export wrote, while they are still of the part as it is.
    var savedFiles: [URL]? { lastExport.flatMap { $0.revision == documentRevision ? $0.files : nil } }

    /// "Saved Hook.stl in Desktop.", or how many files.
    func savedFilesWords(_ files: [URL]) -> String {
        let folder = files.first.map { FileManager.default.displayName(atPath: $0.deletingLastPathComponent().path) } ?? ""
        return "Saved \(files.count == 1 ? files[0].lastPathComponent : "\(files.count) files") in \(folder)."
    }

    /// What goes to the printer: the shown bodies, as the print check and the gram estimate count them. A hidden one (a
    /// helper, the original of a split) stays off the plate, and so does a reference.
    var printBodies: [BodyResult] { ownBodies.filter { !isHidden($0.id) } }

    /// File ▸ Open in Bambu Studio, or in OrcaSlicer: the shown bodies laid out for printing in a 3MF file, opened there to slice.
    func openInSlicer(_ slicer: SlicerApp = .bambuStudio) {
        let all = printBodies
        guard !all.isEmpty else {
            alert = bodies.isEmpty
                ? AlertInfo(title: "There's nothing to print", message: "Create a body first, for example by extruding a sketch.")
                : onlyReferences(nil) ?? Self.everyBodyHidden
            return
        }
        openInSlicer(slicer, all, name: partName, layOut: true)
    }

    /// Where a slicer is; nil when it isn't installed.
    static func slicerURL(_ slicer: SlicerApp) -> URL? {
        slicer.bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    /// For the places with one button: Bambu Studio, unless only OrcaSlicer is installed.
    static var usualSlicer: SlicerApp { slicerURL(.bambuStudio) == nil && slicerURL(.orca) != nil ? .orca : .bambuStudio }

    /// The same for the pieces of a split or a mold, which their workspace has laid out already (`layOut` false).
    func openInSlicer(_ slicer: SlicerApp = .bambuStudio, _ all: [BodyResult], name: String, layOut: Bool) {
        guard !all.isEmpty, !handingOver else { return }
        guard let app = Self.slicerURL(slicer) else {
            alert = AlertInfo(title: "\(slicer.name) isn't installed",
                              message: "Download it from \(slicer.site), then try again. Or use File ▸ Export… to save a 3MF file for another slicer.")
            return
        }
        guard readyToGoOut() else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Dimensions Print", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(CADService.safeFileName(name)).3mf")
        guard write(all, format: .threeMF, to: url, layOut: layOut) else { return }
        if layOut, let entry = sentEntry(name: name) { Preferences.printLog.sent(entry) }
        guard layOut, !nutPausesOnBed.isEmpty else { return open(url, in: slicer, at: app) }
        // The slicer takes pauses only from a project of its own, so it is asked to make one of the file first.
        handingOver = true
        Task {
            defer { handingOver = false }
            do {
                try await addNutPauses(to: url, slicer: slicer, app: app)
            } catch {
                alert = AlertInfo(title: "The pause for the nut isn't in the file", message: "\(error.localizedDescription) Add the pause in \(slicer.name) before you print: "
                    + nutPausesOnBed.map { "at \(String(format: "%.1f", $0.height)) mm" }.formatted(.list(type: .and)) + ".")
            }
            open(url, in: slicer, at: app)
        }
    }

    private func open(_ url: URL, in slicer: SlicerApp, at app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            Task { @MainActor in self.alert = AlertInfo(title: "\(slicer.name) didn't open the part", message: error.localizedDescription) }
        }
    }

    struct NutPauseError: LocalizedError { var errorDescription: String? }

    /// Puts the pauses for the nuts into a 3MF file of what Print shows, with the presets picked in the slicer. The file stays as it was when that fails.
    func addNutPauses(to file: URL, slicer: SlicerApp = .bambuStudio, app: URL = BambuStudioSlicer.defaultApp, profiles: URL? = nil) async throws {
        guard let scene = printScene, scene.plates.count == 1 else { throw NutPauseError(errorDescription: "What you print takes more than one plate.") }
        guard var presets = slicer.selectedPresets(in: profiles) else {
            throw NutPauseError(errorDescription: "\(slicer.name) has no printer, process and filament picked. Open it once and pick them.")
        }
        let slots = printSlots, choices = document.printChoices
        if slots.count > 1 {
            presets.filaments = slots.indices.map { presets.filaments.indices.contains($0) ? presets.filaments[$0] : presets.filaments[0] }
        }
        if slots.contains(where: { $0 != nil }) {
            presets.filaments = Array(presets.filaments.prefix(max(1, slots.count)))
            presets.colors = slots.map { $0?.hex ?? "#808080" }
        }
        let process = try BambuStudioSlicer.resolvedProfile(.process, named: presets.process, in: profiles ?? slicer.folder)
        func mm(_ key: String) -> Double? { (process[key] as? String ?? (process[key] as? [String])?.first).flatMap(Double.init) }
        let layer = choices.layerHeight ?? mm("layer_height") ?? 0.2, first = mm("initial_layer_print_height") ?? layer
        let layers = nutPausesOnBed.map { PrintPause.layer(over: $0.height, first: first, layer: layer, ranges: choices.layerRanges(of: $0.body)) }
        try await BambuStudioSlicer.project(from: file, pauses: Array(Set(layers)), presets: presets, slicer: slicer, app: app, profiles: profiles, to: file)
    }

    /// Whether the part may go out: every step works and every size is measured, or the user goes on all the same.
    func readyToGoOut() -> Bool {
        guard brokenStepsConfirmed() else { return false }
        let guesses = document.parameters.filter(\.toMeasure).map(\.name)
        return guesses.isEmpty || confirmToMeasure(guesses)
    }

    /// Whether every step works, or the user goes on although the file goes out without some.
    func brokenStepsConfirmed() -> Bool {
        let broken = brokenSteps.map(featureName)
        return broken.isEmpty || confirmBroken(broken)
    }

    static func askAboutBroken(_ names: [String]) -> Bool {
        let alert = NSAlert()
        let one = names.count == 1
        alert.messageText = one ? "\(names[0]) has a problem" : "\(names.count) steps have a problem"
        alert.informativeText = (one ? "The file would go out without it."
            : "\(StepTrouble.list(names)): the file would go out without them.")
            + " To see what is wrong, cancel and click the red words at the bottom of the window."
        alert.addButton(withTitle: "Continue Anyway")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func askToMeasure(_ names: [String]) -> Bool {
        let alert = NSAlert()
        let one = names.count == 1
        alert.messageText = one ? "\(names[0]) is still to be measured" : "\(names.count) sizes are still to be measured"
        alert.informativeText = (one ? "Its value is a guess, so the print may not fit."
            : "\(ListFormatter.localizedString(byJoining: names)) are guesses, so the print may not fit.")
            + " Change the value in Parameters and click Measured there, or go on with it as it is."
        alert.addButton(withTitle: "Continue Anyway")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// The Export dialog. Nil if the user cancels. With one body there is nothing to group, so that choice isn't there.
    /// `offersLayout` adds the choice to lay the bodies out for printing (the part's own export; split pieces and mold halves
    /// are laid out by their workspace already).
    static func askExportChoice(bodyCount: Int, noun: String = "bodies", offersLayout: Bool = false, hiddenCount: Int = 0) -> ExportChoice? {
        let last = ExportChoice.remembered

        let alert = NSAlert()
        alert.messageText = "Export"
        let single = bodyCount + hiddenCount == 1
        alert.informativeText = single ? "Choose a file format." : "Choose a file format, and one file or several."

        // Every choice is a menu. An unselected radio button or tick box was not drawn in this dialog on macOS 27, so the choice
        // that was not made could not be seen.
        func menu(_ titles: [String], selected: Int) -> NSPopUpButton {
            let menu = NSPopUpButton(frame: .zero, pullsDown: false)
            menu.addItems(withTitles: titles)
            menu.selectItem(at: selected)
            menu.setContentHuggingPriority(.init(1), for: .horizontal)
            return menu
        }
        let formats: [ExportFormat] = [.stl, .threeMF, .step]
        let format = menu(["STL · a mesh, for slicers and 3D printing",
                           "3MF · a mesh with units and colours, for slicers",
                           "STEP · exact shapes, for other CAD programs"], selected: formats.firstIndex(of: last.format) ?? 0)
        let which = menu(["Only what is shown (\(bodyCount))", "The \(hiddenCount) hidden too (\(bodyCount + hiddenCount))"], selected: 0)
        let files = menu(["", ""], selected: !single && last.grouping == .individualParts ? 1 : 0)
        // The files are counted with the hidden bodies when those are asked for.
        func updateFiles() {
            let count = bodyCount + (which.indexOfSelectedItem == 1 ? hiddenCount : 0)
            files.item(at: 0)?.title = count == 1 ? "One file" : "One file with all \(count) \(noun)"
            files.item(at: 1)?.title = count == 1 ? "One file for each" : "\(count) files, one for each"
            files.isEnabled = count > 1
            files.synchronizeTitleAndSelectedItem()
        }
        let whichTarget = FormatTarget { _ in updateFiles() }
        which.target = whichTarget
        which.action = #selector(FormatTarget.chosen(_:))
        updateFiles()
        let layOut = menu(["Laid out for printing", "As in the design"], selected: last.layOut ? 0 : 1)
        let layOutNote = NSTextField(wrappingLabelWithString: "Laid out, each body is turned onto the side that needs the least support "
            + "and set on the bed of the \(Preferences.printerTitle), side by side. The part itself stays as it is.")
        layOutNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        layOutNote.textColor = .secondaryLabelColor
        layOutNote.preferredMaxLayoutWidth = 320

        // STEP keeps the part as modelled, so laying out has no meaning there: the choice is greyed out while STEP is chosen.
        func updateLayOut() {
            let step = formats[format.indexOfSelectedItem] == .step
            layOut.isEnabled = !step
            layOutNote.textColor = step ? .tertiaryLabelColor : .secondaryLabelColor
        }
        let formatTarget = FormatTarget { _ in updateLayOut() }
        format.target = formatTarget
        format.action = #selector(FormatTarget.chosen(_:))
        updateLayOut()

        let rows = [("Format", format)] + (hiddenCount == 0 ? [] : [("Bodies", which)]) + (single ? [] : [("Files", files)]) + (offersLayout ? [("Position", layOut)] : [])
        let grid = NSGridView(views: rows.map { [NSTextField(labelWithString: $0.0), $0.1] })
        grid.rowAlignment = .firstBaseline
        grid.column(at: 1).xPlacement = .fill
        let column = NSStackView(views: [grid] + (offersLayout ? [layOutNote] : []))
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 8
        column.frame = NSRect(origin: .zero, size: column.fittingSize)
        alert.accessoryView = column
        alert.addButton(withTitle: "Export…")
        alert.addButton(withTitle: "Cancel")

        let response = alert.runModal()
        withExtendedLifetime((formatTarget, whichTarget)) {}  // the pop-ups hold their targets weakly
        guard response == .alertFirstButtonReturn else { return nil }
        return ExportChoice(format: formats[format.indexOfSelectedItem], grouping: files.indexOfSelectedItem == 1 ? .individualParts : .onePart,
                            layOut: offersLayout ? layOut.indexOfSelectedItem == 0 : last.layOut,
                            includeHidden: hiddenCount > 0 && which.indexOfSelectedItem == 1)
    }

    /// File names for these names in a folder: safe to write, different from each other and from what the folder already holds.
    static func exportFileURLs(for names: [String], extension ext: String, in folder: URL) -> [URL] {
        let fm = FileManager.default
        var taken = Set<String>()
        return names.map { name in
            let base = CADService.safeFileName(name)
            var candidate = base
            var n = 2
            while taken.contains(candidate.lowercased()) || fm.fileExists(atPath: folder.appendingPathComponent("\(candidate).\(ext)").path) {
                candidate = "\(base) \(n)"
                n += 1
            }
            taken.insert(candidate.lowercased())
            return folder.appendingPathComponent("\(candidate).\(ext)")
        }
    }

    /// Writes each body to a file of its own in the folder, named after the body, never over a file already there. Parts on one hinge
    /// share a file: printed apart they could not be put together.
    /// Returns the files written; it stops and alerts at the first failure.
    @discardableResult
    func writeIndividually(_ bodies: [BodyResult], format: ExportFormat, into folder: URL, layOut: Bool = false) -> [URL] {
        let files = filesApart(bodies)
        // A file holds one of each; how many are wanted is in its name.
        let urls = Self.exportFileURLs(for: files.map { file in
            let n = layOut ? file.map { document.printPlan.count(of: $0.id) }.max() ?? 1 : 1
            return file.map(\.name).joined(separator: " and ") + (n > 1 ? " x\(n)" : "")
        }, extension: format.fileExtension, in: folder)
        var written: [URL] = []
        for (bodies, url) in zip(files, urls) {
            guard write(bodies, format: format, to: url, layOut: layOut, copies: false) else { break }
            written.append(url)
        }
        return written
    }
}

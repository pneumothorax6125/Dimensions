// Slicing with the user's own Bambu Studio: its command line is run on an STL with the presets picked in the app.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import Foundation

/// Why a slice could not be made, in words the user can act on.
public enum BambuStudioSlicerError: Error, Equatable, LocalizedError {
    /// No Bambu Studio at this path.
    case notInstalled(String)
    /// Bambu Studio has no printer, process or filament picked (it has never been set up).
    case noPickedPresets
    /// A preset, or one it inherits from, is not among Bambu Studio's profiles.
    case profileNotFound(kind: String, name: String)
    /// Bambu Studio ran but made no G-code; the message is what it said.
    case failed(status: Int32, message: String)
    case timedOut(seconds: Double)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let path): "Bambu Studio was not found at \(path)."
        case .noPickedPresets: "Bambu Studio has no printer, process and filament picked. Open it once and pick them."
        case .profileNotFound(let kind, let name): "Bambu Studio's \(kind) preset \"\(name)\" was not found."
        case .failed(let status, let message):
            if let reason = Self.reason(in: message) { "Bambu Studio could not slice the part: \(reason)" }
            else { "Bambu Studio could not slice the part (exit \(status)). \(message)" }
        case .timedOut(let seconds): "Bambu Studio did not finish slicing within \(Int(seconds)) seconds."
        }
    }

    /// What is wrong, in plain words: with the way the parts lie, or Bambu Studio's own sentence about the settings, out of its log line.
    private static func reason(in message: String) -> String? {
        if let m = message.firstMatch(of: #/Found Object (.+?) partly inside/#) { return "\(m.1) reaches over the edge of the plate." }
        if let m = message.firstMatch(of: #/conflicts found between (.+?) and (.+)/#) {
            let both = [String(m.1), String(m.2)], parts = both.filter { $0 != "WipeTower" }
            return parts.count == 2 ? "\(parts[0]) and \(parts[1]) are too close to each other on the plate."
                : "there is no room on the plate for the tower that changing colours needs: \(parts.first ?? "a part") is in its way."
        }
        guard let mark = message.range(of: "got error when validate:") else { return nil }
        let words = message[mark.upperBound...].prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? nil : words
    }
}

/// Runs the user's installed Bambu Studio as a separate program to slice a part, the way they would slice it themselves, so the
/// render can show the beads the printer will really lay. Nothing of Bambu Studio is part of this app: it is started, given an
/// STL and settings files, and its G-code is read.
///
/// Bambu Studio's command line does not follow a preset's "inherits" chain (a system process preset holds only what differs from
/// its parent, and the rest silently falls back to built-in defaults, such as a line width of 0), so each picked preset is
/// flattened into one complete settings file first.
public enum BambuStudioSlicer {
    public static let defaultApp = URL(fileURLWithPath: "/Applications/BambuStudio.app")

    /// The presets to slice with, by their names in Bambu Studio.
    public struct Presets: Equatable, Sendable {
        public var machine: String
        public var process: String
        /// One per filament slot; a single-colour part uses the first.
        public var filaments: [String]
        /// The part's own settings, over the process's.
        public var choices: PrintChoices
        /// The colour of each filament ("#RRGGBB"), when there are several.
        public var colors: [String] = []
        /// Where the tower for changing colours stands: the front left corner of it on the bed (mm). Nil: where Bambu Studio puts it.
        public var tower: SIMD2<Double>?
        public init(machine: String, process: String, filaments: [String], choices: PrintChoices = PrintChoices()) {
            self.machine = machine; self.process = process; self.filaments = filaments; self.choices = choices
        }
    }

    public enum Kind: String, Sendable { case machine, process, filament }

    /// A finished slice. The folder is the caller's to delete once the G-code has been read.
    public struct Output: Sendable {
        public var gcode: URL
        public var folder: URL
        /// How long Bambu Studio took, start to exit.
        public var seconds: Double
    }

    /// The printer, process and filaments picked in Bambu Studio ("presets" in BambuStudio.conf).
    public static func selectedPresets(in folder: URL = BambuStudioPrinter.defaultFolder) -> Presets? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("BambuStudio.conf")),
              let conf = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let presets = conf["presets"] as? [String: Any],
              let machine = presets["machine"] as? String, !machine.isEmpty,
              let process = presets["process"] as? String, !process.isEmpty,
              let filaments = presets["filaments"] as? [String], !filaments.isEmpty else { return nil }
        return Presets(machine: machine, process: process, filaments: filaments)
    }

    /// Bambu Studio's preset of a filament line ("PETG HF") for the picked printer, named as the preset of the picked filament is. Nil when
    /// it has none.
    public static func filamentPreset(line: String, in presets: Presets, folder: URL = BambuStudioPrinter.defaultFolder) -> String? {
        guard let picked = presets.filaments.first, let at = picked.range(of: " @") else { return nil }
        let printer = String(picked[at.lowerBound...])  // " @BBL P2S 0.4 nozzle"
        let bare = printer.replacing(#/ [0-9.]+ nozzle$/#, with: "")
        // Which nozzle is only in the name where a line has a preset for each; the machine's name always has it.
        let nozzle = presets.machine.firstMatch(of: #/ [0-9.]+ nozzle$/#).map { String($0.output) } ?? " 0.4 nozzle"
        let library = ProfileLibrary(folder: folder, kind: .filament)
        return [bare + nozzle, bare].map { "Bambu \(line)\($0)" }.first { name in
            guard let own = library.ownFile(name) else { return false }
            return (own["compatible_printers"] as? [String])?.contains(presets.machine) ?? true
        }
    }

    /// A preset with everything it inherits filled in: its parents' settings first, then the templates it includes, then its
    /// own, which win. The result has no "inherits" or "include" left, so Bambu Studio's command line reads it whole.
    public static func resolvedProfile(_ kind: Kind, named name: String, in folder: URL = BambuStudioPrinter.defaultFolder) throws
        -> [String: Any] {
        var library = ProfileLibrary(folder: folder, kind: kind)
        var resolved = try library.flatten(name, seen: [])
        resolved["name"] = name
        return resolved
    }

    /// The room the picked printer prints in: the box round its bed, and how high it goes. Nil when its preset can't be read.
    public static func room(of presets: Presets, profiles: URL = BambuStudioPrinter.defaultFolder) -> (lo: SIMD2<Double>, hi: SIMD2<Double>, height: Double)? {
        guard let machine = try? resolvedProfile(.machine, named: presets.machine, in: profiles), let area = machine["printable_area"] as? [String] else { return nil }
        let corners = area.compactMap { corner -> SIMD2<Double>? in
            let xy = corner.split(separator: "x").compactMap { Double($0) }
            return xy.count == 2 ? SIMD2(xy[0], xy[1]) : nil
        }
        guard corners.count >= 3, corners.count == area.count else { return nil }
        let height = (machine["printable_height"] as? String ?? (machine["printable_height"] as? [String])?.first).flatMap(Double.init)
        return (corners.reduce(corners[0]) { pointwiseMin($0, $1) }, corners.reduce(corners[0]) { pointwiseMax($0, $1) }, height ?? .infinity)
    }

    /// A binary STL moved across so the middle of its box is the middle of the bed (`area`: the machine profile's
    /// "printable_area", corners as "XxY"). Nil when it is not a binary STL, the bed cannot be read, or the part is wider or
    /// deeper than the bed as it stands.
    public static func centred(stl: Data, onBed area: [String]) -> Data? {
        let corners = area.compactMap { corner -> SIMD2<Float>? in
            let xy = corner.split(separator: "x").compactMap { Float($0) }
            return xy.count == 2 ? SIMD2(xy[0], xy[1]) : nil
        }
        guard corners.count >= 3, corners.count == area.count, stl.count >= 84 else { return nil }
        var out = stl
        return out.withUnsafeMutableBytes { raw -> Bool in
            let triangles = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 80, as: UInt32.self)))
            guard triangles > 0, raw.count == 84 + 50 * triangles else { return false }
            func each(_ body: (Int) -> Void) {
                for t in 0..<triangles { for k in 0..<3 { body(84 + 50 * t + 12 + 12 * k) } }
            }
            func read(_ at: Int) -> Float { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
            var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
            each { at in
                let p = SIMD2(read(at), read(at + 4))
                lo = pointwiseMin(lo, p)
                hi = pointwiseMax(hi, p)
            }
            let bedLo = corners.reduce(corners[0]) { pointwiseMin($0, $1) }, bedHi = corners.reduce(corners[0]) { pointwiseMax($0, $1) }
            let size = hi - lo, bed = bedHi - bedLo
            guard size.x <= bed.x, size.y <= bed.y else { return false }
            let move = (bedLo + bedHi) / 2 - (lo + hi) / 2
            each { at in
                raw.storeBytes(of: (read(at) + move.x).bitPattern.littleEndian, toByteOffset: at, as: UInt32.self)
                raw.storeBytes(of: (read(at + 4) + move.y).bitPattern.littleEndian, toByteOffset: at + 4, as: UInt32.self)
            }
            return true
        } ? out : nil
    }

    /// Slices an STL with Bambu Studio and returns its G-code. The presets default to the ones picked in Bambu Studio. Bambu
    /// Studio places the part on the middle of the bed, so the G-code is in bed coordinates, not the STL's. Cancelling the task
    /// stops Bambu Studio.
    /// `keepsLayout`: everything in the file is on one plate, in bed coordinates, and is sliced where it lies. What lies wholly beside the
    /// plate Bambu Studio leaves out without a word.
    public static func slice(stl: URL, presets: Presets? = nil, keepsLayout: Bool = false, app: URL = defaultApp,
                             profiles: URL = BambuStudioPrinter.defaultFolder, timeout: Duration = .seconds(300)) async throws -> Output {
        let executable = app.appendingPathComponent("Contents/MacOS/BambuStudio")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw BambuStudioSlicerError.notInstalled(app.path) }
        guard let presets = presets ?? selectedPresets(in: profiles) else { throw BambuStudioSlicerError.noPickedPresets }

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dimensions-slice-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var succeeded = false
        defer { if !succeeded { try? fm.removeItem(at: folder) } }

        let settings = try presetFiles(presets, in: folder, profiles: profiles)
        // Left to arrange the part itself, Bambu Studio may turn it on the bed (a long part, 45°), and the beads are laid back on
        // the model by a move alone (GCodeToolpaths.offset). So a part that fits the bed as it stands is moved to the bed's
        // middle here and Bambu Studio is told to leave it there. One that does not fit is still arranged by Bambu Studio.
        var input = stl, placing: [String] = []
        if keepsLayout {
            placing = ["--arrange", "0", "--orient", "0"]
        } else if let area = try? resolvedProfile(.machine, named: presets.machine, in: profiles)["printable_area"] as? [String],
           let data = try? Data(contentsOf: stl), let moved = centred(stl: data, onBed: area) {
            input = folder.appendingPathComponent("placed.stl")
            try moved.write(to: input)
            placing = ["--arrange", "0", "--orient", "0"]
        } else if stl.pathExtension.lowercased() == "3mf" {  // several bodies: spread over the plates, each the way up it is
            placing = ["--arrange", "1", "--orient", "0"]
        }
        // Several colours: it works out what to purge between them from what they look like, and stops without that.
        let colors = presets.colors.isEmpty ? [] : ["--filament-colour", presets.colors.joined(separator: ";")]
        let arguments = colors + ["--slice", "0"] + settings + [
                         // A part that dips below the bed is lifted onto it, as Bambu Studio does when one is dropped in.
                         "--ensure-on-bed"] + placing + [
                         "--outputdir", folder.path,
                         input.path]

        let log = folder.appendingPathComponent("bambu-studio.log")
        let start = Date()
        let run = Run(executable: executable, arguments: arguments, folder: folder, log: log)
        let status = try await run.wait(timeout: timeout)
        let seconds = Date().timeIntervalSince(start)
        try Task.checkCancellation()
        if run.timedOut {
            let c = timeout.components
            throw BambuStudioSlicerError.timedOut(seconds: Double(c.seconds) + Double(c.attoseconds) * 1e-18)
        }

        let gcode = folder.appendingPathComponent("plate_1.gcode")
        guard status == 0, fm.fileExists(atPath: gcode.path) else {
            throw BambuStudioSlicerError.failed(status: status, message: failureMessage(folder: folder, log: log))
        }
        succeeded = true
        return Output(gcode: gcode, folder: folder, seconds: seconds)
    }

    /// Has the slicer itself make a project of a 3MF file, with a pause at the start of each of these layers (by their tops, mm over the bed).
    /// It takes pauses only from projects of its own, not from another program's 3MF. Everything has to be on one plate, and stays where it is.
    /// The project has the presets picked in the slicer, which open with it.
    public static func project(from file: URL, pauses: [Double], presets: Presets, slicer: SlicerApp = .bambuStudio, app: URL = defaultApp,
                               profiles: URL? = nil, to target: URL, timeout: Duration = .seconds(60)) async throws {
        let executable = app.appendingPathComponent("Contents/MacOS/\(slicer.executable)")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw BambuStudioSlicerError.notInstalled(app.path) }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("dimensions-project-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }

        let settings = try presetFiles(presets, in: folder, profiles: profiles ?? slicer.folder)
        let stops: [String: Any] = ["mode": "SingleExtruder", "gcodes": pauses.sorted().map {
            ["type": "PausePrint", "print_z": $0, "color": "", "extruder": 1, "extra": ""] as [String: Any]
        }]
        let list = folder.appendingPathComponent("pauses.json")
        try JSONSerialization.data(withJSONObject: stops).write(to: list)
        let colors = presets.colors.isEmpty ? [] : ["--filament-colour", presets.colors.joined(separator: ";")]
        let log = folder.appendingPathComponent("slicer.log")
        let run = Run(executable: executable, arguments: colors + settings + ["--load-custom-gcodes", list.path, "--ensure-on-bed", "--arrange", "0", "--orient", "0",
                                                                              "--export-3mf", "project.3mf", "--outputdir", folder.path, file.path], folder: folder, log: log)
        let status = try await run.wait(timeout: timeout)
        try Task.checkCancellation()
        if run.timedOut { throw BambuStudioSlicerError.timedOut(seconds: Double(timeout.components.seconds)) }
        let made = folder.appendingPathComponent("project.3mf")
        guard status == 0, fm.fileExists(atPath: made.path) else {
            throw BambuStudioSlicerError.failed(status: status, message: failureMessage(folder: folder, log: log))
        }
        try? fm.removeItem(at: target)
        try fm.moveItem(at: made, to: target)
    }

    /// Writes the presets out whole, and gives the arguments that load them.
    private static func presetFiles(_ presets: Presets, in folder: URL, profiles: URL) throws -> [String] {
        func write(_ kind: Kind, _ name: String, _ file: String) throws -> String {
            let url = folder.appendingPathComponent(file)
            var profile = try resolvedProfile(kind, named: name, in: profiles)
            if kind == .process {
                for s in presets.choices.slicerSettings { profile[s.key] = s.value }
                if let t = presets.tower { profile["wipe_tower_x"] = [String(format: "%.1f", t.x)]; profile["wipe_tower_y"] = [String(format: "%.1f", t.y)] }
            }
            try JSONSerialization.data(withJSONObject: profile, options: [.prettyPrinted, .sortedKeys]).write(to: url)
            return url.path
        }
        // The lists are separated by ';', which the temporary folder's path never contains.
        let settings = [try write(.machine, presets.machine, "machine.json"), try write(.process, presets.process, "process.json")]
        let filaments = try presets.filaments.enumerated().map { try write(.filament, $0.element, "filament-\($0.offset + 1).json") }
        return ["--load-settings", settings.joined(separator: ";"), "--load-filaments", filaments.joined(separator: ";")]
    }

    /// What Bambu Studio said went wrong: the error in its result.json, and the error lines of its log.
    private static func failureMessage(folder: URL, log: URL) -> String {
        var parts: [String] = []
        if let data = try? Data(contentsOf: folder.appendingPathComponent("result.json")),
           let result = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let error = result["error_string"] as? String, !error.isEmpty, error != "Success." {
            parts.append(error)
        }
        let lines = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n")
        let errors = lines.filter { $0.contains("[error]") || $0.localizedCaseInsensitiveContains("failed") }
        parts.append(contentsOf: (errors.isEmpty ? lines : errors).suffix(5).map(String.init))
        return parts.joined(separator: "\n")
    }

    /// Bambu Studio's profiles of one kind, found by name: system ones under system/<vendor>/<kind>, the user's own under
    /// user/<id>/<kind>, where the user's win over a system one of the same name. A file is usually named after its preset, so
    /// that is tried first; the whole folder is read only when a name does not match its file.
    private struct ProfileLibrary {
        let folder: URL
        let kind: Kind
        private var index: [String: [String: Any]]?

        init(folder: URL, kind: Kind) { self.folder = folder; self.kind = kind }

        private var kindFolders: [URL] {
            let fm = FileManager.default
            return ["user", "system"].flatMap { top -> [URL] in
                let base = folder.appendingPathComponent(top)
                return ((try? fm.contentsOfDirectory(atPath: base.path)) ?? []).sorted()
                    .map { base.appendingPathComponent($0).appendingPathComponent(kind.rawValue) }
            }
        }

        /// The profile in the file of that name, without reading any other.
        func ownFile(_ name: String) -> [String: Any]? {
            kindFolders.lazy.compactMap { Self.json($0.appendingPathComponent("\(name).json")) }.first
        }

        private static func json(_ url: URL) -> [String: Any]? {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }

        mutating func profile(_ name: String) -> [String: Any]? {
            for dir in kindFolders {
                if let p = Self.json(dir.appendingPathComponent("\(name).json")), p["name"] as? String == name { return p }
            }
            if index == nil {
                var all: [String: [String: Any]] = [:]
                // Reversed, so the user's folders (listed first) are read last and replace a system profile of the same name.
                for dir in kindFolders.reversed() {
                    let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
                    while let url = files?.nextObject() as? URL {
                        guard url.pathExtension == "json", let p = Self.json(url), let n = p["name"] as? String else { continue }
                        all[n] = p
                    }
                }
                index = all
            }
            return index?[name]
        }

        mutating func flatten(_ name: String, seen: Set<String>) throws -> [String: Any] {
            guard !seen.contains(name), let own = profile(name) else {
                throw BambuStudioSlicerError.profileNotFound(kind: kind.rawValue, name: name)
            }
            let seen = seen.union([name])
            var result: [String: Any] = [:]
            if let parent = own["inherits"] as? String, !parent.isEmpty {
                result = try flatten(parent, seen: seen)
            }
            for template in own["include"] as? [String] ?? [] {
                result.merge(try flatten(template, seen: seen)) { _, new in new }
            }
            result.merge(own) { _, new in new }
            result.removeValue(forKey: "inherits")
            result.removeValue(forKey: "include")
            return result
        }
    }

    /// One run of Bambu Studio. Its output goes to a log file rather than a pipe, which could fill up and stall it.
    private final class Run: @unchecked Sendable {
        private let process = Process()
        private let lock = NSLock()
        private var didTimeOut = false
        private let logHandle: FileHandle?

        var timedOut: Bool { lock.withLock { didTimeOut } }

        init(executable: URL, arguments: [String], folder: URL, log: URL) {
            FileManager.default.createFile(atPath: log.path, contents: nil)
            logHandle = try? FileHandle(forWritingTo: log)
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = folder
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = logHandle ?? FileHandle.nullDevice
            process.standardError = logHandle ?? FileHandle.nullDevice
        }

        deinit { try? logHandle?.close() }

        /// Its exit status once it has quit, stopping it when the task is cancelled or the time is up.
        func wait(timeout: Duration) async throws -> Int32 {
            // Timed on a thread of its own: a task, or work on a global dispatch queue, only begins once one of their
            // threads is free, and with all of them busy (meshing, the kernel) it began after the slice was done, so the
            // limit never held.
            let c = timeout.components
            let seconds = Double(c.seconds) + Double(c.attoseconds) * 1e-18
            let finished = DispatchSemaphore(value: 0)
            Thread { [self] in
                guard finished.wait(timeout: .now() + seconds) == .timedOut else { return }
                lock.withLock { didTimeOut = true }
                stop()
            }.start()
            defer { finished.signal() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (done: CheckedContinuation<Int32, Error>) in
                    process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
                    do {
                        try process.run()
                    } catch {
                        process.terminationHandler = nil
                        done.resume(throwing: BambuStudioSlicerError.failed(status: -1, message: error.localizedDescription))
                        return
                    }
                    // A cancel, or the time running out, before the program started found nothing to stop.
                    if Task.isCancelled || timedOut { stop() }
                }
            } onCancel: {
                stop()
            }
        }

        /// Asks Bambu Studio to quit, and kills it if it has not after a few seconds.
        func stop() {
            guard process.isRunning else { return }
            process.terminate()
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [self] in
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }
}
#endif

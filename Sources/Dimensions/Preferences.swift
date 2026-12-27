// The names and readers of the app's preferences (UserDefaults keys and their typed settings), without any settings screen,
// so the Mac and the iPad app share them.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI

enum Preferences {
    static let trackpadScroll = "trackpadScroll"
    static let invertZoom = "invertZoom"
    static let navigation = "navigation"
    static let showGrid = "showGrid"
    static let sketchShortcutX = "sketchShortcutX"  // where the Spacebar panel was dragged to, from where it opens
    static let sketchShortcutY = "sketchShortcutY"
    static let sketchShortcutTools = "sketchShortcutTools"  // the tools of the Spacebar panel while sketching (see SketchShortcutPalette)
    static let showAxes = "showAxes"
    static let studioLook = "studioLook"  // the everyday view's studio light, on by default
    static let showConstraints = "showConstraints"
    static let showShapeCentres = "showShapeCentres"
    static let hideBedTop = "hideBedTop"  // stored the other way round, so that the build volume's top shows by default
    static let hideOtherSketches = "hideOtherSketches"  // stored the other way round, so that showing them is the default
    static let settingsHeight = "settingsWindowHeight"  // the height the user dragged the Settings window to
    static let snapToGrid = "snapToGrid"
    static let unitSystem = "unitSystem"
    static let gridSizeMetric = "gridSizeMetric"
    static let gridSizeUS = "gridSizeUS"
    static let sketchPaper = "sketchPaper"
    static let antialiasing = "antialiasing"
    /// The guided first part (the desk organizer on the Mac, the name tag keyring on the iPad) has been finished.
    static let tutorialCompleted = "tutorialCompleted"
    /// Anonymous usage statistics are sent (see Telemetry.swift); on by default.
    static let sendUsageStatistics = "sendUsageStatistics"
    /// The printer the parts are made for: a `PrinterPreset` id, or `PrinterPreset.customID` for the volume typed in below. The
    /// print check, the export's layout for printing and new splits use its build volume.
    static let printer = "printer"
    static let printerCustomX = "printerCustomX"
    static let printerCustomY = "printerCustomY"
    static let printerCustomZ = "printerCustomZ"

    /// The id that follows the printer picked in Bambu Studio (see BambuStudioPrinter.swift).
    static let bambuStudioPrinterID = "bambu-studio"

    /// Until a printer is chosen: Bambu Studio's when it is installed, else the list's default.
    static var defaultPrinterID: String {
        FileManager.default.fileExists(atPath: BambuStudioPrinter.defaultFolder.appendingPathComponent("BambuStudio.conf").path)
            ? bambuStudioPrinterID : PrinterPreset.defaultID
    }

    /// Where the printer and the fit gap are read from: the app's settings (nil). A test that changes them names a store of its
    /// own, since the tests run side by side and a strength result, for one, is out of date as soon as the printer is another.
    @TaskLocal static var printerStoreName: String?
    private static var printerStore: UserDefaults { printerStoreName.flatMap { UserDefaults(suiteName: $0) } ?? .standard }

    static var printerID: String {
        let id = printerStore.string(forKey: printer) ?? defaultPrinterID
        return id == PrinterPreset.customID || id == bambuStudioPrinterID || PrinterPreset.preset(id) != nil ? id : PrinterPreset.defaultID
    }

    /// The printer picked in Bambu Studio, read again at most every few seconds (reading scans its profiles).
    static var bambuStudioPrinter: BambuStudioPrinter? { BambuStudioCache.shared.printer }
    /// The print settings (process) picked in Bambu Studio, for the Render view's printed look; read again at most every few seconds.
    static var bambuStudioProcess: BambuStudioProcess? { BambuStudioCache.shared.process }

    private final class BambuStudioCache: @unchecked Sendable {
        static let shared = BambuStudioCache()
        private let lock = NSLock()
        private var value: BambuStudioPrinter?
        private var readAt = Date.distantPast
        private var processValue: BambuStudioProcess?
        private var processReadAt = Date.distantPast
        var printer: BambuStudioPrinter? {
            lock.lock(); defer { lock.unlock() }
            if Date().timeIntervalSince(readAt) > 5 { value = BambuStudioPrinter.read(); readAt = Date() }
            return value
        }
        var process: BambuStudioProcess? {
            lock.lock(); defer { lock.unlock() }
            if Date().timeIntervalSince(processReadAt) > 5 { processValue = BambuStudioProcess.read(); processReadAt = Date() }
            return processValue
        }
    }

    /// The typed-in volume, 200 mm each way until something else is typed.
    static var printerCustomVolume: SIMD3<Double> {
        let d = printerStore
        func read(_ key: String) -> Double {
            guard let v = d.object(forKey: key) as? Double, v.isFinite else { return 200 }
            return min(max(v, printerCustomRange.lowerBound), printerCustomRange.upperBound)
        }
        return SIMD3(read(printerCustomX), read(printerCustomY), read(printerCustomZ))
    }
    /// The sizes (mm) a printer's side can have.
    static let printerCustomRange = 10.0...5000.0

    /// The chosen printer's build volume (mm).
    static var printerVolume: SIMD3<Double> {
        let id = printerID
        if id == bambuStudioPrinterID { return bambuFollow.volume }  // when Bambu Studio can't say, the last printer it said
        return PrinterPreset.preset(id)?.volume ?? printerCustomVolume
    }

    /// The printer that "As in Bambu Studio" stands for right now: read, remembered from the last read, or the list's default.
    static var bambuFollow: BambuPrinterMemory.Follow { BambuPrinterMemory.follow(bambuStudioPrinter) }

    /// Whether the printer is a stand-in that may not be the real one: Bambu Studio is followed and has never been read.
    static var printerIsFallback: Bool { printerID == bambuStudioPrinterID && bambuFollow.state == .fallback }

    /// The gap on each side that makes two printed parts slide together on this printer (mm), found with File ▸ New Fit Test.
    static let fitClearance = "fitClearance"
    static var fitClearanceValue: Double {
        let v = printerStore.double(forKey: fitClearance)
        return v > 0 && v < 2 ? v : 0.2
    }

    /// What the Bolt Fit Test found, by size of bolt (BoltTestResults, as JSON). Read when a hole or bolt is made, never when one is rebuilt.
    static let boltTests = "boltTests"
    static var boltTestResults: BoltTestResults { printerStore.string(forKey: boltTests).flatMap(BoltTestResults.init) ?? BoltTestResults() }

    /// The clearance found for each filament with a test piece (FilamentFits, as JSON). Read when something is made, never when it is rebuilt.
    static let filamentFits = "filamentFits"
    static var filamentFitResults: FilamentFits {
        get { printerStore.string(forKey: filamentFits).flatMap(FilamentFits.init) ?? FilamentFits() }
        set { printerStore.set(newValue.rawValue, forKey: filamentFits) }
    }
    /// What was printed and the spools there are (PrintLog, as JSON).
    static let printLogKey = "printLog"
    static var printLog: PrintLog {
        get { printerStore.string(forKey: printLogKey).flatMap(PrintLog.init(text:)) ?? PrintLog() }
        set { printerStore.set(newValue.text, forKey: printLogKey) }
    }
    /// Where the user's printer is on the network, and the certificate it showed the first time (PrinterLink).
    static var printerAddress: String? {
        get { printerStore.string(forKey: "printerAddress") }
        set { printerStore.set(newValue, forKey: "printerAddress") }
    }
    static var printerCertificate: String? {
        get { printerStore.string(forKey: "printerCertificate") }
        set { printerStore.set(newValue, forKey: "printerCertificate") }
    }
    /// The gap on each side that slides in this filament (nil: none was chosen, which counts as PLA): its own where a test piece found
    /// one, else the one for every filament.
    static func fitClearance(filament: String?) -> Double {
        filamentFitResults[filament ?? "PLA"]?.clearance ?? fitClearanceValue
    }

    /// The ready-made holes, in the sizes the fit tests found.
    static var holePresets: [HolePreset] { holePresets(fit: fitClearanceValue) }
    /// The same for a body whose filament has a clearance of its own.
    static func holePresets(fit: Double) -> [HolePreset] { HolePreset.all(fit: fit, bolts: boltTestResults) }

    /// What a kilogram of filament costs, in the Mac's currency; 0 shows no cost.
    static let filamentPricePerKg = "filamentPricePerKg"

    /// The layer height the part is printed at: Bambu Studio's process when it can be read, else 0.2 mm.
    static var printLayerHeight: Double {
        let h = bambuStudioProcess?.layerHeight ?? 0.2
        return h > 0.04 && h < 1 ? h : 0.2
    }

    /// The chosen printer's name, for messages.
    static var printerTitle: String {
        let id = printerID
        if id == bambuStudioPrinterID { return bambuFollow.name }
        return PrinterPreset.preset(id)?.title ?? "your printer"
    }

    /// The tools pinned to a toolbar group (see ToolGroups.swift), by the group's id.
    static func toolbarPins(_ group: String) -> String { "toolbarPins.\(group)" }

    /// How the mouse, trackpad and wheel navigate the viewport (see NavigationConfig), stored as JSON. Before
    /// there were bindings to edit, the Settings held only the trackpad's scroll mode and one inversion.
    static var navigationConfig: NavigationConfig {
        get {
            let defaults = UserDefaults.standard
            if let text = defaults.string(forKey: navigation), let config = NavigationConfig.loaded(fromJSON: text) {
                return config
            }
            return .dimensions(trackpadOrbits: defaults.string(forKey: trackpadScroll) == "orbit",
                               invertZoom: defaults.bool(forKey: invertZoom))
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue), let text = String(data: data, encoding: .utf8) else { return }
            UserDefaults.standard.set(text, forKey: navigation)
        }
    }
    /// Sketch points snap to a grid that follows the zoom (on by default; ⌥ turns all snapping off).
    static var snapsToGrid: Bool { UserDefaults.standard.object(forKey: snapToGrid) as? Bool ?? true }

    /// Multisampling in the 3D view: samples per pixel (1 is off). Read at launch; 4 by default.
    static var antialiasingSamples: Int { UserDefaults.standard.object(forKey: antialiasing) as? Int ?? 4 }
    static let antialiasingChoices: [(samples: Int, title: String)] = [(1, "Off"), (2, "2×"), (4, "4×"), (8, "8×")]

    /// The colour of the background while a sketch is open, like tinted drafting paper, so it's obvious
    /// you're sketching. Soft blue by default; "None" keeps the model's background.
    enum SketchPaper: String, CaseIterable, Identifiable {
        case blue, green, cream, none
        var id: String { rawValue }
        var title: String {
            switch self {
            case .blue: return "Soft blue"
            case .green: return "Soft green"
            case .cream: return "Cream"
            case .none: return "None (same as the model)"
            }
        }
        /// The paper colour in a light and in a dark window; nil for None.
        func color(dark: Bool) -> SIMD3<Float>? {
            switch self {
            case .blue: return dark ? SIMD3(0.10, 0.17, 0.29) : SIMD3(0.78, 0.87, 0.96)
            case .green: return dark ? SIMD3(0.10, 0.20, 0.17) : SIMD3(0.78, 0.92, 0.84)
            case .cream: return dark ? SIMD3(0.19, 0.17, 0.12) : SIMD3(0.96, 0.93, 0.82)
            case .none: return nil
            }
        }
        /// The toolbar's colour while sketching: a deeper shade of the paper, or the system accent colour for
        /// blue and None. The controls on it take black or white by contrast (`ContrastColor`), since the
        /// accent colour can be anything from graphite to yellow.
        var toolbarNSColor: NSColor {
            switch self {
            case .green: return NSColor(srgbRed: 0.16, green: 0.46, blue: 0.33, alpha: 1)
            case .cream: return NSColor(srgbRed: 0.55, green: 0.47, blue: 0.27, alpha: 1)
            case .blue, .none: return .controlAccentColor  // tones of the system's colour, as it is in sketch mode
            }
        }
        var toolbarTint: Color { Color(nsColor: toolbarNSColor) }
    }
    static var sketchPaperSetting: SketchPaper {
        SketchPaper(rawValue: UserDefaults.standard.string(forKey: sketchPaper) ?? "") ?? .blue
    }

    /// Which units the grid is laid out in. By default whatever macOS is set to (System Settings ▸
    /// General ▸ Language & Region ▸ Measurement System); everything inside a model stays in mm.
    enum UnitSystem: String, CaseIterable, Identifiable {
        case system, metric, us
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: return Locale.current.measurementSystem == .us ? "Same as system (US)" : "Same as system (Metric)"
            case .metric: return "Metric (mm)"
            case .us: return "US (inches)"
            }
        }
        var isUS: Bool { self == .system ? Locale.current.measurementSystem == .us : self == .us }
    }

    /// One choice for the size of a grid square; `mm` 0 is "Automatic", which follows the zoom.
    struct GridSize: Hashable, Identifiable {
        var title: String
        var mm: Double
        var id: Double { mm }
    }
    static let automaticGrid = GridSize(title: "Automatic (follows zoom)", mm: 0)
    static let metricGridSizes = [automaticGrid] + [1.0, 2, 5, 10, 25, 50, 100].map { GridSize(title: "\(Int($0)) mm", mm: $0) }
    static let usGridSizes = [automaticGrid] + [("1/16\"", 1.0 / 16), ("1/8\"", 1.0 / 8), ("1/4\"", 0.25), ("1/2\"", 0.5),
                                                ("1\"", 1), ("2\"", 2), ("6\"", 6), ("1 ft", 12)].map { GridSize(title: $0.0, mm: $0.1 * 25.4) }

    static var unitSystemSetting: UnitSystem {
        UnitSystem(rawValue: UserDefaults.standard.string(forKey: unitSystem) ?? "") ?? .system
    }
    /// The chosen grid square in mm, or 0 for automatic.
    static var gridSizeMM: Double {
        UserDefaults.standard.double(forKey: unitSystemSetting.isUS ? gridSizeUS : gridSizeMetric)
    }

    /// A length in mm as a ruler label in the grid's units: "25", or "0.25" in a US grid (inches).
    static func rulerText(_ mm: Double, us: Bool) -> String {
        String(format: "%g", ((us ? mm / 25.4 : mm) * 1e4).rounded() / 1e4)
    }
}

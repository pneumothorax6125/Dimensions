// The slicers a print can be handed to. OrcaSlicer grew out of Bambu Studio: it reads the same 3MF settings, keeps its presets in the same
// kind of files and takes the same command line, but notes the picked process and filaments elsewhere.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import Foundation

public enum SlicerApp: String, Sendable, CaseIterable {
    case bambuStudio, orca

    public var name: String { self == .orca ? "OrcaSlicer" : "Bambu Studio" }
    public var site: String { self == .orca ? "orcaslicer.com" : "bambulab.com" }
    /// The newest first: OrcaSlicer changed its own.
    public var bundleIDs: [String] {
        self == .orca ? ["com.orcaslicer.OrcaSlicer", "com.softfever3d.orca-slic3r/", "com.softfever3d.orca-slicer"] : ["com.bambulab.bambu-studio"]
    }
    /// The program inside the app.
    var executable: String { self == .orca ? "OrcaSlicer" : "BambuStudio" }
    /// Where its settings and presets are.
    public var folder: URL {
        self == .orca ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/OrcaSlicer") : BambuStudioPrinter.defaultFolder
    }

    /// The printer, process and filaments picked in it.
    public func selectedPresets(in folder: URL? = nil) -> BambuStudioSlicer.Presets? {
        let folder = folder ?? self.folder
        guard self == .orca else { return BambuStudioSlicer.selectedPresets(in: folder) }
        // A line with a checksum follows the settings.
        guard let text = try? String(contentsOf: folder.appendingPathComponent("OrcaSlicer.conf"), encoding: .utf8), let end = text.lastIndex(of: "}"),
              let conf = (try? JSONSerialization.jsonObject(with: Data(text[...end].utf8))) as? [String: Any],
              let machine = (conf["presets"] as? [String: Any])?["machine"] as? String, !machine.isEmpty,
              let picked = (conf["orca_presets"] as? [[String: Any]])?.first(where: { $0["machine"] as? String == machine }),
              let process = picked["process"] as? String, !process.isEmpty,
              let first = picked["filament"] as? String, !first.isEmpty else { return nil }
        var filaments = [first]
        while let next = picked[String(format: "filament_%02d", filaments.count)] as? String, !next.isEmpty { filaments.append(next) }
        return .init(machine: machine, process: process, filaments: filaments)
    }
}

/// A place where the printer has to wait.
public enum PrintPause {
    /// The top of the first layer that covers `height`, which is what a slicer calls the layer to wait before: everything up to there is
    /// printed then. A layer is cut out at its middle, so that decides whether it covers.
    /// `ranges`: where the layers have another height, over the bed.
    public static func layer(over height: Double, first: Double, layer: Double, ranges: [LayerRange] = []) -> Double {
        var top = max(first, 0.01), thick = top
        while top - thick / 2 <= height + 1e-6 {
            thick = max(ranges.first { $0.from <= top + 1e-6 && top + 1e-6 < $0.to }?.layer ?? layer, 0.01)
            top += thick
        }
        return top
    }
}
#endif

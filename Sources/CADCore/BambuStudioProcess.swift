// The print settings picked in Bambu Studio (layer height, wall line width, top surface pattern, seam, walls), so the Render
// view's printed look matches what the printer will make. Read from Bambu Studio's own files, like BambuStudioPrinter: the
// picked process is "presets.process" in BambuStudio.conf, and its settings are in that process profile (system/<maker>/process,
// or user/<id>/process for one the user saved), or in a profile it inherits from. Without Bambu Studio, or without a layer
// height anywhere in the chain, it gives nil and the caller keeps its own settings.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct BambuStudioProcess: Equatable, Sendable {
    /// How the top surface's lines are laid ("top_surface_pattern"; the raw values are Bambu Studio's).
    public enum TopPattern: String, Sendable, CaseIterable {
        case monotonic, monotonicLine = "monotonicline", rectilinear, alignedRectilinear = "alignedrectilinear", concentric
        case hilbert = "hilbertcurve", archimedeanChords = "archimedeanchords", octagramSpiral = "octagramspiral"
    }

    /// Where each layer's outer wall starts and ends ("seam_position").
    public enum Seam: String, Codable, Sendable, CaseIterable {
        case aligned, nearest, back, random
    }

    /// The process's name in Bambu Studio, such as "0.20mm Standard @BBL A1M".
    public var name: String
    /// Layer height (mm).
    public var layerHeight: Double
    /// The outer wall's line width (mm), or the general line width when the profile has none of its own.
    public var lineWidth: Double
    public var topPattern: TopPattern
    public var seam: Seam
    /// How many walls each layer has.
    public var wallLoops: Int
    /// How full the inside is printed (0 to 1, "sparse_infill_density"); nil when no profile in the chain says.
    public var infill: Double?
    /// The infill's pattern, by Bambu Studio's name ("sparse_infill_pattern"); nil when no profile in the chain says.
    public var infillPattern: String?
    /// How much solid plastic closes the top and the bottom (mm): the layers, or the least thickness asked for when that is more.
    /// Nil when no profile in the chain says.
    public var topShell: Double?
    public var bottomShell: Double?

    public init(name: String, layerHeight: Double, lineWidth: Double, topPattern: TopPattern = .monotonic,
                seam: Seam = .aligned, wallLoops: Int = 2, infill: Double? = nil, infillPattern: String? = nil,
                topShell: Double? = nil, bottomShell: Double? = nil) {
        self.infill = infill
        self.infillPattern = infillPattern
        self.topShell = topShell
        self.bottomShell = bottomShell
        self.name = name
        self.layerHeight = layerHeight
        self.lineWidth = lineWidth
        self.topPattern = topPattern
        self.seam = seam
        self.wallLoops = wallLoops
    }

    public static func read(from folder: URL = BambuStudioPrinter.defaultFolder) -> BambuStudioProcess? {
        guard let conf = json(folder.appendingPathComponent("BambuStudio.conf")),
              let name = (conf["presets"] as? [String: Any])?["process"] as? String, !name.isEmpty else { return nil }
        let profiles = processProfiles(in: folder)
        // The chain from the picked profile up to its last parent; the first in it that has a key decides it.
        var chain: [[String: Any]] = []
        var next: String? = name, seen: Set<String> = []
        while let current = next, seen.insert(current).inserted, let p = profiles[current] {
            chain.append(p)
            next = p["inherits"] as? String
        }
        func value(_ key: String) -> String? {
            for p in chain {
                if let s = p[key] as? String { return s }
                // Some keys are kept as a list with one value per extruder; the first is the one that prints.
                if let list = p[key] as? [String], let first = list.first { return first }
            }
            return nil
        }
        // Widths can also be written as a share of the nozzle ("100%"); those are skipped, and the next width is used.
        func millimetres(_ key: String) -> Double? { value(key).flatMap { Double($0) }.flatMap { $0 > 0 && $0 < 5 ? $0 : nil } }
        guard let layer = millimetres("layer_height"), layer < 2 else { return nil }
        let width = millimetres("outer_wall_line_width") ?? millimetres("line_width")
            ?? 1.05 * (BambuStudioPrinter.read(from: folder)?.nozzle ?? 0.4)
        let walls = value("wall_loops").flatMap { Int($0) }.flatMap { $0 > 0 && $0 < 100 ? $0 : nil } ?? 2
        // Whole layers, as the slicer prints them; none at all when the layers are set to 0, whatever the thickness.
        func shell(_ side: String) -> Double? {
            guard let layers = value("\(side)_shell_layers").flatMap({ Int($0) }), layers >= 0, layers < 1000 else { return nil }
            let least = value("\(side)_shell_thickness").flatMap { Double($0) } ?? 0
            return layers == 0 ? 0 : Double(max(layers, Int((least / layer - 1e-6).rounded(.up)))) * layer
        }
        return BambuStudioProcess(name: name, layerHeight: layer, lineWidth: width,
                                  topPattern: value("top_surface_pattern").flatMap(TopPattern.init(rawValue:)) ?? .monotonic,
                                  seam: value("seam_position").flatMap(Seam.init(rawValue:)) ?? .aligned, wallLoops: walls,
                                  infill: value("sparse_infill_density").flatMap(share), infillPattern: value("sparse_infill_pattern"),
                                  topShell: shell("top"), bottomShell: shell("bottom"))
    }

    /// "20%" (or "20") as 0.2; nil for anything else or out of 0...100.
    private static func share(_ s: String) -> Double? {
        let digits = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")
        guard let v = Double(digits), v >= 0, v <= 100 else { return nil }
        return v / 100
    }

    /// Every process profile by its "name"; the user's own win over the system's of the same name.
    private static func processProfiles(in folder: URL) -> [String: [String: Any]] {
        let fm = FileManager.default
        var profiles: [String: [String: Any]] = [:]
        for top in ["system", "user"] {
            let base = folder.appendingPathComponent(top)
            for group in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] {
                let processes = base.appendingPathComponent(group).appendingPathComponent("process")
                for file in (try? fm.contentsOfDirectory(atPath: processes.path)) ?? [] where file.hasSuffix(".json") {
                    if let p = json(processes.appendingPathComponent(file)), let n = p["name"] as? String { profiles[n] = p }
                }
            }
        }
        return profiles
    }

    private static func json(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

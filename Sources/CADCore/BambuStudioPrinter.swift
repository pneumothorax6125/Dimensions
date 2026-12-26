// "Get from Bambu Studio": the printer picked in Bambu Studio and its build volume, read from Bambu Studio's own files so the
// printer is chosen in one place. Bambu Studio offers no way for other apps to ask, so this only reads: the picked printer is
// "presets.machine" in BambuStudio.conf, and its bed is in that printer's machine profile (system/<maker>/machine, or user/<id>/
// machine for one the user saved), or in a profile it inherits from. Anything missing or in an unknown format gives nil, and the
// caller falls back to a printer from the list.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct BambuStudioPrinter: Equatable, Sendable {
    /// The printer's name in Bambu Studio, such as "Bambu Lab A1 mini 0.4 nozzle".
    public var name: String
    /// Its build volume: x across, y deep, z high (mm).
    public var volume: SIMD3<Double>
    /// The hole in its nozzle (mm); nil when no profile says.
    public var nozzle: Double?

    public init(name: String, volume: SIMD3<Double>, nozzle: Double? = nil) {
        self.name = name
        self.volume = volume
        self.nozzle = nozzle
    }

    /// Bambu Studio's support folder on this Mac.
    public static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("BambuStudio")
    }

    public static func read(from folder: URL = defaultFolder) -> BambuStudioPrinter? {
        guard let conf = json(folder.appendingPathComponent("BambuStudio.conf")),
              let name = (conf["presets"] as? [String: Any])?["machine"] as? String, !name.isEmpty else { return nil }
        let profiles = machineProfiles(in: folder)
        var area: [String]?, height: Double?, nozzle: Double?
        var next: String? = name, seen: Set<String> = []
        while let current = next, area == nil || height == nil || nozzle == nil, seen.insert(current).inserted, let p = profiles[current] {
            if area == nil, let a = p["printable_area"] as? [String], !a.isEmpty { area = a }
            if height == nil, let h = p["printable_height"] as? String { height = Double(h) }
            if nozzle == nil {
                // One for each nozzle the printer has; the first is the one that prints.
                let text = (p["nozzle_diameter"] as? [String])?.first ?? p["nozzle_diameter"] as? String
                nozzle = text.flatMap(Double.init).flatMap { $0 > 0.05 && $0 < 3 ? $0 : nil }
            }
            next = p["inherits"] as? String
        }
        let points = (area ?? []).compactMap { point -> (Double, Double)? in
            let xy = point.split(separator: "x").compactMap { Double($0) }
            return xy.count == 2 ? (xy[0], xy[1]) : nil
        }
        guard let height, height > 10, points.count >= 3 else { return nil }
        let xs = points.map(\.0), ys = points.map(\.1)
        let width = xs.max()! - xs.min()!, depth = ys.max()! - ys.min()!
        guard width > 10, depth > 10 else { return nil }
        return BambuStudioPrinter(name: name, volume: SIMD3(width, depth, height), nozzle: nozzle)
    }

    /// Every machine profile by its "name"; the user's own win over the system's of the same name.
    private static func machineProfiles(in folder: URL) -> [String: [String: Any]] {
        let fm = FileManager.default
        var profiles: [String: [String: Any]] = [:]
        for top in ["system", "user"] {
            let base = folder.appendingPathComponent(top)
            for group in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] {
                let machines = base.appendingPathComponent(group).appendingPathComponent("machine")
                for file in (try? fm.contentsOfDirectory(atPath: machines.path)) ?? [] where file.hasSuffix(".json") {
                    if let p = json(machines.appendingPathComponent(file)), let n = p["name"] as? String { profiles[n] = p }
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

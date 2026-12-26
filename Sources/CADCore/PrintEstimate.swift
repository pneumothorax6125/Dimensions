// How long a print takes, what it weighs and how much of that is support, as Bambu Studio worked it out when it sliced the part.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct PrintEstimate: Equatable, Sendable {
    /// Start to finish, in seconds, over all plates.
    public var seconds: Double
    /// How much of that is spent before and after the printing itself: heating up, levelling the bed.
    public var preparing: Double
    /// All the filament it takes, supports included.
    public var grams: Double
    public var supportGrams: Double
    public var plates: Int
    /// How often another filament is loaded once it prints. Nil when it was not counted.
    public var filamentChanges: Int?
    /// What is thrown away for the changes, the prime tower included.
    public var purgedGrams = 0.0

    public init(seconds: Double, preparing: Double = 0, grams: Double, supportGrams: Double = 0, plates: Int = 1) {
        self.seconds = seconds; self.preparing = preparing; self.grams = grams; self.supportGrams = supportGrams; self.plates = plates
    }

    /// Reads what Bambu Studio left in the folder it sliced into: its result.json, and each plate's G-code for the supports. Nil when
    /// the result has no time or weight in it.
    public init?(slicedIn folder: URL) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("result.json")),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sliced = json["sliced_plates"] as? [[String: Any]], !sliced.isEmpty else { return nil }
        self.init(seconds: 0, grams: 0, plates: sliced.count)
        for (n, plate) in sliced.enumerated() {
            guard let total = plate["total_predication"] as? Double, let filaments = plate["filaments"] as? [[String: Any]] else { return nil }
            let grams = filaments.compactMap { $0["total_used_g"] as? Double }.reduce(0, +)
            seconds += total
            preparing += max(0, total - (plate["main_predication"] as? Double ?? total))
            self.grams += grams
            if let changes = plate["filament_change_times"] as? Int { filamentChanges = (filamentChanges ?? 0) + changes }
            // What does not end up in the part or its supports: pushed through for a change, or in the prime tower.
            if filaments.count > 1 { purgedGrams += filaments.reduce(0) { $0 + max(0, ($1["total_used_g"] as? Double ?? 0) - ($1["main_used_g"] as? Double ?? 0)) } }
            let gcode = folder.appendingPathComponent("plate_\(plate["id"] as? Int ?? n + 1).gcode")
            if let paths = try? GCodeToolpaths(contentsOf: gcode) { supportGrams += grams * paths.supportShare }
        }
        guard seconds > 0, grams > 0 else { return nil }
    }

    /// "2 h 5 min", to the minute; five minutes from ten hours on.
    public static func timeText(_ seconds: Double) -> String {
        var minutes = max(1, Int((seconds / 60).rounded()))
        if minutes >= 600 { minutes = Int((Double(minutes) / 5).rounded()) * 5 }
        let h = minutes / 60, m = minutes % 60
        return h == 0 ? "\(m) min" : m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
}

extension GCodeToolpaths {
    /// How much of the plastic laid from the first layer on is support, 0 to 1.
    public var supportShare: Double {
        var all = 0.0, support = 0.0
        for i in 0..<count where layers[i] >= 0 {
            let d = SIMD3(points[6 * i + 3] - points[6 * i], points[6 * i + 4] - points[6 * i + 1], points[6 * i + 5] - points[6 * i + 2])
            let volume = Double((d * d).sum().squareRoot() * widths[i] * heights[i])
            all += volume
            if features[i] == .support { support += volume }
        }
        return all > 0 ? support / all : 0
    }
}

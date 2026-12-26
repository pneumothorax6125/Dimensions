// How a part with several bodies gets printed: how many of each, where the user put them on the plates, and which are done.
// It changes nothing that is built.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Where one piece lies: the middle of its box, in mm from the plate's front left corner, and which plate it is on (0 = the first).
public struct PrintPlace: Codable, Hashable, Sendable {
    public var x: Double, y: Double
    public var plate: Int

    public init(x: Double, y: Double, plate: Int = 0) { self.x = x; self.y = y; self.plate = plate }
}

/// How far one body's printing is.
public struct PrintProgress: Codable, Hashable, Sendable {
    /// Good prints of it.
    public var printed = 0
    public var failed = 0
    /// The body's volume when it was last marked, mm³: another one now means the design changed since.
    public var volume = 0.0

    public init(printed: Int = 0, failed: Int = 0, volume: Double = 0) { self.printed = printed; self.failed = failed; self.volume = volume }

    public func isOutdated(volume now: Double) -> Bool { printed > 0 && abs(now - volume) > max(0.001 * volume, 0.5) }
}

public struct PrintPlan: Codable, Hashable, Sendable {
    /// How many of each body; one that isn't listed is printed once.
    public var copies: [FeatureID: Int] = [:]
    /// Where the user put each copy, the first one first. Without it Dimensions places everything itself.
    public var places: [FeatureID: [PrintPlace]] = [:]
    public var progress: [FeatureID: PrintProgress] = [:]

    public init() {}

    public static let mostCopies = 99

    public var isEmpty: Bool { self == PrintPlan() }

    public func count(of body: FeatureID) -> Int { min(max(copies[body] ?? 1, 1), Self.mostCopies) }

    public mutating func setCount(_ n: Int, of body: FeatureID) {
        let n = min(max(n, 1), Self.mostCopies)
        copies[body] = n == 1 ? nil : n
        if let kept = places[body], kept.count > n { places[body] = Array(kept.prefix(n)) }
    }

    /// How many of it are still to print.
    public func left(of body: FeatureID) -> Int { max(0, count(of: body) - (progress[body]?.printed ?? 0)) }

    private enum CodingKeys: String, CodingKey { case copies, places, progress }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        copies = try c.decodeIfPresent([FeatureID: Int].self, forKey: .copies) ?? [:]
        places = try c.decodeIfPresent([FeatureID: [PrintPlace]].self, forKey: .places) ?? [:]
        progress = try c.decodeIfPresent([FeatureID: PrintProgress].self, forKey: .progress) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if !copies.isEmpty { try c.encode(copies, forKey: .copies) }
        if !places.isEmpty { try c.encode(places, forKey: .places) }
        if !progress.isEmpty { try c.encode(progress, forKey: .progress) }
    }
}

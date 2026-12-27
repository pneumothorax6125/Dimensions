// Which state of a part a print was made from: the log keeps its sizes, so that they can be compared with today's and brought back.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import Foundation

public struct PrintedDesign: Codable, Hashable, Sendable {
    /// The version of the part, when its sizes were those of one.
    public var version: String?
    /// The parameters by name, as they were written.
    public var sizes: [String: String]
    /// A short mark of the steps in the timeline: another one, and more than the sizes has changed.
    public var steps: String

    public init(of document: CADDocument) {
        version = document.activeVariant
        sizes = Dictionary(document.parameters.map { ($0.name, $0.expression) }, uniquingKeysWith: { a, _ in a })
        steps = Self.mark(document)
    }

    private static func mark(_ document: CADDocument) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = (try? encoder.encode(document.features)) ?? Data()
        return SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    public struct Change: Equatable, Sendable {
        public var name: String, printed: String, now: String
    }

    /// How the part differs now from what was printed: the sizes there still are, in the part's order, and whether anything else is different.
    public func changes(to document: CADDocument) -> (sizes: [Change], steps: Bool) {
        let changed = document.parameters.compactMap { p in sizes[p.name].flatMap { $0 == p.expression ? nil : Change(name: p.name, printed: $0, now: p.expression) } }
        let names = Set(document.parameters.map(\.name))
        return (changed, Self.mark(document) != steps || names != Set(sizes.keys))
    }

    /// "Changed since: Wall was 2 mm, now 3 mm." Nil when it is the same part.
    public func words(against document: CADDocument) -> String? {
        let c = changes(to: document)
        guard !c.sizes.isEmpty || c.steps else { return nil }
        var parts = c.sizes.prefix(3).map { "\($0.name) was \($0.printed), now \($0.now)" }
        if c.sizes.count > 3 { parts.append("\(c.sizes.count - 3) more sizes") }
        if c.steps { parts.append(c.sizes.isEmpty ? "the steps in the timeline" : "and the steps in the timeline") }
        return "Changed since: \(parts.joined(separator: ", "))."
    }
}

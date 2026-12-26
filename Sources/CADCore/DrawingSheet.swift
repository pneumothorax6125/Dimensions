// File ▸ Drawing With Sizes: what the user changed on the page. The page itself (the views, the overall sizes, the holes) is worked out
// from the part each time; only the sizes that were added, and the automatic ones taken off, are kept with the part.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// The three views on the page. Each lies on the side it is seen from: the top view above the front, the right side to its right.
public enum DrawingView: String, Codable, Hashable, Sendable, CaseIterable {
    case front, top, right

    public var title: String {
        switch self {
        case .front: "Front"
        case .top: "Top"
        case .right: "Right side"
        }
    }
}

/// A point of the part a size is measured from: a place on one of its edges, so that it follows the part when that changes.
public struct DrawingSpot: Codable, Hashable, Sendable {
    public enum Place: String, Codable, Hashable, Sendable {
        case start, end, center
        /// The outermost points of a full circle, as the view shows it.
        case left, right, top, bottom
    }
    public var edge: EdgeRef
    public var place: Place

    public init(edge: EdgeRef, place: Place) { self.edge = edge; self.place = place }
}

/// A size the user added to the drawing.
public struct DrawingSize: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable {
        /// Between two points: level, upright, or straight from one to the other, all as the view shows them.
        case across, up, straight
        /// A circle's diameter or an arc's radius; `from` is on that edge.
        case round
    }
    public var id: String
    public var view: DrawingView
    public var kind: Kind
    public var from: DrawingSpot
    public var to: DrawingSpot?
    /// The body whose own page it is on; nil for the page of the whole thing.
    public var page: FeatureID?

    public init(id: String = UUID().uuidString, view: DrawingView, kind: Kind, from: DrawingSpot, to: DrawingSpot? = nil, page: FeatureID? = nil) {
        self.id = id; self.view = view; self.kind = kind; self.from = from; self.to = to; self.page = page
    }

    /// The same size of the same place, whatever its id and whichever end was clicked first.
    public func isSame(as other: DrawingSize) -> Bool {
        view == other.view && kind == other.kind && page == other.page
            && ((from == other.from && to == other.to) || (to != nil && from == other.to && to == other.from))
    }
}

/// What the user changed on the part's drawing.
public struct DrawingSheet: Codable, Hashable, Sendable {
    public var added: [DrawingSize] = []
    /// The automatic sizes taken off: "width", "depth", "height" ("<body>/width" on a body's own page), and for holes "<body>/<face>" of
    /// each hole that was in the size.
    public var leftOut: Set<String> = []
    /// Edges behind the part are left out too (they are drawn dashed otherwise).
    public var plain = false
    /// On the page of several bodies together the edges behind are left out unless this is set: every part inside would show through.
    public var behindAll = false

    public init() {}

    public var isEmpty: Bool { self == DrawingSheet() }

    private enum CodingKeys: String, CodingKey { case added, leftOut, plain, behindAll }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        added = try c.decodeIfPresent([DrawingSize].self, forKey: .added) ?? []
        leftOut = try c.decodeIfPresent(Set<String>.self, forKey: .leftOut) ?? []
        plain = try c.decodeIfPresent(Bool.self, forKey: .plain) ?? false
        behindAll = try c.decodeIfPresent(Bool.self, forKey: .behindAll) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if !added.isEmpty { try c.encode(added, forKey: .added) }
        if !leftOut.isEmpty { try c.encode(leftOut.sorted(), forKey: .leftOut) }  // sorted: stable files
        if plain { try c.encode(plain, forKey: .plain) }
        if behindAll { try c.encode(behindAll, forKey: .behindAll) }
    }
}

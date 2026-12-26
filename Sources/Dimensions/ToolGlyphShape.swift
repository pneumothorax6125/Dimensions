// Turns a tool icon's pieces (ToolGlyphs.swift) into the few finished shapes the toolbar draws.
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// One finished shape of a tool icon, on the 24-unit grid. The shapes of an icon never overlap: the toolbars' ink is slightly
/// see-through, and an overlap would show as a darker patch.
struct ToolGlyphShape {
    var path: Path
    let isAccent: Bool
    let opacity: Double

    /// The outline that softens every corner, in grid units. It belongs to the drawing, so it grows and shrinks with the icon.
    static let stroke: CGFloat = 1.75

    @MainActor private static var made: [String: [ToolGlyphShape]] = [:]

    /// The shapes of the icon called `name`, or nil when it is not a tool icon. Worked out once for each icon.
    @MainActor static func shapes(_ name: String) -> [ToolGlyphShape]? {
        if let known = made[name] { return known }
        guard let fragment = ToolGlyphs.table[name] else { return nil }
        let shapes = make(fragment)
        made[name] = shapes
        return shapes
    }

    static func make(_ fragment: String) -> [ToolGlyphShape] {
        var shapes: [ToolGlyphShape] = []
        for element in SVGGlyph.parse(fragment) {
            let area = area(of: element)
            let isAccent = element.fillIsAccent || element.strokeIsAccent
            let opacity = element.filled ? element.opacity : element.strokeOpacity
            let same = element.cut == nil ? shapes.firstIndex { $0.isAccent == isAccent && $0.opacity == opacity } : nil
            // A cut takes its area from everything drawn so far; any other piece covers what is under it in another colour.
            for i in shapes.indices where i != same { shapes[i].path = shapes[i].path.subtracting(area) }
            if let same {
                shapes[same].path = shapes[same].path.union(area)
            } else if element.cut == nil {
                shapes.append(ToolGlyphShape(path: area, isAccent: isAccent, opacity: opacity))
            }
        }
        return shapes.filter { !$0.path.isEmpty }
    }

    /// Everything a piece covers: its inside, its outline, or both.
    private static func area(of element: SVGPathElement) -> Path {
        let fills = element.filled || element.cut == .fill
        guard !element.filled || element.alsoStroked || element.cut != nil else { return element.path }
        let outline = element.path.strokedPath(StrokeStyle(lineWidth: stroke * element.strokeWeight, lineCap: element.cap,
                                                           lineJoin: element.join)).normalized(eoFill: false)
        return fills ? element.path.normalized(eoFill: false).union(outline) : outline
    }
}

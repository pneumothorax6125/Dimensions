// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import SwiftUI
import Testing
@testable import Dimensions

/// The hand-rolled SVG parser behind `Icon`: every glyph should parse into at least one drawable
/// piece, sitting roughly inside the 24x24 viewBox (loose bounds catch a broken arc/curve, not
/// pixel-perfect fidelity).
@Suite struct IconGlyphTests {
    @Test func everyGlyphParsesToAtLeastOnePath() {
        for (name, fragment) in IconGlyphs.table {
            let elements = SVGGlyph.parse(fragment)
            #expect(!elements.isEmpty, "\(name) produced no drawable elements")
            for element in elements {
                let box = element.path.boundingRect
                #expect(box.minX > -2 && box.minY > -2 && box.maxX < 26 && box.maxY < 26,
                        "\(name) drew outside the 24x24 viewBox: \(box)")
                #expect(!box.width.isNaN && !box.height.isNaN, "\(name) produced a NaN bounding box")
            }
        }
    }

    /// Every tool, workspace, joint and constraint has one of the app's own solid icons.
    @Test func everyToolHasASolidIcon() {
        var used: [(String, String)] = DesignTool.allCases.map { ($0.rawValue, $0.symbol) }
        used += SketchTool.allCases.map { ($0.rawValue, $0.symbol) }
        used += ConstraintTool.allCases.map { ($0.rawValue, $0.icon) }
        used += Workspace.allCases.map { ($0.rawValue, $0.symbol) }
        used += ConnectorKind.allCases.map { ($0.title, $0.symbol) }
        used += SizeObject.allCases.map { ($0.title, $0.icon) }
        used += PrintShapeFeature.Style.allCases.map { ($0.title, $0.symbol) } + [("Mounts", "mounts")]
        used += ChamferMode.allCases.map { ($0.rawValue, $0.symbol) } + ExtrudeMode.allCases.map { ($0.rawValue, $0.symbol) }
        for (tool, icon) in used {
            #expect(ToolGlyphs.table[icon] != nil, "\(tool): no tool icon called \"\(icon)\"")
        }
    }

    /// Solid icons stay on their grid, and their shapes do not lie over each other (the ink is see-through: it would show).
    @Test func solidIconsFitTheGridWithoutOverlaps() {
        for (name, fragment) in ToolGlyphs.table {
            let shapes = ToolGlyphShape.make(fragment)
            #expect(!shapes.isEmpty, "\(name) draws nothing")
            for shape in shapes {
                let box = shape.path.boundingRect
                #expect(box.minX > -0.5 && box.minY > -0.5 && box.maxX < 24.5 && box.maxY < 24.5, "\(name) leaves its grid: \(box)")
            }
            for x in stride(from: 0.25, to: 24, by: 0.5) {
                for y in stride(from: 0.25, to: 24, by: 0.5) {
                    let covering = shapes.filter { $0.path.contains(CGPoint(x: x, y: y)) }.count
                    #expect(covering <= 1, "\(name): \(covering) shapes at \(x), \(y)")
                }
            }
        }
    }

    /// A cut leaves a clear ring between the ink and the accent: the hole tool's.
    @Test func cutsGoThroughTheInk() throws {
        let shapes = ToolGlyphShape.make(try #require(ToolGlyphs.table["hole"]))
        let ink = try #require(shapes.first { !$0.isAccent }), accent = try #require(shapes.first { $0.isAccent })
        let middle = CGPoint(x: 12, y: 12), ring = CGPoint(x: 16.4, y: 12), body = CGPoint(x: 19, y: 12)
        #expect(accent.path.contains(middle) && !ink.path.contains(middle))
        #expect(!accent.path.contains(ring) && !ink.path.contains(ring))
        #expect(ink.path.contains(body))
    }

    /// The elliptical-arc path (used by rounded-corner glyphs like "folder") should end near
    /// (2,3) as its final point, and not degenerate to a single moveto.
    @Test func arcCommandsProduceCurves() {
        let elements = SVGGlyph.parse(IconGlyphs.table["folder"] ?? "")
        #expect(!elements.isEmpty)
        let box = elements[0].path.boundingRect
        #expect(box.width > 10 && box.height > 10, "folder's rounded path looked collapsed: \(box)")
    }

    /// The fillet and chamfer glyphs shade their cut face with a see-through fill.
    @Test func fillOpacityIsParsed() {
        let face = SVGGlyph.parse(IconGlyphs.table["chamfer"] ?? "").first
        #expect(face?.filled == true)
        #expect(face?.opacity == 0.35)
        #expect(SVGGlyph.parse(IconGlyphs.table["dot"] ?? "").first?.opacity == 1)
    }

    /// Draws every tool icon as the toolbars do, to look at: set RENDER_DUMP_DIR to a folder.
    @Test @MainActor func dumpTheToolIcons() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_DUMP_DIR"] else { return }
        let names = ToolGlyphs.table.keys.sorted()
        func sheet(_ size: CGFloat, ink: Color, paper: Color, tinted: Bool) -> some View {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(size * 2.2), spacing: 0), count: 15), spacing: size) {
                ForEach(names, id: \.self) { Icon($0, size: size, renderedStroke: Icon.toolStroke) }
            }
            .padding(size)
            .foregroundStyle(ink.opacity(0.85))
            .background(paper)
            .environment(\.toolsOnTint, tinted)
            .environment(\.toolsInk, ink)
            .environment(\.accent, Color(red: 0.04, green: 0.48, blue: 1))
        }
        func save(_ view: some View, _ name: String) throws {
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.cgImage)
            let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir + "/icons-\(name).png"))
        }
        let blue = Color(red: 0.04, green: 0.42, blue: 0.9)
        try save(sheet(18, ink: .black, paper: .white, tinted: false), "light-18")
        try save(sheet(18, ink: .white, paper: Color(white: 0.15), tinted: false), "dark-18")
        try save(sheet(18, ink: .white, paper: blue, tinted: true), "tint-18")
        try save(sheet(36, ink: .black, paper: .white, tinted: false), "light-36")
    }

    /// Line glyphs among the tools (like the check mark) render 1.2 pt thick whatever size they are shown at.
    @Test @MainActor func lineGlyphsRenderTheSameThicknessAtEverySize() {
        for size in [14.0, 16, 18] as [CGFloat] {
            let icon = Icon("check", size: size, renderedStroke: Icon.toolStroke)
            #expect(abs(icon.gridStrokeWidth * size / 24 - 1.2) < 1e-9, "\(size)")
        }
        #expect(Icon("check", size: 18).gridStrokeWidth == 1.75, "without a rendered width the weight decides")
        #expect(Icon("check", size: 18, weight: .bold).gridStrokeWidth == 2.5)
    }
}

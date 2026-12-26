// File ▸ Drawing With Sizes: draws a laid-out page (DrawingLayout.swift) as lines and letters, on the screen and into a PDF alike.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import CoreText
import Foundation

/// The letters of a drawing: Instrument Sans (SIL Open Font License, see Resources/Fonts/OFL.txt), which ships with the app and goes into
/// the PDF, so that a page looks the same everywhere. Used from its file: it isn't offered to the rest of the system.
enum DrawingFont {
    private nonisolated(unsafe) static let cuts: [CTFontDescriptor] = HDRILibrary.resource("InstrumentSans", "ttf", in: "Fonts")
        .flatMap { CTFontManagerCreateFontDescriptorsFromURL($0 as CFURL) as? [CTFontDescriptor] } ?? []

    /// Helvetica, which every Mac has, should the file be missing.
    static func font(_ size: Double, bold: Bool) -> CTFont {
        let style = bold ? "Bold" : "Regular"
        guard let cut = cuts.first(where: { CTFontDescriptorCopyAttribute($0, kCTFontStyleNameAttribute) as? String == style }) else {
            return CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
        }
        return CTFontCreateWithFontDescriptor(cut, size, nil)
    }

    /// The text of its licence.
    static var licence: String { HDRILibrary.resource("OFL", "txt", in: "Fonts").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }
}

extension DrawingPage {
    /// Points of a PDF in a millimetre of paper.
    static let pointsPerMM = 72 / 25.4

    /// A text in the page's letters, at `size` millimetres.
    static func line(_ s: String, _ size: Double, bold: Bool = false, color: CGColor = CGColor(gray: 0, alpha: 1)) -> CTLine {
        let font = DrawingFont.font(size, bold: bold)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color] as CFDictionary
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attributes))
    }

    /// Draws the page into a context measured in millimetres from the page's lower left corner. `marked`: the size to draw in `accent`.
    func draw(in c: CGContext, marked: String? = nil, accent: CGColor = CGColor(gray: 0, alpha: 1)) {
        let black = CGColor(gray: 0, alpha: 1)
        c.saveGState()
        defer { c.restoreGState() }
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.setStrokeColor(black)
        // What is behind first, so that nothing dashed lies over a solid line.
        for (style, width, dash) in [(Style.hidden, 0.18, [1.6, 0.9]), (.thin, 0.13, []), (.edge, 0.35, [])] as [(Style, CGFloat, [CGFloat])] {
            c.setLineWidth(width)
            c.setLineDash(phase: 0, lengths: dash)
            c.setLineCap(dash.isEmpty ? .round : .butt)
            for s in strokes where s.style == style && s.points.count > 1 {
                c.move(to: CGPoint(x: s.points[0].x, y: s.points[0].y))
                for p in s.points.dropFirst() { c.addLine(to: CGPoint(x: p.x, y: p.y)) }
                c.strokePath()
            }
        }
        c.setFillColor(black)
        for a in arrows {
            let back = a.tip - 2.2 * a.direction, across = SIMD2(-a.direction.y, a.direction.x) * 0.45
            c.move(to: CGPoint(x: a.tip.x, y: a.tip.y))
            c.addLine(to: CGPoint(x: back.x + across.x, y: back.y + across.y))
            c.addLine(to: CGPoint(x: back.x - across.x, y: back.y - across.y))
            c.closePath()
            c.fillPath()
        }
        for t in texts {
            let line = Self.line(t.string, t.size, bold: t.bold, color: t.id != nil && t.id == marked ? accent : black)
            c.saveGState()
            // The letters stand 0.22 of their size above the box's lower edge, room for the tails of g and p.
            if t.upright {
                c.translateBy(x: t.box.hi.x - 0.22 * t.size, y: t.box.lo.y)
                c.rotate(by: .pi / 2)
            } else {
                c.translateBy(x: t.box.lo.x, y: t.box.lo.y + 0.22 * t.size)
            }
            c.textMatrix = .identity
            c.textPosition = .zero
            CTLineDraw(line, c)
            c.restoreGState()
        }
    }

    /// The page as a PDF of its true size.
    func pdf(title: String) -> Data? { Self.pdf([self], title: title) }

    /// Pages as one PDF, each of its true size, upright or on its side.
    static func pdf(_ pages: [DrawingPage], title: String) -> Data? {
        let data = NSMutableData()
        func box(_ p: DrawingPage) -> CGRect { CGRect(x: 0, y: 0, width: p.size.x * pointsPerMM, height: p.size.y * pointsPerMM) }
        guard var first = pages.first.map(box), let consumer = CGDataConsumer(data: data as CFMutableData),
              let c = CGContext(consumer: consumer, mediaBox: &first, [kCGPDFContextTitle: title, kCGPDFContextCreator: "Dimensions"] as CFDictionary) else { return nil }
        for page in pages {
            var media = box(page)
            let bytes = Data(bytes: &media, count: MemoryLayout<CGRect>.size)
            c.beginPDFPage([kCGPDFContextMediaBox: bytes] as CFDictionary)
            c.scaleBy(x: pointsPerMM, y: pointsPerMM)
            page.draw(in: c)
            c.endPDFPage()
        }
        c.closePDF()
        return data as Data
    }
}

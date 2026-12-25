// Photos drawn in code for the Outline From Photo tests: a white sheet on a darker table, seen by a camera at a known place, with objects of
// known size on it. They have grain, a soft shadow and uneven light, but they are kinder than real ones: straight paper, a perfect lens,
// matt objects of one colour.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import ImageIO
import simd
import UniformTypeIdentifiers

/// A shape on the sheet. Millimetres, x right and y down from the sheet's top left corner.
struct DrawnShape: Sendable {
    nonisolated(unsafe) let path: CGPath  // never changed once made
    /// Its edge as points, close enough together that the straight lines between them don't matter.
    let edge: [SIMD2<Double>]

    init(_ path: CGPath) {
        self.path = path
        var points: [SIMD2<Double>] = []
        path.flattened(threshold: 0.01).applyWithBlock { e in
            if e.pointee.type == .moveToPoint || e.pointee.type == .addLineToPoint { points.append(SIMD2(e.pointee.points[0].x, e.pointee.points[0].y)) }
        }
        edge = points
    }

    static func box(_ centre: SIMD2<Double>, _ size: SIMD2<Double>, corner: Double = 0, turn: Double = 0) -> DrawnShape {
        var t = CGAffineTransform(translationX: centre.x, y: centre.y).rotated(by: turn * .pi / 180)
        let r = CGRect(x: -size.x / 2, y: -size.y / 2, width: size.x, height: size.y)
        return DrawnShape(corner > 0 ? CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: &t) : CGPath(rect: r, transform: &t))
    }

    static func disc(_ centre: SIMD2<Double>, _ diameter: Double) -> DrawnShape {
        DrawnShape(CGPath(ellipseIn: CGRect(x: centre.x - diameter / 2, y: centre.y - diameter / 2, width: diameter, height: diameter), transform: nil))
    }

    func with(_ o: DrawnShape) -> DrawnShape { DrawnShape(path.union(o.path)) }
    func without(_ o: DrawnShape) -> DrawnShape { DrawnShape(path.subtracting(o.path)) }

    /// An open-ended spanner, about 150 mm long: a handle, a round head, and a jaw cut into it with its inward corners.
    static func wrench(at c: SIMD2<Double>, turn: Double) -> DrawnShape {
        let d = SIMD2(cos(turn * .pi / 180), sin(turn * .pi / 180))
        return box(c, SIMD2(130, 14), corner: 7, turn: turn).with(disc(c + d * 65, 40)).without(box(c + d * 80, SIMD2(34, 17), turn: turn))
    }

    /// The distance to its edge, negative inside.
    func distance(_ p: SIMD2<Double>) -> Double {
        var best = Double.infinity
        for i in edge.indices {
            let a = edge[i], ab = edge[(i + 1) % edge.count] - a, l = simd_length_squared(ab)
            let t = l > 0 ? min(max(simd_dot(p - a, ab) / l, 0), 1) : 0
            best = min(best, simd_distance(p, a + ab * t))
        }
        return path.contains(CGPoint(x: p.x, y: p.y)) ? -best : best
    }

    var area: Double {
        abs(edge.indices.reduce(0.0) { $0 + edge[$1].x * edge[($1 + 1) % edge.count].y - edge[$1].y * edge[($1 + 1) % edge.count].x }) / 2
    }
}

struct DrawnPhoto: Sendable {
    var width = 1600
    var height = 1200
    /// The lens, as a camera writes it down: 52 mm on 35 mm film is an iPhone at 2×.
    var lens = 52.0
    /// The sheet as it lies: across, and down.
    var sheet: SIMD2<Double>? = SIMD2(297, 210)
    /// Where the camera is over the sheet's plane, and the point it looks at, mm.
    var camera = SIMD3(148.5, 105.0, 620.0)
    var target = SIMD2(148.5, 105.0)
    var objects: [(shape: DrawnShape, colour: SIMD3<Double>)] = []
    var thickness = 0.0
    var paper = SIMD3(236.0, 234.0, 228.0)
    var table = SIMD3(96.0, 74.0, 58.0)
    /// How much darker the light is in one corner than in the other.
    var falloff = 0.25
    /// How dark the shadow is where it is deepest.
    var shadow = 0.35

    /// Tilted by so many degrees towards a direction (0 = seen from the right, 90 = from below), as far away as `distance`.
    static func tilted(_ degrees: Double, towards: Double = 90, distance: Double = 620, sheet: SIMD2<Double> = SIMD2(297, 210)) -> DrawnPhoto {
        var p = DrawnPhoto()
        p.sheet = sheet
        p.target = sheet / 2
        let t = degrees * .pi / 180, d = towards * .pi / 180
        p.camera = SIMD3(p.target.x + sin(t) * cos(d) * distance, p.target.y + sin(t) * sin(d) * distance, cos(t) * distance)
        return p
    }

    private var focal: Double { lens / 43.27 * (Double(width * width + height * height)).squareRoot() }

    /// Where a point shows in the photo, in pixels; `up`: how far above the table it is, mm.
    func pixel(_ p: SIMD2<Double>, up: Double = 0) -> SIMD2<Double> {
        // z goes into the table, so that x right, y down, z is a right-handed frame.
        let at = SIMD3(camera.x, camera.y, -camera.z)
        let ahead = simd_normalize(SIMD3(target.x, target.y, 0) - at)
        let right = simd_normalize(simd_cross(SIMD3(0, 1, 0), ahead)), down = simd_cross(ahead, right)
        let v = SIMD3(p.x, p.y, -up) - at
        return SIMD2(simd_dot(v, right), simd_dot(v, down)) / simd_dot(v, ahead) * focal + SIMD2(Double(width), Double(height)) / 2
    }

    func image() -> CGImage {
        // At twice the size, and then halved: every edge gets as soft as a lens makes it.
        let big = Self.context(width * 2, height * 2)
        big.translateBy(x: 0, y: CGFloat(height * 2))
        big.scaleBy(x: 2, y: -2)
        func fill(_ points: [SIMD2<Double>], up: Double = 0) {
            big.addLines(between: points.map { let q = pixel($0, up: up); return CGPoint(x: q.x, y: q.y) })
            big.fillPath()
        }
        func colour(_ c: SIMD3<Double>) -> CGColor { CGColor(srgbRed: c.x / 255, green: c.y / 255, blue: c.z / 255, alpha: 1) }
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        big.setFillColor(colour(table))
        big.fill(all)
        big.setFillColor(CGColor(gray: 0, alpha: 0.12))
        for k in stride(from: 0, to: width, by: 46) { big.fill(CGRect(x: k, y: 0, width: 13 + k % 7, height: height)) }  // planks
        if let sheet {
            big.setFillColor(colour(paper))
            fill([.zero, SIMD2(sheet.x, 0), sheet, SIMD2(0, sheet.y)])
        }
        for o in objects {
            big.saveGState()
            // A soft shadow to one side, in the big picture's own pixels.
            big.setShadow(offset: CGSize(width: 14, height: -20), blur: 44, color: CGColor(gray: 0, alpha: shadow))
            big.setFillColor(colour(o.colour))
            fill(o.shape.edge)
            big.restoreGState()
            big.setFillColor(colour(o.colour))
            if thickness > 0 { for k in 0...20 { fill(o.shape.edge, up: thickness * Double(k) / 20) } }
        }
        // The light falls off from one corner to the other.
        big.setBlendMode(.multiply)
        let fade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1 - falloff, alpha: 1)] as CFArray, locations: nil)!
        big.drawLinearGradient(fade, start: .zero, end: CGPoint(x: width, y: height), options: [])

        let out = Self.context(width, height)
        out.interpolationQuality = .high
        out.draw(big.makeImage()!, in: all)
        out.draw(Self.grain, in: CGRect(x: 0, y: 0, width: 256, height: 256), byTiling: true)
        return out.makeImage()!
    }

    private static func context(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// Coloured specks, faint enough to change what is under them by about 5 of 255 either way; the same ones every time.
    private static let grain: CGImage = {
        var seed: UInt64 = 12345
        var bytes = [UInt8](repeating: 0, count: 256 * 256 * 4)
        for k in stride(from: 0, to: bytes.count, by: 4) {
            for c in 0..<3 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                bytes[k + c] = UInt8(Double(seed >> 56) / 255 * 10)
            }
            bytes[k + 3] = 10
        }
        return CGImage(width: 256, height: 256, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 1024, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: CGDataProvider(data: Data(bytes) as CFData)!,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }()

    /// The photo as a file. `orientation`: how the camera was held (EXIF), with the picture stored turned to match; `saysLens`: whether the
    /// file still has the camera's notes.
    /// Drawn off the main thread: other tests in the same run wait there for things that move.
    @concurrent func file(_ type: UTType = .jpeg, orientation: CGImagePropertyOrientation = .up, saysLens: Bool = true) async -> Data {
        var picture = image()
        if orientation != .up { picture = Self.turned(picture, orientation) }
        let data = NSMutableData()
        let to = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        var notes: [CFString: Any] = [kCGImagePropertyOrientation: orientation.rawValue, kCGImageDestinationLossyCompressionQuality: 0.9]
        if saysLens { notes[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifFocalLenIn35mmFilm: Int(lens)] }
        CGImageDestinationAddImage(to, picture, notes as CFDictionary)
        precondition(CGImageDestinationFinalize(to))
        return data as Data
    }

    /// The picture as the sensor stores it when it has to be turned by `orientation` to be seen upright: `right` is a phone held upright.
    private static func turned(_ image: CGImage, _ orientation: CGImagePropertyOrientation) -> CGImage {
        let w = image.width, h = image.height, quarter = orientation == .right || orientation == .left
        let c = context(quarter ? h : w, quarter ? w : h)
        switch orientation {
        case .right: c.translateBy(x: CGFloat(h), y: 0); c.rotate(by: .pi / 2)
        case .left: c.translateBy(x: 0, y: CGFloat(w)); c.rotate(by: -.pi / 2)
        case .down: c.translateBy(x: CGFloat(w), y: CGFloat(h)); c.rotate(by: .pi)
        default: break
        }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()!
    }
}

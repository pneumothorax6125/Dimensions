// Reads Radiance .hdr pictures (RGBE, flat or run-length encoded scanlines) into linear floating-point colour.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A picture in linear light, three floats a pixel (red, green, blue), rows from the top.
struct HDRImage: Sendable {
    let width: Int
    let height: Int
    var pixels: [Float]

    func pixel(_ x: Int, _ y: Int) -> SIMD3<Float> {
        let i = (y * width + x) * 3
        return SIMD3(pixels[i], pixels[i + 1], pixels[i + 2])
    }
}

/// The Radiance RGBE format the bundled HDRIs come in. Only what such files use is read: the 32-bit RGBE format, the
/// standard orientation (-Y height +X width), and scanlines either flat or in the "new" run-length encoding. The old
/// run-length encoding (repeat markers of 1, 1, 1) is not read; no current tool writes it.
enum RadianceHDR {
    enum DecodeError: Error, Equatable {
        case notRadiance, unsupportedFormat, unsupportedOrientation, truncated, badRunLength
    }

    static func decode(_ data: Data) throws -> HDRImage {
        try data.withUnsafeBytes { raw -> HDRImage in
            let bytes = raw.bindMemory(to: UInt8.self)
            var at = 0
            // The header: text lines up to an empty one, then the size line.
            func line() throws -> String {
                let start = at
                while at < bytes.count, bytes[at] != 0x0A { at += 1 }
                guard at < bytes.count else { throw DecodeError.truncated }
                let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<at]), as: UTF8.self)
                at += 1
                return text
            }
            let magic = try line()
            guard magic.hasPrefix("#?RADIANCE") || magic.hasPrefix("#?RGBE") else { throw DecodeError.notRadiance }
            while true {
                let l = try line()
                if l.isEmpty { break }
                if l.hasPrefix("FORMAT="), l != "FORMAT=32-bit_rle_rgbe" { throw DecodeError.unsupportedFormat }
            }
            let size = try line().split(separator: " ")
            guard size.count == 4, size[0] == "-Y", size[2] == "+X", let height = Int(size[1]), let width = Int(size[3]),
                  width > 0, height > 0 else { throw DecodeError.unsupportedOrientation }

            // RGBE to linear: the mantissas scaled by 2^(exponent - 136), as stb_image and most readers do; an exponent of 0 is black.
            var scale = [Float](repeating: 0, count: 256)
            for e in 1..<256 { scale[e] = Float(sign: .plus, exponent: e - 136, significand: 1) }

            var pixels = [Float](repeating: 0, count: width * height * 3)
            var scanline = [UInt8](repeating: 0, count: width * 4)
            for y in 0..<height {
                let encoded = width >= 8 && width < 0x8000 && at + 4 <= bytes.count
                    && bytes[at] == 2 && bytes[at + 1] == 2 && (Int(bytes[at + 2]) << 8 | Int(bytes[at + 3])) == width
                if encoded {
                    // Each of the four channels on its own, in runs: a count over 128 repeats the next byte, else that many bytes follow.
                    at += 4
                    for channel in 0..<4 {
                        var x = 0
                        while x < width {
                            guard at < bytes.count else { throw DecodeError.truncated }
                            var count = Int(bytes[at]); at += 1
                            if count > 128 {
                                count -= 128
                                guard count <= width - x, at < bytes.count else { throw DecodeError.badRunLength }
                                let value = bytes[at]; at += 1
                                for i in 0..<count { scanline[(x + i) * 4 + channel] = value }
                            } else {
                                guard count > 0, count <= width - x, at + count <= bytes.count else { throw DecodeError.badRunLength }
                                for i in 0..<count { scanline[(x + i) * 4 + channel] = bytes[at + i] }
                                at += count
                            }
                            x += count
                        }
                    }
                } else {
                    guard at + width * 4 <= bytes.count else { throw DecodeError.truncated }
                    for i in 0..<(width * 4) { scanline[i] = bytes[at + i] }
                    at += width * 4
                }
                var o = y * width * 3
                for x in 0..<width {
                    let f = scale[Int(scanline[x * 4 + 3])]
                    pixels[o] = Float(scanline[x * 4]) * f
                    pixels[o + 1] = Float(scanline[x * 4 + 1]) * f
                    pixels[o + 2] = Float(scanline[x * 4 + 2]) * f
                    o += 3
                }
            }
            return HDRImage(width: width, height: height, pixels: pixels)
        }
    }
}

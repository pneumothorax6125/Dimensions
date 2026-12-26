// 3MF export: the format slicers read, with units, one object per body and a colour for each (as a Materials-extension colour group).
// A 3MF file is a zip with three small parts; the parts are stored without compression, which every reader accepts.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation

public enum ThreeMF {
    /// One body in the file.
    public struct Object {
        public var name: String
        public var mesh: Mesh
        public var color: BodyColor?
        /// Faces that are not the body's colour, by face name (the names in `mesh.faceNames`).
        public var faceColors: [String: BodyColor]
        /// Its spots printed solid, where they are in the file.
        public var solidSpots: [SolidSpot]

        public init(name: String, mesh: Mesh, color: BodyColor? = nil, faceColors: [String: BodyColor] = [:], solidSpots: [SolidSpot] = []) {
            self.name = name
            self.mesh = mesh
            self.color = color
            self.faceColors = faceColors
            self.solidSpots = solidSpots
        }
    }

    /// The numbers the things in the file have. The bodies come first, from 2 (1 is the colours). A body with solid spots is put together
    /// from its own mesh and a ball for each spot, under a number of its own, which is the one that is printed.
    struct Numbers {
        var whole: [Int]
        var spots: [[Int]]

        init(_ objects: [Object]) {
            var next = objects.count + 2
            whole = []; spots = []
            for (n, object) in objects.enumerated() {
                spots.append(object.solidSpots.indices.map { next + $0 })
                next += object.solidSpots.count
                whole.append(object.solidSpots.isEmpty ? n + 2 : next)
                if !object.solidSpots.isEmpty { next += 1 }
            }
        }
    }

    /// A ball as a closed mesh.
    static func ball(at c: SIMD3<Double>, radius: Double, steps: Int = 24) -> (vertices: [SIMD3<Float>], triangles: [(Int, Int, Int)]) {
        let rings = steps / 2
        var vertices = [SIMD3<Float>(c + SIMD3(0, 0, radius))], triangles: [(Int, Int, Int)] = []
        for ring in 1..<rings {
            let a = Double.pi * Double(ring) / Double(rings)
            for k in 0..<steps {
                let b = 2 * Double.pi * Double(k) / Double(steps)
                vertices.append(SIMD3<Float>(c + radius * SIMD3(sin(a) * cos(b), sin(a) * sin(b), cos(a))))
            }
        }
        vertices.append(SIMD3<Float>(c - SIMD3(0, 0, radius)))
        func at(_ ring: Int, _ k: Int) -> Int { ring == 0 ? 0 : ring == rings ? vertices.count - 1 : 1 + (ring - 1) * steps + k % steps }
        for ring in 0..<rings {
            for k in 0..<steps {
                if ring > 0 { triangles.append((at(ring, k), at(ring + 1, k), at(ring, k + 1))) }
                if ring < rings - 1 { triangles.append((at(ring, k + 1), at(ring + 1, k), at(ring + 1, k + 1))) }
            }
        }
        return (vertices, triangles)
    }

    /// The bytes of a 3MF file holding these objects, in millimetres. Throws if there is no triangle to write.
    /// `choices` are the print settings kept with the part: each object carries them, for Bambu Studio.
    public static func data(_ objects: [Object], choices: PrintChoices = PrintChoices()) throws -> Data {
        let usable = objects.filter { !$0.mesh.indices.isEmpty }
        guard !usable.isEmpty else { throw KernelError(message: "3MF export: there is no surface to write") }
        let model = Data(modelXML(usable).utf8)
        var zip = ZipWriter()
        zip.add("[Content_Types].xml", Data(contentTypes.utf8))
        zip.add("_rels/.rels", Data(rels.utf8))
        zip.add("3D/3dmodel.model", model)
        if !choices.slicerSettings.isEmpty || usable.contains(where: { !$0.solidSpots.isEmpty }) { zip.add("Metadata/model_settings.config", Data(settingsXML(usable, choices).utf8)) }
        return zip.finish()
    }

    public static func write(_ objects: [Object], to url: URL, choices: PrintChoices = PrintChoices()) throws {
        try data(objects, choices: choices).write(to: url, options: .atomic)
    }

    /// Each object's own print settings, in the file and by the names Bambu Studio keeps them. It reads this file from any app's 3MF, and
    /// then takes the name, the colour's filament and the list of the object's meshes from here too, so they are all repeated.
    static func settingsXML(_ objects: [Object], _ choices: PrintChoices) -> String {
        func entry(_ key: String, _ value: String) -> String { "<metadata key=\"\(key)\" value=\"\(escape(value))\"/>\n" }
        let colors = colorList(objects), numbers = Numbers(objects)
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<config>\n"
        for (n, object) in objects.enumerated() {
            xml += "<object id=\"\(numbers.whole[n])\">\n" + entry("name", object.name)
            if let color = object.color, let index = colors.firstIndex(of: color) { xml += entry("extruder", String(index + 1)) }
            for s in choices.slicerSettings { xml += entry(s.key, s.value) }
            xml += "<part id=\"\(n + 2)\" subtype=\"normal_part\">\n" + entry("name", object.name) + "</part>\n"
            for (spot, id) in zip(object.solidSpots, numbers.spots[n]) {
                xml += "<part id=\"\(id)\" subtype=\"modifier_part\">\n" + entry("name", "Solid spot")
                    + spot.slicerSettings.map { entry($0.key, $0.value) }.joined() + "</part>\n"
            }
            xml += "</object>\n"
        }
        return xml + "</config>\n"
    }

    /// The colours in the file, in the order they are first used.
    private static func colorList(_ objects: [Object]) -> [BodyColor] {
        var colors: [BodyColor] = []
        var seen = Set<BodyColor>()
        for object in objects {
            for c in (object.color.map { [$0] } ?? []) + object.faceColors.keys.sorted().map({ object.faceColors[$0]! }) where seen.insert(c).inserted {
                colors.append(c)
            }
        }
        return colors
    }

    /// Tessellates the bodies and writes them as one 3MF file. `deflection` is the chord error in mm. `spots`: for each body its spots
    /// printed solid, moved to where the body is in the file (`choices` has them in the design).
    public static func write(_ bodies: [(name: String, body: KBody, color: BodyColor?, faceColors: [String: BodyColor])], to url: URL,
                             deflection: Double = 0.02, choices: PrintChoices = PrintChoices(), spots: [[SolidSpot]] = []) throws {
        let objects = try bodies.enumerated().map { n, b in
            Object(name: b.name, mesh: try b.body.tessellate(linearDeflection: deflection), color: b.color, faceColors: b.faceColors,
                   solidSpots: n < spots.count ? spots[n] : [])
        }
        try write(objects, to: url, choices: choices)
    }

    // MARK: Parts

    private static let contentTypes = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">\
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>\
        <Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>\
        <Default Extension="config" ContentType="text/xml"/>\
        </Types>
        """

    private static let rels = """
        <?xml version="1.0" encoding="UTF-8"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
        <Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>\
        </Relationships>
        """

    static func modelXML(_ objects: [Object]) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        xml += "<model unit=\"millimeter\" xml:lang=\"en-US\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\" xmlns:m=\"http://schemas.microsoft.com/3dmanufacturing/material/2015/02\">\n"
        xml += "<metadata name=\"Application\">Dimensions</metadata>\n<resources>\n"

        // Colours go in one colour group of the Materials extension (resource 1); objects point at their entry. Slicers
        // (Bambu Studio, OrcaSlicer) read these and ignore the core spec's base materials.
        let colors = colorList(objects)
        let colorIndex = Dictionary(uniqueKeysWithValues: colors.enumerated().map { ($0.element, $0.offset) })
        if !colors.isEmpty {
            xml += "<m:colorgroup id=\"1\">\n"
            for c in colors { xml += "<m:color color=\"\(c.hex)FF\"/>\n" }
            xml += "</m:colorgroup>\n"
        }

        for (n, object) in objects.enumerated() {
            let id = n + 2
            var attributes = "id=\"\(id)\" name=\"\(escape(object.name))\" type=\"model\""
            if let color = object.color, let index = colorIndex[color] { attributes += " pid=\"1\" pindex=\"\(index)\"" }
            xml += "<object \(attributes)>\n<mesh>\n"
            let (vertices, triangles, sources) = weldedWithSources(object.mesh)
            // A face with a colour of its own names it on each of its triangles; the others follow the object's.
            let triangleColor: [Int?] = sources.map { source in
                let face = source < object.mesh.triangleFace.count ? Int(object.mesh.triangleFace[source]) : -1
                guard face >= 0, face < object.mesh.faceNames.count, let c = object.faceColors[object.mesh.faceNames[face]] else { return nil }
                return colorIndex[c]
            }
            xml += "<vertices>\n"
            for v in vertices { xml += "<vertex x=\"\(number(v.x))\" y=\"\(number(v.y))\" z=\"\(number(v.z))\"/>\n" }
            xml += "</vertices>\n<triangles>\n"
            for (n, t) in triangles.enumerated() {
                var extra = ""
                if let index = triangleColor[n] { extra = " pid=\"1\" p1=\"\(index)\"" }
                xml += "<triangle v1=\"\(t.0)\" v2=\"\(t.1)\" v3=\"\(t.2)\"\(extra)/>\n"
            }
            xml += "</triangles>\n</mesh>\n</object>\n"
        }
        let numbers = Numbers(objects)
        for (n, object) in objects.enumerated() where !object.solidSpots.isEmpty {
            for (spot, id) in zip(object.solidSpots, numbers.spots[n]) {
                let ball = ball(at: spot.at, radius: spot.radius)
                xml += "<object id=\"\(id)\" name=\"Solid spot\" type=\"model\">\n<mesh>\n<vertices>\n"
                for v in ball.vertices { xml += "<vertex x=\"\(number(v.x))\" y=\"\(number(v.y))\" z=\"\(number(v.z))\"/>\n" }
                xml += "</vertices>\n<triangles>\n"
                for t in ball.triangles { xml += "<triangle v1=\"\(t.0)\" v2=\"\(t.1)\" v3=\"\(t.2)\"/>\n" }
                xml += "</triangles>\n</mesh>\n</object>\n"
            }
            xml += "<object id=\"\(numbers.whole[n])\" name=\"\(escape(object.name))\" type=\"model\">\n<components>\n"
            for id in [n + 2] + numbers.spots[n] { xml += "<component objectid=\"\(id)\"/>\n" }
            xml += "</components>\n</object>\n"
        }
        xml += "</resources>\n<build>\n"
        for id in numbers.whole { xml += "<item objectid=\"\(id)\"/>\n" }
        xml += "</build>\n</model>\n"
        return xml
    }

    /// The mesh with equal corner points merged, which is what a slicer needs to see a closed surface, and without
    /// the triangles that collapsed to a line or a point when merged.
    static func welded(_ mesh: Mesh) -> (vertices: [SIMD3<Float>], triangles: [(UInt32, UInt32, UInt32)]) {
        let w = weldedWithSources(mesh)
        return (w.vertices, w.triangles)
    }

    /// As `welded`, also giving each kept triangle's number in the original mesh (to find its face).
    static func weldedWithSources(_ mesh: Mesh) -> (vertices: [SIMD3<Float>], triangles: [(UInt32, UInt32, UInt32)], sources: [Int]) {
        struct Key: Hashable { var x: UInt32, y: UInt32, z: UInt32 }
        let count = mesh.positions.count / 3
        var remap = [UInt32](repeating: 0, count: count)
        var seen: [Key: UInt32] = [:]
        var vertices: [SIMD3<Float>] = []
        for i in 0..<count {
            // -0 and 0 are the same point.
            let p = SIMD3(mesh.positions[3 * i] + 0, mesh.positions[3 * i + 1] + 0, mesh.positions[3 * i + 2] + 0)
            let key = Key(x: p.x.bitPattern, y: p.y.bitPattern, z: p.z.bitPattern)
            if let existing = seen[key] { remap[i] = existing; continue }
            let new = UInt32(vertices.count)
            seen[key] = new
            remap[i] = new
            vertices.append(p)
        }
        var triangles: [(UInt32, UInt32, UInt32)] = []
        var sources: [Int] = []
        triangles.reserveCapacity(mesh.indices.count / 3)
        var t = 0
        while t + 2 < mesh.indices.count {
            let i0 = Int(mesh.indices[t]), i1 = Int(mesh.indices[t + 1]), i2 = Int(mesh.indices[t + 2])
            t += 3
            guard i0 < count, i1 < count, i2 < count else { continue }
            let a = remap[i0], b = remap[i1], c = remap[i2]
            if a != b && b != c && a != c { triangles.append((a, b, c)); sources.append(t / 3 - 1) }
        }
        return (vertices, triangles, sources)
    }

    private static func number(_ v: Float) -> String {
        v == v.rounded() && abs(v) < 1e9 ? String(Int(v)) : String(v)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// A zip file written with stored (uncompressed) entries.
struct ZipWriter {
    private var body = Data()
    private var directory = Data()
    private var entries: UInt16 = 0

    mutating func add(_ name: String, _ content: Data) {
        let nameBytes = Data(name.utf8)
        let crc = Self.crc32(content)
        let offset = UInt32(body.count)
        // Local file header.
        body.appendLE(UInt32(0x04034b50)); body.appendLE(UInt16(20)); body.appendLE(UInt16(0x0800)); body.appendLE(UInt16(0))
        body.appendLE(UInt16(0)); body.appendLE(UInt16(0x21))  // time 00:00, date 1980-01-01
        body.appendLE(crc); body.appendLE(UInt32(content.count)); body.appendLE(UInt32(content.count))
        body.appendLE(UInt16(nameBytes.count)); body.appendLE(UInt16(0))
        body.append(nameBytes); body.append(content)
        // Central directory entry.
        directory.appendLE(UInt32(0x02014b50)); directory.appendLE(UInt16(20)); directory.appendLE(UInt16(20))
        directory.appendLE(UInt16(0x0800)); directory.appendLE(UInt16(0))
        directory.appendLE(UInt16(0)); directory.appendLE(UInt16(0x21))
        directory.appendLE(crc); directory.appendLE(UInt32(content.count)); directory.appendLE(UInt32(content.count))
        directory.appendLE(UInt16(nameBytes.count)); directory.appendLE(UInt16(0)); directory.appendLE(UInt16(0))
        directory.appendLE(UInt16(0)); directory.appendLE(UInt16(0)); directory.appendLE(UInt32(0)); directory.appendLE(offset)
        directory.append(nameBytes)
        entries += 1
    }

    func finish() -> Data {
        var out = body
        let start = UInt32(body.count)
        out.append(directory)
        out.appendLE(UInt32(0x06054b50)); out.appendLE(UInt16(0)); out.appendLE(UInt16(0))
        out.appendLE(entries); out.appendLE(entries)
        out.appendLE(UInt32(directory.count)); out.appendLE(start); out.appendLE(UInt16(0))
        return out
    }

    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

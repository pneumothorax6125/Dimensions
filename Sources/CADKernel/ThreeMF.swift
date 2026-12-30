// 3MF export: the format slicers read, with units, one object per body and a colour for each (as a Materials-extension colour group).
// A 3MF file is a zip with three small parts; the parts are stored without compression, which every reader accepts.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import simd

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
        public var regions: Regions
        /// Bodies printed as part of this one, in a colour of their own.
        public var inlays: [Inlay]

        public init(name: String, mesh: Mesh, color: BodyColor? = nil, faceColors: [String: BodyColor] = [:], solidSpots: [SolidSpot] = [],
                    regions: Regions = Regions(), inlays: [Inlay] = []) {
            self.name = name
            self.mesh = mesh
            self.color = color
            self.faceColors = faceColors
            self.solidSpots = solidSpots
            self.regions = regions
            self.inlays = inlays
        }
    }

    public struct Inlay {
        public var name: String
        public var mesh: Mesh
        public var color: BodyColor?
        public init(name: String, mesh: Mesh, color: BodyColor?) { self.name = name; self.mesh = mesh; self.color = color }
    }

    /// What is different in one place of a body. Heights are over the body's lowest point, which is on the bed.
    public struct Regions {
        public var colorChanges: [ColorChange] = []
        public var layerRanges: [LayerRange] = []
        /// By the names of the faces in the body's mesh.
        public var paint: [String: FacePaint] = [:]
        /// The rooms behind the open faces, printed as bare infill.
        public var open: [Mesh] = []

        public init(colorChanges: [ColorChange] = [], layerRanges: [LayerRange] = [], paint: [String: FacePaint] = [:]) {
            self.colorChanges = colorChanges; self.layerRanges = layerRanges; self.paint = paint
        }

        /// What `choices` say about a body.
        public init(_ choices: PrintChoices, body: FeatureID) {
            self.init(colorChanges: choices.colorChanges(of: body), layerRanges: choices.layerRanges(of: body),
                      paint: Dictionary((choices.facePaint ?? []).filter { $0.body == body }.map { ($0.face, $0) }, uniquingKeysWith: { a, _ in a }))
        }

        public var isEmpty: Bool { colorChanges.isEmpty && layerRanges.isEmpty && paint.isEmpty }
    }

    /// A further mesh of an object: another body in it, or a shape inside which other settings hold.
    struct Extra {
        var name: String
        var vertices: [SIMD3<Float>]
        var triangles: [(Int, Int, Int)]
        var isModifier: Bool
        var settings: [(key: String, value: String)]
    }

    static func extras(_ object: Object, _ colors: [BodyColor?]) -> [Extra] {
        func filament(_ c: BodyColor?) -> [(key: String, value: String)] {
            c.flatMap { colors.firstIndex(of: $0) }.map { [("extruder", String($0 + 1))] } ?? []
        }
        var out = object.inlays.map { inlay -> Extra in
            let (vertices, triangles) = welded(inlay.mesh)
            return Extra(name: inlay.name, vertices: vertices, triangles: triangles.map { (Int($0.0), Int($0.1), Int($0.2)) }, isModifier: false, settings: filament(inlay.color))
        }
        out += object.solidSpots.map { spot in
            let ball = ball(at: spot.at, radius: spot.radius)
            return Extra(name: "Solid spot", vertices: ball.vertices, triangles: ball.triangles, isModifier: true, settings: spot.slicerSettings)
        }
        guard !object.regions.isEmpty, let whole = box(of: object.mesh, where: { _ in true }) else { return out }
        // A box from each height to the next change, a little wider than the body.
        for (k, change) in object.regions.colorChanges.enumerated() {
            let next = object.regions.colorChanges.dropFirst(k + 1).first?.height
            let from = whole.min.z + Float(change.height), to = next.map { whole.min.z + Float($0) } ?? whole.max.z + 1
            guard to > from, from < whole.max.z else { continue }
            let b = block(SIMD3(whole.min.x - 1, whole.min.y - 1, from), SIMD3(whole.max.x + 1, whole.max.y + 1, to))
            out.append(Extra(name: "Colour from \(String(format: "%g", change.height)) mm", vertices: b.vertices, triangles: b.triangles, isModifier: true,
                             settings: filament(change.color)))
        }
        for room in object.regions.open {
            let (vertices, triangles) = welded(room)
            out.append(Extra(name: "Open infill", vertices: vertices, triangles: triangles.map { (Int($0.0), Int($0.1), Int($0.2)) }, isModifier: true,
                             settings: FacePaint.openSettings))
        }
        for (face, paint) in object.regions.paint.sorted(by: { $0.key < $1.key }) where paint.ironed {
            guard let n = object.mesh.faceNames.firstIndex(of: face), let f = box(of: object.mesh, where: { $0 == n }) else { continue }
            let b = block(f.min - SIMD3(0.5, 0.5, 0.5), f.max + SIMD3(0.5, 0.5, 0.5))
            out.append(Extra(name: "Ironed face", vertices: b.vertices, triangles: b.triangles, isModifier: true, settings: [("ironing_type", "top")]))
        }
        return out
    }

    /// The room the triangles of some faces take.
    public static func box(of mesh: Mesh, where wanted: (Int) -> Bool) -> (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        for t in 0..<mesh.indices.count / 3 where wanted(t < mesh.triangleFace.count ? Int(mesh.triangleFace[t]) : -1) {
            for k in 0..<3 {
                let i = 3 * Int(mesh.indices[3 * t + k])
                let p = SIMD3(mesh.positions[i], mesh.positions[i + 1], mesh.positions[i + 2])
                lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p)
            }
        }
        return lo.x <= hi.x ? (lo, hi) : nil
    }

    static func block(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> (vertices: [SIMD3<Float>], triangles: [(Int, Int, Int)]) {
        let v = (0..<8).map { SIMD3($0 & 1 == 0 ? a.x : b.x, $0 & 2 == 0 ? a.y : b.y, $0 & 4 == 0 ? a.z : b.z) }
        return (v, [(0, 2, 3), (0, 3, 1), (4, 5, 7), (4, 7, 6), (0, 1, 5), (0, 5, 4), (2, 6, 7), (2, 7, 3), (0, 4, 6), (0, 6, 2), (1, 3, 7), (1, 7, 5)])
    }

    /// The numbers the things in the file have. The bodies come first, from 2 (1 is the colours). A body with further meshes is put together
    /// from its own mesh and those, under a number of its own, which is the one that is printed.
    struct Numbers {
        var whole: [Int]
        var extras: [[Int]]

        init(_ counts: [Int]) {
            var next = counts.count + 2
            whole = []; extras = []
            for (n, count) in counts.enumerated() {
                extras.append((0..<count).map { next + $0 })
                next += count
                whole.append(count == 0 ? n + 2 : next)
                if count > 0 { next += 1 }
            }
        }
    }

    /// Bambu Studio's mark for a triangle painted whole with a filament (1 is the first): its own way of writing a brush stroke.
    static func paintMark(_ filament: Int) -> String {
        filament == 1 ? "4" : filament == 2 ? "8" : String(format: "%XC", filament - 3)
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
        let model = Data(modelXML(usable, choices).utf8)
        var zip = ZipWriter()
        zip.add("[Content_Types].xml", Data(contentTypes.utf8))
        zip.add("_rels/.rels", Data(rels.utf8))
        zip.add("3D/3dmodel.model", model)
        let colors = colorList(usable, choices)
        if !choices.slicerSettings.isEmpty || colors.count > 1 || usable.contains(where: { !$0.inlays.isEmpty || !$0.solidSpots.isEmpty || !$0.regions.isEmpty }) {
            zip.add("Metadata/model_settings.config", Data(settingsXML(usable, choices).utf8))
        }
        if usable.contains(where: { !$0.regions.layerRanges.isEmpty }) { zip.add("Metadata/layer_config_ranges.xml", Data(layersXML(usable, choices).utf8)) }
        return zip.finish()
    }

    public static func write(_ objects: [Object], to url: URL, choices: PrintChoices = PrintChoices()) throws {
        for object in objects {
            for mesh in [object.mesh] + object.inlays.map(\.mesh) {
                guard let face = mesh.openFace else { continue }
                throw KernelError(message: "3MF export: the face \(face) can't be cut into triangles, so the file would have a hole there. Move or resize what meets at that face a little")
            }
        }
        try data(objects, choices: choices).write(to: url, options: .atomic)
    }

    /// Each object's own print settings, in the file and by the names Bambu Studio keeps them. It reads this file from any app's 3MF, and
    /// then takes the name, the colour's filament and the list of the object's meshes from here too, so they are all repeated.
    static func settingsXML(_ objects: [Object], _ choices: PrintChoices) -> String {
        func entry(_ key: String, _ value: String) -> String { "<metadata key=\"\(key)\" value=\"\(escape(value))\"/>\n" }
        let colors = colorList(objects, choices), extras = objects.map { extras($0, colors) }, numbers = Numbers(extras.map(\.count))
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<config>\n"
        for (n, object) in objects.enumerated() {
            xml += "<object id=\"\(numbers.whole[n])\">\n" + entry("name", object.name)
            if let color = object.color, let index = colors.firstIndex(of: color) { xml += entry("extruder", String(index + 1)) }
            for s in choices.slicerSettings { xml += entry(s.key, s.value) }
            xml += "<part id=\"\(n + 2)\" subtype=\"normal_part\">\n" + entry("name", object.name) + "</part>\n"
            for (extra, id) in zip(extras[n], numbers.extras[n]) {
                xml += "<part id=\"\(id)\" subtype=\"\(extra.isModifier ? "modifier_part" : "normal_part")\">\n" + entry("name", extra.name)
                    + extra.settings.map { entry($0.key, $0.value) }.joined() + "</part>\n"
            }
            xml += "</object>\n"
        }
        return xml + "</config>\n"
    }

    /// Where an object's layers have a height of their own. Bambu Studio wants the whole height of the first range from the bed on.
    static func layersXML(_ objects: [Object], _ choices: PrintChoices) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<objects>\n"
        for (n, object) in objects.enumerated() where !object.regions.layerRanges.isEmpty {
            xml += "<object id=\"\(n + 1)\">\n"
            for r in object.regions.layerRanges {
                xml += "<range min_z=\"\(String(format: "%g", r.from))\" max_z=\"\(String(format: "%g", r.to))\">\n"
                    + "<option opt_key=\"extruder\">0</option>\n<option opt_key=\"layer_height\">\(String(format: "%g", r.layer))</option>\n</range>\n"
            }
            xml += "</object>\n"
        }
        return xml + "</objects>\n"
    }

    /// The colours in the file by filament, the first one first: each on the filament the user chose for it, the rest in the order they are
    /// first used. A filament nothing is printed with has none.
    static func colorList(_ objects: [Object], _ choices: PrintChoices = PrintChoices()) -> [BodyColor?] {
        slots(objects.flatMap { o in
            // What has no colour is printed with the first filament, so that one is not another colour's.
            (o.color.map { [$0] } ?? []) + o.faceColors.keys.sorted().map { o.faceColors[$0]! } + o.regions.colorChanges.map(\.color) + o.inlays.compactMap(\.color)
        }, choices.colorSlots ?? [:])
    }

    /// The most filaments Bambu Studio takes in one print.
    public static let mostFilaments = 16

    /// Puts colours on filaments.
    public static func slots(_ used: [BodyColor], _ chosen: [String: Int]) -> [BodyColor?] {
        var colors: [BodyColor] = []
        for c in used where !colors.contains(c) { colors.append(c) }
        var out: [BodyColor?] = []
        func put(_ c: BodyColor, _ slot: Int) {
            while out.count <= slot { out.append(nil) }
            out[slot] = c
        }
        var rest: [BodyColor] = []
        for c in colors {
            if let s = chosen[c.hex], (1...mostFilaments).contains(s), s > out.count || out[s - 1] == nil { put(c, s - 1) } else { rest.append(c) }
        }
        for c in rest { put(c, out.firstIndex { $0 == nil } ?? out.count) }
        return out
    }

    /// Tessellates the bodies and writes them as one 3MF file. `deflection` is the chord error in mm. `spots`: for each body its spots
    /// printed solid, moved to where the body is in the file (`choices` has them in the design).
    public static func write(_ bodies: [(name: String, body: KBody, color: BodyColor?, faceColors: [String: BodyColor])], to url: URL,
                             deflection: Double = 0.02, choices: PrintChoices = PrintChoices(), spots: [[SolidSpot]] = [], ids: [FeatureID] = []) throws {
        let objects = try bodies.enumerated().map { n, b in
            var regions = n < ids.count ? Regions(choices, body: ids[n]) : Regions()
            regions.open = regions.paint.values.filter(\.open).map(\.face).sorted().compactMap { openRoom(behind: $0, of: b.body) }
            return Object(name: b.name, mesh: try b.body.tessellate(linearDeflection: deflection), color: b.color, faceColors: b.faceColors,
                          solidSpots: n < spots.count ? spots[n] : [], regions: regions)
        }
        try write(ids.isEmpty ? objects : withInlays(objects, ids: ids, choices), to: url, choices: choices)
    }

    /// The room behind a flat face, right through the plate it is on, with a solid rim left round it. Nil when the face is gone or too small.
    static func openRoom(behind face: String, of body: KBody) -> Mesh? {
        guard let frame = try? body.faceFrame(face), let middle = try? body.faceOutlineCenter(face), let outline = try? body.faceOutline(face, offset: -FacePaint.openRim),
              let thick = Regenerator.thickness(of: body, under: face, at: middle) ?? body.bounds.map({ simd_length($0.max - $0.min) }) else { return nil }
        let n = simd_normalize(frame.normal)
        guard let room = try? KBody.extrude([outline], direction: -n, distance: thick + 1, featureID: "open").translated(0.5 * n) else { return nil }
        return try? room.tessellate(linearDeflection: 0.05)
    }

    /// Puts each inlay into the body it lies in: the first copy into the first, and so on.
    static func withInlays(_ objects: [Object], ids: [FeatureID], _ choices: PrintChoices) -> [Object] {
        var out: [Object?] = objects, seen: [FeatureID: Int] = [:]
        for (n, id) in ids.enumerated() where n < objects.count {
            guard let host = choices.inlays?[id], host != id else { continue }
            let copy = seen[id, default: 0]
            seen[id] = copy + 1
            let hosts = ids.indices.filter { ids[$0] == host && $0 < objects.count }
            guard copy < hosts.count else { continue }
            out[hosts[copy]]?.inlays.append(Inlay(name: objects[n].name, mesh: objects[n].mesh, color: objects[n].color))
            out[n] = nil
        }
        return out.compactMap { $0 }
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

    static func modelXML(_ objects: [Object], _ choices: PrintChoices = PrintChoices()) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        xml += "<model unit=\"millimeter\" xml:lang=\"en-US\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\" xmlns:m=\"http://schemas.microsoft.com/3dmanufacturing/material/2015/02\">\n"
        xml += "<metadata name=\"Application\">Dimensions</metadata>\n<resources>\n"

        // Colours go in one colour group of the Materials extension (resource 1); objects point at their entry. Slicers
        // (Bambu Studio, OrcaSlicer) read these and ignore the core spec's base materials.
        let colors = colorList(objects, choices)
        let colorIndex = Dictionary(uniqueKeysWithValues: colors.enumerated().compactMap { n, c in c.map { ($0, n) } })
        if !colors.isEmpty {
            xml += "<m:colorgroup id=\"1\">\n"
            for c in colors { xml += "<m:color color=\"\(c?.hex ?? "#808080")FF\"/>\n" }
            xml += "</m:colorgroup>\n"
        }

        for (n, object) in objects.enumerated() {
            let id = n + 2
            var attributes = "id=\"\(id)\" name=\"\(escape(object.name))\" type=\"model\""
            if let color = object.color, let index = colorIndex[color] { attributes += " pid=\"1\" pindex=\"\(index)\"" }
            xml += "<object \(attributes)>\n<mesh>\n"
            let (vertices, triangles, sources) = weldedWithSources(object.mesh)
            // A face with a colour of its own names it on each of its triangles; the others follow the object's.
            // The marks after it are Bambu Studio's own painting, for the colour and for what else is wanted of the face.
            let faceMarks = object.mesh.faceNames.map { name -> String in
                var out = ""
                if let index = object.faceColors[name].flatMap({ colorIndex[$0] }) { out += " pid=\"1\" p1=\"\(index)\" paint_color=\"\(paintMark(index + 1))\"" }
                if let paint = object.regions.paint[name] {
                    if let support = paint.support { out += " paint_supports=\"\(support == .always ? "4" : "8")\"" }
                    if paint.fuzzy { out += " paint_fuzzy_skin=\"4\"" }
                }
                return out
            }
            xml += "<vertices>\n"
            for v in vertices { xml += "<vertex x=\"\(number(v.x))\" y=\"\(number(v.y))\" z=\"\(number(v.z))\"/>\n" }
            xml += "</vertices>\n<triangles>\n"
            for (n, t) in triangles.enumerated() {
                let face = sources[n] < object.mesh.triangleFace.count ? Int(object.mesh.triangleFace[sources[n]]) : -1
                let extra = faceMarks.indices.contains(face) ? faceMarks[face] : ""
                xml += "<triangle v1=\"\(t.0)\" v2=\"\(t.1)\" v3=\"\(t.2)\"\(extra)/>\n"
            }
            xml += "</triangles>\n</mesh>\n</object>\n"
        }
        let extras = objects.map { extras($0, colors) }, numbers = Numbers(extras.map(\.count))
        for (n, object) in objects.enumerated() where !extras[n].isEmpty {
            for (extra, id) in zip(extras[n], numbers.extras[n]) {
                xml += "<object id=\"\(id)\" name=\"\(escape(extra.name))\" type=\"model\">\n<mesh>\n<vertices>\n"
                for v in extra.vertices { xml += "<vertex x=\"\(number(v.x))\" y=\"\(number(v.y))\" z=\"\(number(v.z))\"/>\n" }
                xml += "</vertices>\n<triangles>\n"
                for t in extra.triangles { xml += "<triangle v1=\"\(t.0)\" v2=\"\(t.1)\" v3=\"\(t.2)\"/>\n" }
                xml += "</triangles>\n</mesh>\n</object>\n"
            }
            xml += "<object id=\"\(numbers.whole[n])\" name=\"\(escape(object.name))\" type=\"model\">\n<components>\n"
            for id in [n + 2] + numbers.extras[n] { xml += "<component objectid=\"\(id)\"/>\n" }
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

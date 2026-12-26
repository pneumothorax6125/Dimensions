// Reads the shapes out of a 3MF file: a zip with one or more XML files of triangles in it, which may be put together from each other, and
// each thing on the plate with its place. Bambu Studio's and OrcaSlicer's own files are read too: they keep each object in a file of its
// own, and shapes that only change settings, block supports or cut something away are left out.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Compression
import Foundation
import simd

public enum ThreeMFReader {
    public struct Thing: Sendable {
        public var name: String
        public var mesh: TriangleMesh
    }

    /// Everything that is on the plate, where it is there, in mm.
    public static func read(_ data: Data) throws -> [Thing] {
        let zip = try ZipReader(data)
        guard let main = zip.names.first(where: { $0.lowercased() == "3d/3dmodel.model" }) ?? zip.names.first(where: { $0.lowercased().hasSuffix(".model") }) else {
            throw KernelError(message: "this isn't a 3MF file Dimensions can read")
        }
        var files: [String: ModelXML] = [:]
        func file(_ path: String) throws -> ModelXML {
            let path = path.hasPrefix("/") ? String(path.dropFirst()) : path
            if let known = files[path] { return known }
            guard let name = zip.names.first(where: { $0.caseInsensitiveCompare(path) == .orderedSame }) else { throw KernelError(message: "the 3MF file is incomplete: \(path) is missing") }
            let read = try ModelXML(zip.content(name))
            files[path] = read
            return read
        }
        let settings = try zip.names.first { $0.lowercased() == "metadata/model_settings.config" }.map { try SettingsXML(zip.content($0)) }
        let root = try file(main)

        func mesh(_ path: String, _ id: String, _ depth: Int, _ skip: Set<String>) throws -> TriangleMesh {
            guard depth < 16 else { throw KernelError(message: "the 3MF file's objects contain each other") }
            let f = try file(path)
            guard let o = f.objects[id] else { return TriangleMesh() }
            var out = o.mesh
            if o.type == "support" { return TriangleMesh() }
            for c in o.components where !skip.contains(c.id) {
                let part = try mesh(c.path ?? path, c.id, depth + 1, [])
                out = out + TriangleMesh(points: part.points.map(c.transform.point), triangles: c.transform.mirrors ? part.triangles.map { SIMD3($0.x, $0.z, $0.y) } : part.triangles)
            }
            return out
        }
        let items = root.items.isEmpty ? root.objects.keys.sorted().map { ModelXML.Component(id: $0) } : root.items
        var things: [Thing] = []
        for item in items {
            let skip = settings?.leftOut[item.id] ?? []
            var m = try mesh(item.path ?? main, item.id, 0, skip)
            guard !m.triangles.isEmpty else { continue }
            let scale = root.unit
            m.points = m.points.map { item.transform.point($0) * scale }
            if item.transform.mirrors { m.triangles = m.triangles.map { SIMD3($0.x, $0.z, $0.y) } }
            var name = settings?.names[item.id] ?? root.objects[item.id]?.name ?? ""
            for ending in [".stl", ".step", ".stp", ".3mf", ".obj"] where name.lowercased().hasSuffix(ending) { name = String(name.dropLast(ending.count)) }
            things.append(Thing(name: name, mesh: m))
        }
        guard !things.isEmpty else { throw KernelError(message: "the 3MF file has no shapes in it") }
        return things
    }
}

/// A place: three columns and a shift, as a 3MF file writes them.
struct Transform3MF: Equatable {
    var x = SIMD3<Double>(1, 0, 0), y = SIMD3<Double>(0, 1, 0), z = SIMD3<Double>(0, 0, 1), shift = SIMD3<Double>.zero

    init(_ text: String?) {
        let v = (text ?? "").split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
        guard v.count == 12 else { return }
        x = SIMD3(v[0], v[1], v[2]); y = SIMD3(v[3], v[4], v[5]); z = SIMD3(v[6], v[7], v[8]); shift = SIMD3(v[9], v[10], v[11])
    }

    func point(_ p: SIMD3<Double>) -> SIMD3<Double> { p.x * x + p.y * y + p.z * z + shift }
    var mirrors: Bool { simd_dot(simd_cross(x, y), z) < 0 }
}

/// One .model file.
final class ModelXML: NSObject, XMLParserDelegate {
    struct Component { var id: String; var path: String?; var transform = Transform3MF(nil) }
    struct Object { var name: String; var type: String; var mesh = TriangleMesh(); var components: [Component] = [] }

    private(set) var unit = 1.0
    private(set) var objects: [String: Object] = [:]
    private(set) var items: [Component] = []
    private var now: Object?, nowID = ""

    init(_ data: Data) throws {
        super.init()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { throw KernelError(message: "the 3MF file is damaged") }
        for (id, o) in objects {
            let count = Int32(o.mesh.points.count)
            guard o.mesh.triangles.allSatisfy({ $0.min() >= 0 && $0.max() < count }), o.mesh.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else {
                throw KernelError(message: "the 3MF file is damaged: object \(id) has corners that aren't there")
            }
        }
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        func component() -> Component { Component(id: a["objectid"] ?? "", path: a["p:path"] ?? a.first { $0.key.hasSuffix(":path") }?.value, transform: Transform3MF(a["transform"])) }
        switch name {
        case "vertex": now?.mesh.points.append(SIMD3(Double(a["x"] ?? "") ?? .nan, Double(a["y"] ?? "") ?? .nan, Double(a["z"] ?? "") ?? .nan))
        case "triangle": now?.mesh.triangles.append(SIMD3(Int32(a["v1"] ?? "") ?? -1, Int32(a["v2"] ?? "") ?? -1, Int32(a["v3"] ?? "") ?? -1))
        case "model": unit = ["micron": 0.001, "millimeter": 1, "centimeter": 10, "inch": 25.4, "foot": 304.8, "meter": 1000][a["unit"] ?? ""] ?? 1
        case "object": nowID = a["id"] ?? ""; now = Object(name: a["name"] ?? "", type: a["type"] ?? "model")
        case "component": now?.components.append(component())
        case "item": items.append(component())
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "object", let o = now { objects[nowID] = o; now = nil }
    }
}

/// What Bambu Studio and OrcaSlicer keep beside it: the names, and which of an object's shapes are not part of the print.
final class SettingsXML: NSObject, XMLParserDelegate {
    private(set) var names: [String: String] = [:]
    private(set) var leftOut: [String: Set<String>] = [:]
    private var object: String?, inPart = false

    init(_ data: Data) {
        super.init()
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldResolveExternalEntities = false
        parser.parse()  // only the names are lost when it can't be read
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        switch name {
        case "object": object = a["id"]
        case "part":
            inPart = true
            if let object, let id = a["id"], let kind = a["subtype"], kind != "normal_part" { leftOut[object, default: []].insert(id) }
        case "metadata": if !inPart, let object, a["key"] == "name" { names[object] = a["value"] }
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "part" { inPart = false }
        if name == "object" { object = nil }
    }
}

/// A zip file's contents, stored or deflated.
struct ZipReader {
    private struct Entry { var method: Int, packed: Int, size: Int, at: Int }
    private let data: Data
    private var entries: [String: Entry] = [:]
    var names: [String] { entries.keys.sorted() }

    /// No model needs more than this; a file that claims to is broken, or made to fill the memory.
    static let largest = 1 << 30

    init(_ data: Data) throws {
        self.data = Data(data)  // counted from 0
        let bad = KernelError(message: "the file is damaged: it isn't a whole zip file")
        // The list of contents is at the end, behind a comment of up to 64 KB.
        guard self.data.count >= 22, let end = stride(from: self.data.count - 22, through: max(0, self.data.count - 22 - 65_535), by: -1).first(where: { int($0, 4) == 0x0605_4b50 }) else { throw bad }
        var at = int(end + 16, 4)
        for _ in 0..<int(end + 10, 2) {
            guard at + 46 <= self.data.count, int(at, 4) == 0x0201_4b50 else { throw bad }
            let name = int(at + 28, 2), extra = int(at + 30, 2), comment = int(at + 32, 2)
            guard at + 46 + name <= self.data.count else { throw bad }
            entries[String(decoding: self.data[(at + 46)..<(at + 46 + name)], as: UTF8.self)] = Entry(method: int(at + 10, 2), packed: int(at + 20, 4), size: int(at + 24, 4), at: int(at + 42, 4))
            at += 46 + name + extra + comment
        }
    }

    private func int(_ at: Int, _ bytes: Int) -> Int {
        guard at >= 0, at + bytes <= data.count else { return 0 }
        return (0..<bytes).reduce(0) { $0 | Int(data[at + $1]) << (8 * $1) }
    }

    func content(_ name: String) throws -> Data {
        guard let e = entries[name] else { throw KernelError(message: "\(name) is missing in the file") }
        // The name and extra field in front of the content can be longer than in the list.
        let start = e.at + 30 + int(e.at + 26, 2) + int(e.at + 28, 2)
        guard int(e.at, 4) == 0x0403_4b50, start + e.packed <= data.count, e.size <= Self.largest else { throw KernelError(message: "the file is damaged or too large") }
        let packed = data[start..<(start + e.packed)]
        if e.method == 0 { return Data(packed) }
        guard e.method == 8 else { throw KernelError(message: "the file is packed in a way Dimensions can't read") }
        guard e.size > 0 else { return Data() }
        var out = Data(count: e.size)
        let written = out.withUnsafeMutableBytes { to in
            packed.withUnsafeBytes { from in
                compression_decode_buffer(to.bindMemory(to: UInt8.self).baseAddress!, e.size, from.bindMemory(to: UInt8.self).baseAddress!, e.packed, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == e.size else { throw KernelError(message: "the file is damaged: \(name) can't be unpacked") }
        return out
    }
}

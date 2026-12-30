// Bambu Lab's filament colours, read from Bambu Studio's own colour list (system/BBL/filament/filaments_color_codes.json, the list
// it matches AMS spools against). Only read from the user's own Bambu Studio, never copied into this app: no Bambu Studio, no list.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum BambuStudioFilaments {
    /// One filament line ("PLA Basic", "PLA Matte") and its colours, in Bambu's order.
    public struct Line: Equatable, Sendable, Identifiable {
        public var name: String
        public var finish: Finish
        public var colors: [FilamentColor]
        public var id: String { name }
    }

    /// One colour of a line: Bambu's name for it, the colour, and Bambu's colour code.
    public struct FilamentColor: Equatable, Sendable, Identifiable {
        public var name: String
        public var color: BodyColor
        public var code: String
        public var id: String { code }
        public init(name: String, color: BodyColor, code: String) { self.name = name; self.color = color; self.code = code }
    }

    /// How a line's prints look, told by its name.
    public enum Finish: Equatable, Sendable {
        case basic, matte, silk, metal, translucent, wood
    }

    /// The lines in Bambu Studio's support folder; none when it isn't installed or the list can't be read.
    public static func read(from folder: URL = BambuStudioPrinter.defaultFolder) -> [Line] {
        let file = folder.appendingPathComponent("system/BBL/filament/filaments_color_codes.json")
        guard let data = try? Data(contentsOf: file) else { return [] }
        return parse(data)
    }

    /// The lines in the order Bambu lists them, each with its single colours (gradients and multicolour spools are left out: one
    /// body is one colour). An entry that can't be read is skipped.
    public static func parse(_ data: Data) -> [Line] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else { return [] }
        var lines: [Line] = []
        var index: [String: Int] = [:]
        for entry in entries {
            guard let type = entry["fila_type"] as? String, !type.isEmpty,
                  let hexes = entry["fila_color"] as? [String], hexes.count == 1,
                  let color = BodyColor(hex: String(hexes[0].prefix(7))),  // "#RRGGBBAA": the alpha is left off
                  let name = (entry["fila_color_name"] as? [String: String])?["en"], !name.isEmpty else { continue }
            let code = entry["fila_color_code"] as? String ?? "\(type) \(name)"
            let filament = FilamentColor(name: name, color: color, code: code)
            if let i = index[type] {
                lines[i].colors.append(filament)
            } else {
                index[type] = lines.count
                lines.append(Line(name: type, finish: Finish(lineName: type), colors: [filament]))
            }
        }
        return lines
    }

    /// Lines of one plastic, for a menu: "PLA" holds PLA Basic, PLA Matte, PLA-CF...
    public struct Family: Equatable, Sendable, Identifiable {
        public var name: String
        public var lines: [Line]
        public var id: String { name }
    }

    /// The lines grouped by plastic, families and lines both in Bambu's order. A plastic with a single line goes under "Other", last.
    public static func families(of lines: [Line]) -> [Family] {
        var families: [Family] = []
        for line in lines {
            let name = familyName(of: line.name)
            if let i = families.firstIndex(where: { $0.name == name }) {
                families[i].lines.append(line)
            } else {
                families.append(Family(name: name, lines: [line]))
            }
        }
        let single = families.filter { $0.lines.count == 1 }.flatMap(\.lines)
        families.removeAll { $0.lines.count == 1 }
        if !single.isEmpty { families.append(Family(name: "Other", lines: single)) }
        return families
    }

    /// The plastic a line's name starts with: "PETG HF" and "PETG-CF" are PETG. The nylons (PA6-GF, PAHT-CF) are all PA.
    private static func familyName(of line: String) -> String {
        let first = String(line.prefix { $0 != " " && $0 != "-" })
        return first.hasPrefix("PA") ? "PA" : first
    }
}

extension BambuStudioFilaments.Finish {
    /// The finish a line's name says: "PLA Matte" is matte, "PLA Silk+" silky, "PETG Translucent" see-through.
    public init(lineName: String) {
        let name = lineName.lowercased()
        if name.contains("matte") { self = .matte }
        else if name.contains("silk") { self = .silk }
        else if name.contains("metal") { self = .metal }
        else if name.contains("translucent") { self = .translucent }
        else if name.contains("wood") { self = .wood }
        else { self = .basic }
    }
}

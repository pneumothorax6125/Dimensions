// User parameters: named expressions, evaluated in dependency order.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct Parameter: Codable, Hashable, Identifiable, Sendable {
    public var id: String { name }
    public var name: String
    public var expression: String
    public var unit: UnitKind
    public var comment: String
    /// The value is a guess: the real thing is still to be measured. Said before the part is exported.
    public var toMeasure = false

    public init(_ name: String, _ expression: String, unit: UnitKind = .length, comment: String = "") {
        self.name = name; self.expression = expression; self.unit = unit; self.comment = comment
    }

    private enum CodingKeys: String, CodingKey { case name, expression, unit, comment, toMeasure }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        expression = try c.decode(String.self, forKey: .expression)
        unit = try c.decode(UnitKind.self, forKey: .unit)
        comment = try c.decode(String.self, forKey: .comment)
        toMeasure = try c.decodeIfPresent(Bool.self, forKey: .toMeasure) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(expression, forKey: .expression)
        try c.encode(unit, forKey: .unit)
        try c.encode(comment, forKey: .comment)
        if toMeasure { try c.encode(true, forKey: .toMeasure) }  // files without the mark stay as they were
    }
}

/// Result of evaluating a parameter table.
public struct ParameterValues: Sendable {
    public var values: [String: Quantity] = [:]
    public var errors: [String: String] = [:]

    public init() {}

    public func lookup(_ name: String) throws -> Quantity {
        if let q = values[name] { return q }
        if errors[name] != nil { throw ExpressionError("parameter '\(name)' has an error") }
        throw ExpressionError("unknown parameter '\(name)'")
    }

    /// Evaluates a field expression (e.g. an extrude distance) against these parameters.
    public func value(of text: String, kind: UnitKind) throws -> Double {
        try Expressions.value(of: text, kind: kind, lookup: lookup)
    }
}

public enum ParameterEvaluator {
    public static func isValidName(_ name: String) -> Bool {
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } && !Expressions.isReserved(name)
    }

    public static func evaluate(_ params: [Parameter]) -> ParameterValues {
        var out = ParameterValues()
        var byName: [String: Parameter] = [:]
        for p in params {
            if !isValidName(p.name) { out.errors[p.name] = "invalid name"; continue }
            if byName[p.name] != nil { out.errors[p.name] = "duplicate name"; continue }
            byName[p.name] = p
        }
        var visiting: Set<String> = []

        func eval(_ name: String) throws -> Quantity {
            if let q = out.values[name] { return q }
            if let e = out.errors[name] { throw ExpressionError("'\(name)': \(e)") }
            guard let p = byName[name] else { throw ExpressionError("unknown parameter '\(name)'") }
            if visiting.contains(name) { throw ExpressionError("circular reference through '\(name)'") }
            visiting.insert(name)
            defer { visiting.remove(name) }
            do {
                let v = try Expressions.value(of: p.expression, kind: p.unit, lookup: eval)
                let q = Quantity(v, length: p.unit == .length ? 1 : 0, angle: p.unit == .angle ? 1 : 0)
                out.values[name] = q
                return q
            } catch let e as ExpressionError {
                if out.errors[name] == nil { out.errors[name] = e.message }
                throw e
            }
        }
        for p in params where byName[p.name] == p { _ = try? eval(p.name) }
        return out
    }
}

extension CADDocument {
    /// Gives a parameter a new expression. An expression that is plainly an angle ("60 deg") or a length ("5 mm") makes the
    /// parameter one; any other keeps the parameter's unit. False if there is no such parameter. The one place this rule
    /// lives, for the parameter list and for the AI interface.
    @discardableResult
    public mutating func setParameterExpression(_ name: String, _ expression: String, values: ParameterValues) -> Bool {
        guard let i = parameters.firstIndex(where: { $0.name == name }) else { return false }
        parameters[i].expression = expression
        if let q = try? Expressions.evaluate(try Expressions.parse(expression), lookup: values.lookup),
           let kind: UnitKind = q.angle == 1 && q.length == 0 ? .angle : q.length == 1 && q.angle == 0 ? .length : nil {
            parameters[i].unit = kind
        }
        return true
    }
}

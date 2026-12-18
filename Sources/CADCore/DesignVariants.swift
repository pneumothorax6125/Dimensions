// Versions of one design: named sets of parameter values, such as "Pencil USB-C" and "Pencil Pro" for one dock, to switch between
// instead of retyping sizes. A version holds only the values the parameters are set to; the features are shared. A parameter written
// in terms of others ("PencilLength + 2 * Wall") is stored like any other, so switching keeps it a formula.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public struct DesignVariant: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    /// Each parameter's expression, by its name.
    public var values: [String: String]

    public init(name: String, values: [String: String]) {
        self.name = name; self.values = values
    }
}

extension CADDocument {
    /// The parameters as they are now.
    private var currentValues: [String: String] {
        Dictionary(parameters.map { ($0.name, $0.expression) }, uniquingKeysWith: { a, _ in a })
    }

    /// Keeps the parameters as they are now as a version (replacing one of the same name).
    public mutating func saveVariant(_ name: String) {
        let variant = DesignVariant(name: name, values: currentValues)
        if let i = variants.firstIndex(where: { $0.name == name }) { variants[i] = variant } else { variants.append(variant) }
    }

    /// Sets the parameters to a version's values (those the part still has). False when there is no version of that name.
    @discardableResult
    public mutating func applyVariant(_ name: String) -> Bool {
        guard let variant = variants.first(where: { $0.name == name }) else { return false }
        for i in parameters.indices {
            if let value = variant.values[parameters[i].name] { parameters[i].expression = value }
        }
        return true
    }

    public mutating func deleteVariant(_ name: String) {
        variants.removeAll { $0.name == name }
    }

    /// The version the parameters are set to now, if any.
    public var activeVariant: String? {
        let now = currentValues
        return variants.first { v in v.values.allSatisfy { now[$0.key] == nil || now[$0.key] == $0.value } }?.name
    }
}

// Dimensions shared SimplMaker's bundle id (com.simplmaker.SimplMaker) until it had its own, so its settings are still in
// SimplMaker's settings file. They are copied over once, the first time Dimensions starts with its own id.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum SettingsMigration {
    /// SimplMaker's settings domain, which Dimensions used before it had its own bundle id.
    static let oldDomain = "com.simplmaker.SimplMaker"
    /// Set once the copy has been made, so a later change in SimplMaker's settings is not copied again.
    static let doneKey = "settingsCopiedFromSimplMaker"

    /// Copies each setting in `old` that `defaults` does not have yet, the first time only. Returns how many it copied.
    @discardableResult
    static func run(into defaults: UserDefaults = .standard,
                    from old: [String: Any]? = UserDefaults.standard.persistentDomain(forName: oldDomain)) -> Int {
        guard !defaults.bool(forKey: doneKey) else { return 0 }
        defaults.set(true, forKey: doneKey)
        var copied = 0
        for (key, value) in old ?? [:] where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
            copied += 1
        }
        return copied
    }
}

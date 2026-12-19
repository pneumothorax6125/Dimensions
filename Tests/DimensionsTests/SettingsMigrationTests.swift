// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Dimensions

@Suite struct SettingsMigrationTests {
    /// An empty settings domain of its own, removed again by `done`.
    private func scratch() -> (UserDefaults, done: () -> Void) {
        let name = "dimensions-migration-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (defaults, { defaults.removePersistentDomain(forName: name) })
    }

    @Test func simplMakersSettingsAreCopiedTheFirstTime() {
        let (defaults, done) = scratch()
        defer { done() }
        let old: [String: Any] = ["accentSource": "system", "recentParts": ["/Users/x/Documents/Key holder.simplmaker"], "gridSize": 5.0]
        #expect(SettingsMigration.run(into: defaults, from: old) == 3)
        #expect(defaults.string(forKey: "accentSource") == "system")
        #expect(defaults.stringArray(forKey: "recentParts") == ["/Users/x/Documents/Key holder.simplmaker"])
        #expect(defaults.double(forKey: "gridSize") == 5)
    }

    @Test func aSettingDimensionsAlreadyHasIsKept() {
        let (defaults, done) = scratch()
        defer { done() }
        defaults.set("dimensions", forKey: "accentSource")
        #expect(SettingsMigration.run(into: defaults, from: ["accentSource": "system", "gridSize": 5.0]) == 1)
        #expect(defaults.string(forKey: "accentSource") == "dimensions")
    }

    @Test func theCopyIsMadeOnlyOnce() {
        let (defaults, done) = scratch()
        defer { done() }
        SettingsMigration.run(into: defaults, from: ["gridSize": 5.0])
        defaults.removeObject(forKey: "gridSize")
        #expect(SettingsMigration.run(into: defaults, from: ["gridSize": 5.0, "accentSource": "system"]) == 0)
        #expect(defaults.object(forKey: "gridSize") == nil && defaults.object(forKey: "accentSource") == nil)
    }

    @Test func noSimplMakerSettingsIsFine() {
        let (defaults, done) = scratch()
        defer { done() }
        #expect(SettingsMigration.run(into: defaults, from: nil) == 0)
        #expect(defaults.bool(forKey: SettingsMigration.doneKey))
    }
}

// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation
import Testing
@testable import Dimensions

/// The shortcut store and the updater are watched with Observation: a view redraws when what it read changes, so each change
/// they make must reach whoever read them.
@Suite @MainActor struct StoreObservationTests {
    private func store() -> ShortcutStore {
        ShortcutStore(defaults: UserDefaults(suiteName: "StoreObservationTests-\(UUID().uuidString)")!)
    }

    private func changes(_ read: () -> Void, after change: () -> Void) -> Bool {
        final class Flag: @unchecked Sendable { var set = false }
        let flag = Flag()
        withObservationTracking(read) { flag.set = true }
        change()
        return flag.set
    }

    @Test func changingAShortcutReachesTheMenusAndTooltips() throws {
        let s = store()
        let command = try #require(ShortcutCommand.all.first)
        #expect(changes({ _ = s.revision }, after: { s.assign(nil, to: command) }))
    }

    @Test func theResetButtonSeesThatAShortcutWasChanged() throws {
        let s = store()
        let command = try #require(ShortcutCommand.all.first)
        #expect(changes({ _ = s.hasCustomShortcuts }, after: { s.assign(nil, to: command) }))
        #expect(changes({ _ = s.hasCustomShortcuts }, after: { s.resetAll() }))
    }

    @Test func theUpdateCheckboxSeesItsOwnChange() {
        let updater = Updater.shared
        let before = updater.automaticallyChecksForUpdates
        #expect(changes({ _ = updater.automaticallyChecksForUpdates }, after: { updater.automaticallyChecksForUpdates = !before }))
        updater.automaticallyChecksForUpdates = before
    }
}

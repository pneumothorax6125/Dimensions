// Printer settings of a test's own, so that a test that changes the printer doesn't change it for those running beside it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
@testable import Dimensions

/// Runs a test with printer settings nobody else sees; they are thrown away afterwards.
@MainActor func withOwnPrinterSettings(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
    let name = "DimensionsTests.\(UUID().uuidString)"
    guard let store = UserDefaults(suiteName: name) else { throw CocoaError(.featureUnsupported) }
    defer { store.removePersistentDomain(forName: name) }
    try await Preferences.$printerStoreName.withValue(name) { try await body(store) }
}

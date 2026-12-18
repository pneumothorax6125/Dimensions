// Automatic updates through Sparkle. The feed and the signing key are named in Info.plist
// (SUFeedURL, SUPublicEDKey); scripts/release.sh builds and signs the archives the feed points to.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Combine
import Foundation
import Observation
import Sparkle

@MainActor @Observable
final class Updater {
    static let shared = Updater()

    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: AnyCancellable?
    /// Sparkle keeps the automatic-check setting, out of Observation's sight: this changes with it, so the checkbox redraws.
    private var settingRevision = 0

    /// False while a check is already running (the menu item is disabled then), and without a feed.
    private(set) var canCheckForUpdates = false

    /// Whether this build can update itself. `swift run` has no bundle, so no feed: Sparkle stays off.
    var isAvailable: Bool { controller != nil }

    private init() {
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else {
            controller = nil
            return
        }
        // Not started yet: AppDelegate starts it once the app has launched.
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
    }

    func start() {
        guard let controller else { return }
        controller.startUpdater()
        observation = controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }

    var automaticallyChecksForUpdates: Bool {
        get {
            _ = settingRevision
            return controller?.updater.automaticallyChecksForUpdates ?? false
        }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            settingRevision += 1
        }
    }
}

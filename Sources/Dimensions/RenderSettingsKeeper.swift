// The Render view's settings are one set for the whole app: every open part's window shows the same ones, and they are written down once
// they have stopped changing, not at every tick of a slider.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor final class RenderSettingsKeeper {
    static let shared = RenderSettingsKeeper()

    /// How long the settings have to be left alone before they are written.
    private let pause: Duration
    private let write: (RenderSettings) -> Void
    private var pending: RenderSettings?
    private var writing: Task<Void, Never>?
    private struct Part { weak var model: DocumentModel? }
    private var parts: [Part] = []
    private var passingOn = false

    init(pause: Duration = .milliseconds(400), write: @escaping (RenderSettings) -> Void = { $0.save() }) {
        self.pause = pause
        self.write = write
        #if os(macOS)
        let quitting = NSApplication.willTerminateNotification
        #else
        let quitting = UIApplication.didEnterBackgroundNotification
        #endif
        NotificationCenter.default.addObserver(forName: quitting, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeNow() }
        }
    }

    /// The settings as they are now, written or not.
    var current: RenderSettings { pending ?? RenderSettings.load() }

    /// An open part's window shows these settings from now on, and changes them for the others.
    func join(_ model: DocumentModel) {
        parts.removeAll { $0.model == nil || $0.model === model }
        parts.append(Part(model: model))
        guard model.renderSettings != current else { return }
        passingOn = true
        model.renderSettings = current
        passingOn = false
    }

    func changed(_ settings: RenderSettings, by model: DocumentModel) {
        guard !passingOn else { return }
        pending = settings
        writing?.cancel()
        writing = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            if !Task.isCancelled { self?.writeNow() }
        }
        guard parts.contains(where: { $0.model === model }) else { return }
        passingOn = true
        for part in parts { if let other = part.model, other !== model { other.renderSettings = settings } }
        passingOn = false
    }

    func writeNow() {
        writing?.cancel()
        writing = nil
        if let pending { write(pending) }
        pending = nil
    }
}

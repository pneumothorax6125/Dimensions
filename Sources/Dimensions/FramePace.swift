// The pace of what moves by itself (a turning view, the exploded view, a motion check): as often as the screen shows a new picture.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor enum FramePace {
    /// How long to wait between two steps on a screen that shows this many pictures a second: a little under one picture's time, so
    /// that none is missed. (The view draws at most once for each.)
    nonisolated static func wait(framesPerSecond: Int) -> Duration { .seconds(0.9 / Double(min(max(framesPerSecond, 30), 240))) }

    #if os(macOS)
    static func next(on screen: NSScreen? = nil) async {
        try? await Task.sleep(for: wait(framesPerSecond: (screen ?? .main)?.maximumFramesPerSecond ?? 60))
    }
    #else
    static func next() async { try? await Task.sleep(for: wait(framesPerSecond: UIScreen.main.maximumFramesPerSecond)) }
    #endif
}

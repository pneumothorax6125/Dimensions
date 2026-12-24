// The menus in the workspaces' tool rows (the printer, the piece counts) show their whole label.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI
import Testing
@testable import Dimensions

@Suite @MainActor struct RibbonMenuTests {
    /// macOS cut the label down to its first line of text, in blue: the printer's icon, its size and the arrow were gone.
    @Test func theMenuKeepsItsWholeLabel() {
        let label = HStack(spacing: 0) {
            Color.red.frame(width: 40, height: 30)
            VStack { Text("A"); Text("B") }
            Color.red.frame(width: 40, height: 30)
        }
        let menu = NSHostingView(rootView: Menu { Button("One") {} } label: { label }.ribbonMenuStyle().fixedSize())
        let whole = NSHostingView(rootView: label.fixedSize())
        #expect(menu.fittingSize.width >= whole.fittingSize.width, "\(menu.fittingSize), label \(whole.fittingSize)")
        #expect(menu.fittingSize.height >= whole.fittingSize.height, "\(menu.fittingSize), label \(whole.fittingSize)")
    }
}

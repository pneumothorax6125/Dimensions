// The menus in the workspaces' tool rows (the printer, the piece counts) show their whole label.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADCore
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

    /// "Bambu Lab A1 mini 0.4 nozzle" was cut off, and what was left ran up to the button's ends.
    @Test(arguments: ["Bambu Lab A1 mini 0.4 nozzle"] + PrinterPreset.catalog.map(\.title))
    func thePrintersNameIsNotCutOff(_ title: String) {
        let shown = PrinterMenuLabel.shortName(title)
        let name = NSHostingView(rootView: Text(shown).font(.system(size: 12, weight: .medium)).fixedSize()).fittingSize.width
        let label = NSHostingView(rootView: PrinterMenuLabel(title: title, size: "180 × 180 × 180 mm").fixedSize()).fittingSize.width
        let others: CGFloat = 16 + 8 + 2 * DS.Spacing.space3  // the icon, the arrow and the gaps beside the name
        #expect(label - name - others >= 20, "\(shown): \(label - name - others) pt left for both ends")
    }

    @Test func theMakersNameIsLeftOut() {
        #expect(PrinterMenuLabel.shortName("Bambu Lab A1 mini 0.4 nozzle") == "A1 mini 0.4 nozzle")
        #expect(PrinterMenuLabel.shortName("Prusa Core One") == "Core One")
        #expect(PrinterMenuLabel.shortName("Custom volume") == "Custom volume")
        #expect(PrinterMenuLabel.shortName("Bambu Lab") == "Bambu Lab", "nothing else to call it")
    }
}

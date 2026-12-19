// Closing the last part brings the Start page back, except when the Start page itself closed or the app is quitting.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import Dimensions

struct StartAfterLastCloseTests {
    @Test func closingTheLastPartBringsTheStartPageBack() {
        #expect(StartAfterLastClose.opensStart(closedWasStartPage: false, partsOpen: false, quitting: false))
    }

    @Test func closingAPartWhileOthersAreOpenDoesNot() {
        #expect(!StartAfterLastClose.opensStart(closedWasStartPage: false, partsOpen: true, quitting: false))
    }

    @Test func closingTheStartPageItselfLeavesNoWindow() {
        #expect(!StartAfterLastClose.opensStart(closedWasStartPage: true, partsOpen: false, quitting: false))
    }

    @Test func quittingDoesNotBringItBack() {
        #expect(!StartAfterLastClose.opensStart(closedWasStartPage: false, partsOpen: false, quitting: true))
    }
}

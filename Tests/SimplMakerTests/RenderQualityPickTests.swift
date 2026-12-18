// The Render toolbar's quality picker: Custom is a real choice.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Testing
@testable import SimplMaker

@MainActor struct RenderQualityPickTests {
    /// Clicking Custom marks Custom (and opens the options), even while the settings still match a preset; a preset clicked after
    /// marks that preset again.
    @Test func customStaysChosenUntilAPresetIsPicked() {
        let model = DocumentModel()
        let saved = model.renderSettings
        defer { model.renderSettings = saved }  // the settings are kept between launches
        model.chooseRenderQuality(.rayTraced)
        #expect(model.renderQualityShown == .rayTraced)
        model.chooseRenderQuality(nil)
        #expect(model.renderQualityShown == nil, "Custom is marked")
        #expect(model.showRenderOptions, "Custom opens the options, where the mix is made")
        model.chooseRenderQuality(.fast)
        #expect(model.renderQualityShown == .fast)
    }
}

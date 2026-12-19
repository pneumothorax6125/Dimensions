// The Strength workspace's tools: the tests on the part, holding and pushing, running them, and how the result is shown.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct StrengthToolbar: View {
    @Bindable var model: DocumentModel

    var body: some View {
        SectionRow(sections: sections)
            .workspaceRowHeight()
            .fixedSize()
    }

    var sections: [ToolSection] { [] }
}

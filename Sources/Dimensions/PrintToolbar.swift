// The Print workspace's tools: everything about getting the part printed, in one row.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct PrintToolbar: View {
    @Bindable var model: DocumentModel

    var body: some View {
        SectionRow(sections: sections)
            .workspaceRowHeight()
            .fixedSize()
    }

    var sections: [ToolSection] { [] }
}

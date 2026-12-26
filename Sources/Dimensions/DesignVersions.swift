// Versions of a design in the app: the Parameters panel's Versions menu saves the parameters as they are under a name, switches
// between saved versions, and deletes them. Each is one undo step; switching rebuilds the part like editing the parameters would.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI

extension DocumentModel {
    func saveVersion(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        mutate("Save Version \(trimmed)") { $0.saveVariant(trimmed) }
    }

    func useVersion(_ name: String) {
        mutate("Use \(name)") { $0.applyVariant(name) }
    }

    func deleteVersion(_ name: String) {
        mutate("Delete Version \(name)") { $0.deleteVariant(name) }
    }
}

/// The Parameters panel's Versions menu.
struct VersionsMenu: View {
    let model: DocumentModel
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        let variants = model.document.variants
        let active = model.document.activeVariant
        Menu {
            if variants.isEmpty {
                Text("No versions yet")
            }
            ForEach(variants) { v in
                // A toggle for its tick: a menu doesn't show a button's icon.
                Toggle(v.name, isOn: Binding(get: { v.name == active }, set: { _ in model.useVersion(v.name) }))
            }
            Divider()
            Button("Save Current Sizes as a Version…") {
                newName = active ?? ""
                naming = true
            }
            .disabled(model.document.parameters.isEmpty)
            if !variants.isEmpty {
                Menu("Delete Version") {
                    ForEach(variants) { v in Button(v.name, role: .destructive) { model.deleteVersion(v.name) } }
                }
            }
        } label: {
            Image(systemName: "square.stack.3d.up")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(active.map { "Version: \($0). Switch between saved sets of sizes" } ?? "Versions: save the sizes under a name and switch between them")
        .accessibilityLabel("Versions")
        .alert("Save Version", isPresented: $naming) {
            TextField("Name, such as Pencil Pro", text: $newName)
            Button("Save") { model.saveVersion(newName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keeps every parameter's value under this name. A version with the same name is replaced.")
        }
    }
}

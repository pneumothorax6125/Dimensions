// Customizable keyboard shortcuts: the stored form, conflicts, and the defaults.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import Dimensions

@MainActor
@Suite struct ShortcutTests {
    /// A store on its own defaults, so the user's real shortcuts stay out of it.
    private func makeStore() -> (ShortcutStore, UserDefaults) {
        let name = "ShortcutTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (ShortcutStore(defaults: defaults), defaults)
    }

    @Test func chordsSurviveTheStoredForm() {
        let chords = [KeyChord("e"), KeyChord("g", [.command, .option]), KeyChord("1", [.command, .shift]),
                      KeyChord("'", .command), KeyChord("+", [.command]), KeyChord("+"), KeyChord("s", [.command, .control, .option, .shift])]
        for chord in chords { #expect(KeyChord(stored: chord.stored) == chord, "\(chord.stored)") }
        #expect(KeyChord(stored: "") == nil)
        #expect(KeyChord(stored: "hyper+x") == nil)
        #expect(KeyChord(stored: "cmdx") == nil)
    }

    @Test func labelsReadLikeTheMenus() {
        #expect(KeyChord("e").label == "E")
        #expect(KeyChord("g", [.command, .option]).label == "⌥⌘G")
        #expect(KeyChord("s", [.command, .control]).label == "⌃⌘S")
        #expect(KeyChord("1", [.command, .shift]).label == "⇧⌘1")
    }

    @Test func everyCommandStartsWithADistinctShortcutPerScope() {
        for scope in [ShortcutCommand.Scope.app, .sketch] {
            let commands = ShortcutCommand.all.filter { $0.scope == scope }
            let chords = commands.compactMap(\.defaultChord)
            let unassigned = commands.filter { $0.defaultChord == nil }
            #expect(Set(unassigned) == Set(ShortcutCommand.unassignedByDefault.filter { $0.scope == scope }), "a command has no default")
            #expect(Set(chords).count == chords.count, "two commands share a default in \(scope)")
        }
        #expect(Set(ShortcutCommand.all.map(\.id)).count == ShortcutCommand.all.count, "ids are unique")
        #expect(ShortcutCommand.all.allSatisfy { c in c.defaultChord.map { Shortcuts.problem($0, for: c) == nil } ?? true }, "a default is not allowed")
    }

    /// ⌘1 to ⌘6 go down the workspace button's column: Design, Sketch, Test, Print, Render, Mold. Split, entered from Print,
    /// has none. The camera views have ⌥⌘1 to ⌥⌘4.
    @Test func commandNumbersSwitchWorkspacesInTheButtonsOrder() {
        let order: [ShortcutCommand] = [.workspace(.design), .newSketch, .workspace(.test), .workspace(.print),
                                        .workspace(.render), .workspace(.mold)]
        #expect(order.map { $0.defaultChord?.label } == ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘6"])
        #expect(ShortcutCommand.workspace(.split).defaultChord == nil)
        #expect(order.allSatisfy(ShortcutCommand.all.contains), "listed in Settings ▸ Shortcuts")
        #expect(StandardView.allCases.map { ShortcutCommand.view($0).defaultChord?.label } == ["⌥⌘1", "⌥⌘2", "⌥⌘3", "⌥⌘4", "⌥⌘5", "⌥⌘6", "⌥⌘7"])
        #expect(Set(StandardView.allCases.map(\.title)).isSuperset(of: ["Back", "Left", "Bottom"]))
    }

    /// Test was called Strength: a key given to it then still works.
    @Test func aKeyGivenToStrengthNowOpensTest() {
        let (_, defaults) = makeStore()
        defaults.set(["workspace.Strength": KeyChord("j", [.command, .option]).stored], forKey: Shortcuts.defaultsKey)
        #expect(Shortcuts.chord(.workspace(.test), defaults: defaults)?.label == "⌥⌘J")
    }

    @Test func menuCommandsWithoutAStandardKeyCanBeGivenOne() {
        let added: [ShortcutCommand] = [.export, .rename, .newSketch, .finishSketch, .showConstraints]
        #expect(added.allSatisfy(ShortcutCommand.all.contains), "listed in Settings ▸ Shortcuts")
        #expect(ShortcutCommand.export.defaultChord == KeyChord("e", [.command, .shift]))
        #expect(Set(ShortcutCommand.unassignedByDefault) == [.rename, .finishSketch, .showConstraints, .workspace(.split)])
        let (store, defaults) = makeStore()
        store.assign(KeyChord("k", [.command, .option]), to: .finishSketch)
        #expect(Shortcuts.chord(.finishSketch, defaults: defaults)?.label == "⌥⌘K")
        store.reset(.finishSketch)
        #expect(Shortcuts.chord(.finishSketch, defaults: defaults) == nil)
    }

    @Test func everyDesignToolAndSketchToolFamilyIsListed() {
        let tools = ShortcutCommand.all.compactMap { c -> DesignTool? in if case .tool(let t) = c { return t } else { return nil } }
        #expect(Set(tools) == Set(DesignTool.allCases) && tools.count == DesignTool.allCases.count)
        let sketch = ShortcutCommand.all.compactMap { c -> SketchTool? in if case .sketch(let t) = c { return t } else { return nil } }
        #expect(Set(sketch.flatMap(\.family)) == Set(SketchTool.allCases), "a sketch tool cannot be set")
    }

    @Test func changesAreStoredAsChangesOnly() {
        let (store, defaults) = makeStore()
        let fillet = ShortcutCommand.tool(.fillet)
        #expect(Shortcuts.chord(fillet, defaults: defaults) == KeyChord("f"))
        #expect(!Shortcuts.isCustomized(fillet, defaults: defaults))

        store.assign(KeyChord("f", .shift), to: fillet)
        #expect(Shortcuts.chord(fillet, defaults: defaults) == KeyChord("f", .shift))
        #expect(Shortcuts.isCustomized(fillet, defaults: defaults))

        store.assign(nil, to: fillet)  // removed
        #expect(Shortcuts.chord(fillet, defaults: defaults) == nil)

        store.assign(KeyChord("f"), to: fillet)  // back to the default: nothing to remember
        #expect(!Shortcuts.isCustomized(fillet, defaults: defaults))
        #expect(!store.hasCustomShortcuts)
    }

    @Test func takingAShortcutTakesItFromItsOwner() {
        let (store, defaults) = makeStore()
        let displaced = store.assign(KeyChord("e"), to: .tool(.fillet))  // E is Extrude's
        #expect(displaced == .tool(.extrude))
        #expect(Shortcuts.chord(.tool(.fillet), defaults: defaults) == KeyChord("e"))
        #expect(Shortcuts.chord(.tool(.extrude), defaults: defaults) == nil)

        // Putting Extrude's own E back takes it from Fillet in turn.
        store.reset(.tool(.extrude))
        #expect(Shortcuts.chord(.tool(.extrude), defaults: defaults) == KeyChord("e"))
        #expect(Shortcuts.chord(.tool(.fillet), defaults: defaults) == nil)

        store.resetAll()
        #expect(Shortcuts.chord(.tool(.fillet), defaults: defaults) == KeyChord("f"))
    }

    @Test func sketchKeysAreSeparateFromMenuShortcuts() {
        let (store, defaults) = makeStore()
        // The same letter is Extrude's in the menus and Extend's in a sketch; that is by design.
        #expect(Shortcuts.chord(.tool(.extrude), defaults: defaults) == Shortcuts.chord(.sketch(.extend), defaults: defaults))
        #expect(store.assign(KeyChord("e"), to: .sketch(.line)) == .sketch(.extend))
        #expect(Shortcuts.chord(.tool(.extrude), defaults: defaults) == KeyChord("e"), "the menu keeps its own")
    }

    @Test func someChordsAreRefused() {
        #expect(Shortcuts.problem(KeyChord("q", .command), for: .tool(.fillet)) != nil, "Quit")
        #expect(Shortcuts.problem(KeyChord("c", .command), for: .fitAll) != nil, "Copy")
        #expect(Shortcuts.problem(KeyChord("q", [.command, .option]), for: .fitAll) == nil)
        #expect(Shortcuts.problem(KeyChord("5"), for: .sketch(.line)) != nil, "digits type sizes while sketching")
        #expect(Shortcuts.problem(KeyChord("l", .command), for: .sketch(.line)) != nil, "sketch keys take no modifiers")
        #expect(Shortcuts.problem(KeyChord("5"), for: .tool(.fillet)) == nil)
    }

    /// Every toolbar button's tooltip ends with its key, also when its help was written without one (Extrude and Chamfer show
    /// the help of the way chosen; Sketch, Select and Finish carry their key apart), and never says it twice.
    @Test func everyToolTooltipShowsItsKey() {
        func tool(_ help: String, _ key: String?) -> GroupTool {
            GroupTool(id: "t", title: "T", icon: "box", help: help, shortcut: key) {}
        }
        #expect(tool("Extrude a profile", "E").tooltip == "Extrude a profile (E)")
        #expect(tool("Fillet (F): round edges", "F").tooltip == "Fillet (F): round edges")
        #expect(tool("Measure", nil).tooltip == "Measure")
    }

    @Test func tooltipsFollowTheShortcut() {
        // Uses the real defaults, which the tests never change.
        #expect(DesignTool.fillet.help.hasPrefix("Fillet (F): "))
        #expect(SketchTool.circle2Point.help.contains("C again for 3-point"))
    }

    @Test func aSketchFamilyIsListedOnceUnderItsFirstTool() {
        #expect(ShortcutCommand.sketch(.rectangle).title == "Rectangle")
        #expect(!ShortcutCommand.all.contains(.sketch(.centerRectangle)))
    }

    @Test func theSketchPanelOpensWithSpaceUntilChanged() {
        let (store, defaults) = makeStore()
        #expect(ShortcutCommand.sketchPanel.defaultChord == KeyChord(" "))
        #expect(Shortcuts.chord(.sketchPanel, defaults: defaults)?.label == "Space")
        #expect(KeyChord(stored: KeyChord(" ").stored) == KeyChord(" "))
        // Moving it to a tool's key takes the key from the tool, as for any other shortcut in the sketch.
        let displaced = store.assign(KeyChord("l"), to: .sketchPanel)
        #expect(displaced == .sketch(.line))
        #expect(Shortcuts.chord(.sketchPanel, defaults: defaults) == KeyChord("l"))
        // And Space is free for a tool once the panel has left it.
        #expect(store.assign(KeyChord(" "), to: .sketch(.line)) == nil)
        store.reset(.sketchPanel)
        #expect(Shortcuts.chord(.sketchPanel, defaults: defaults) == KeyChord(" "))
        #expect(Shortcuts.chord(.sketch(.line), defaults: defaults) == nil)
    }
}

// App settings (⌘,).
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI

struct SettingsView: View {
    @State private var navigation = Preferences.navigationConfig
    @AppStorage(Preferences.showGrid) private var showGrid = true
    @AppStorage(Preferences.showAxes) private var showAxes = true
    @AppStorage(Preferences.studioLook) private var studioLook = true
    @AppStorage(Preferences.showConstraints) private var showConstraints = true
    @AppStorage(Preferences.unitSystem) private var unitSystem = Preferences.UnitSystem.system
    @AppStorage(Preferences.gridSizeMetric) private var gridSizeMetric = 0.0
    @AppStorage(Preferences.gridSizeUS) private var gridSizeUS = 0.0
    @AppStorage(Preferences.sketchPaper) private var sketchPaper = Preferences.SketchPaper.blue
    @AppStorage(Preferences.antialiasing) private var antialiasing = 4
    @AppStorage(Preferences.accentSource) private var accentSource = Preferences.AccentSource.dimensions
    @AppStorage(Preferences.panelStyle) private var panelStyle = Preferences.defaultPanelStyle
    @AppStorage(Preferences.panelMaterial) private var panelMaterial = Preferences.defaultPanelMaterial
    @AppStorage(Preferences.sendUsageStatistics) private var sendUsageStatistics = true
    @AppStorage(Preferences.printer) private var printerID = Preferences.defaultPrinterID
    @AppStorage(Preferences.fitClearance) private var fitClearance = 0.2
    @AppStorage(Preferences.filamentFits) private var filamentFits = FilamentFits()
    @AppStorage(Preferences.boltTests) private var boltTests = BoltTestResults()
    @AppStorage(Preferences.filamentPricePerKg) private var filamentPrice = 0.0
    @AppStorage(Preferences.printerCustomX) private var printerX = 200.0
    @AppStorage(Preferences.printerCustomY) private var printerY = 200.0
    @AppStorage(Preferences.printerCustomZ) private var printerZ = 200.0
#if os(macOS)
    private var updater = Updater.shared
#endif
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General", navigation = "Navigation", viewport = "Viewport", printing = "Printing", shortcuts = "Shortcuts", ai = "AI"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .general: return "gearshape"
            case .navigation: return "hand.draw"
            case .viewport: return "cube"
            case .printing: return "printer"
            case .shortcuts: return "keyboard"
            case .ai: return "sparkles"
            }
        }
    }
    @State private var pane: Pane

    init(pane: Pane = .general) { _pane = State(initialValue: pane) }

    /// The category button with the keyboard focus (Full Keyboard Access), which gets an accent rim instead of the system ring.
    @FocusState private var focusedPane: Pane?
    @Environment(\.accent) private var accent

    private var panes: [Pane] {
#if os(macOS)
        Pane.allCases.filter { $0 != .ai || AIFeature.isAvailable }
#else
        Pane.allCases.filter { $0 != .ai }  // no updater or AI server on iPad
#endif
    }

    /// The categories, as a row of buttons in the app's accent colour (a TabView draws its selection grey).
    private var categoryBar: some View {
        HStack(spacing: DS.Spacing.space2) {
            ForEach(panes) { p in
                let selected = p == pane
                Button { pane = p } label: {
                    VStack(spacing: DS.Spacing.space1) {
                        Image(systemName: p.icon).font(.system(size: 17)).frame(height: 22)
                        Text(p.rawValue).font(.system(size: 11))
                    }
                    .frame(minWidth: 62)
                    .padding(.horizontal, DS.Spacing.space3)
                    .padding(.vertical, DS.Spacing.space2)
                    .foregroundStyle(selected ? accent : Color.primary)
                    .background(selected ? accent.opacity(0.16) : .clear,
                                in: RoundedRectangle(cornerRadius: DS.Radius.xl3, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: DS.Radius.xl3, style: .continuous)
                            .strokeBorder(accent, lineWidth: focusedPane == p ? 2 : 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focusedPane, equals: p)
                .focusEffectDisabled()  // the system ring is square-ish and grey; the accent rim above shows the focus instead
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, DS.Spacing.space4)
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        VStack(spacing: 0) {
            categoryBar
            Divider()
            switch pane {
            case .general: generalPane
            case .navigation: navigationPane
            case .viewport: viewportPane
            case .printing: printingPane
            case .shortcuts: ShortcutsPane()
#if os(macOS)
            case .ai: AISettingsPane()
#else
            case .ai: EmptyView()
#endif
            }
        }
#if os(macOS)
        .frame(width: 620)  // room for the mouse table in Navigation, whose columns are fixed
        .frame(minHeight: 360, idealHeight: 560, maxHeight: .infinity)  // the height can be dragged, the width is fixed
        .background(SettingsHeightMemory())
#endif
        .navigationTitle(pane.rawValue)
    }

    @ViewBuilder private var generalPane: some View {
        Form {
            // A second Text in a label is the row's subtitle in a grouped form.
            Picker(selection: $accentSource) {
                ForEach(Preferences.AccentSource.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Accent colour")
                Text("The highlight colour of tools and selections. While you sketch, the colour of the sketch paper you chose below is used instead (the system's colour for Soft blue and None).")
            }
            if Preferences.PanelStyle.choices.count > 1 {
                Picker("Panel style", selection: $panelStyle) {
                    ForEach(Preferences.PanelStyle.choices) { Text($0.title).tag($0) }
                }
            }
            // (A stored Liquid Glass is the blur on a system without it.)
            let materials = Preferences.PanelMaterial.choices(in: Preferences.PanelStyle.choices.contains(panelStyle) ? panelStyle : .blur)
            Picker(selection: Binding(get: { materials.contains(panelMaterial) ? panelMaterial : .regular }, set: { panelMaterial = $0 })) {
                ForEach(materials) { Text($0.title).tag($0) }
            } label: {
                Text("Panel material")
                Text("How frosted the toolbar and the panels are. Thin lets the most of what is behind them through, \(materials.last == .thick ? "thick" : "regular") the least.")
            }
            Picker(selection: $sketchPaper) {
                ForEach(Preferences.SketchPaper.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Sketch background")
                Text("While a sketch is open the background is tinted like drafting paper, so it's clear you're in sketch mode.")
            }
#if os(macOS)
            if updater.isAvailable {
                Toggle("Check for updates automatically", isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.automaticallyChecksForUpdates = $0 }))
            }
#endif
#if os(macOS)
            if Telemetry.isOfficialBuild {
                Toggle(isOn: $sendUsageStatistics) {
                    Text("Share anonymous usage statistics")
                    Text("Helps improve Dimensions: which version and macOS you use, and which features get used. Never your parts, file names or anything personal. Takes full effect the next time Dimensions starts.")
                }
            }
#endif
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var navigationPane: some View {
        Form {
            Section {
                Picker(selection: Binding(
                    get: { navigation.matchingPreset },
                    set: { navigation.apply($0) })) {
                    ForEach(NavigationPreset.choosable) { Text($0.title).tag($0) }
                    if navigation.matchingPreset == .custom { Text(NavigationPreset.custom.title).tag(NavigationPreset.custom) }
                } label: {
                    Text("Navigate like")
                    Text("Sets what the mouse buttons, the wheel and the trackpad's scrolling do, as in that app. Change any of them below. Your direction and speed choices stay.")
                }
            }
            Section("Mouse") {
                bindingsGrid(note: "The left button only navigates on empty space; on a face, an edge or a handle it selects or drags that. ⌃-click is a right-click on a Mac, and ⌘ with a button adds to the selection. Roll turns the picture like a sheet of paper, in a sketch only.") {
                    bindingsRow("Left button", $navigation.left, unavailable: [.control, .command])
                    bindingsRow("Right button", $navigation.right, unavailable: [.command])
                    bindingsRow("Middle button", $navigation.middle, unavailable: [.command])
                    bindingsRow("Wheel", $navigation.wheel)
                }
            }
            Section("Trackpad") {
                bindingsGrid(note: "Two fingers on the trackpad. Pinch zooms.") {
                    bindingsRow("Scroll", $navigation.trackpad)
                }
                Toggle("Rotate gesture spins the view", isOn: $navigation.rotateSpins)
            }
            Section("Mouse and trackpad") {
                Toggle("Invert orbit up and down", isOn: $navigation.invertOrbitVertical)
                Toggle("Invert orbit left and right", isOn: $navigation.invertOrbitHorizontal)
                Toggle("Invert pan up and down", isOn: $navigation.invertPanVertical)
                Toggle("Invert pan left and right", isOn: $navigation.invertPanHorizontal)
                Toggle("Invert zoom (wheel, scroll and drag)", isOn: $navigation.invertZoom)
                speedSlider("Orbit speed", value: $navigation.orbitSpeed)
                speedSlider("Zoom speed", value: $navigation.zoomSpeed)
            }
            Section {
                Button("Reset Navigation") { navigation = .dimensions() }
                    .disabled(navigation == .dimensions())
            }
        }
        .formStyle(.grouped)
        .onChange(of: navigation) { _, new in Preferences.navigationConfig = new }
    }

    private static let bindingLabelWidth: CGFloat = 100
    private static let bindingPickerWidth: CGFloat = 80

    private func speedSlider(_ title: String, value: Binding<Double>) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: NavigationConfig.speedRange)
                Text(String(format: "%.2g×", value.wrappedValue))
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
        }
    }

    /// Rows of what each input does with each modifier key held, under a header of the keys.
    private func bindingsGrid<Rows: View>(note: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow {
                    Color.clear.frame(width: Self.bindingLabelWidth, height: 1)
                    ForEach(NavModifier.allCases) { Text($0.symbol).font(.caption).foregroundStyle(.secondary).frame(width: Self.bindingPickerWidth) }
                }
                rows()
            }
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func bindingsRow(_ title: String, _ bindings: Binding<NavBindings>, unavailable: Set<NavModifier> = []) -> some View {
        GridRow {
            Text(title).frame(width: Self.bindingLabelWidth, alignment: .leading)  // the same in every grid, so the columns line up
            ForEach(NavModifier.allCases) { modifier in
                Picker(title, selection: bindings[modifier]) {
                    ForEach(NavAction.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(width: Self.bindingPickerWidth)
                .disabled(unavailable.contains(modifier))
                .accessibilityLabel("\(title), \(modifier.accessibilityName)")
            }
        }
    }

    @ViewBuilder private var viewportPane: some View {
        Form {
            Toggle("Show grid", isOn: $showGrid)
            Picker("Units", selection: $unitSystem) {
                ForEach(Preferences.UnitSystem.allCases) { Text($0.title).tag($0) }
            }
            if unitSystem.isUS {
                Picker(selection: $gridSizeUS) {
                    ForEach(Preferences.usGridSizes) { Text($0.title).tag($0.mm) }
                } label: { gridSquareLabel }
            } else {
                Picker(selection: $gridSizeMetric) {
                    ForEach(Preferences.metricGridSizes) { Text($0.title).tag($0.mm) }
                } label: { gridSquareLabel }
            }
            Picker(selection: $antialiasing) {
                ForEach(Preferences.antialiasingChoices, id: \.samples) { Text($0.title).tag($0.samples) }
            } label: {
                Text("Antialiasing")
                Text("Smooths the jagged edges of lines and bodies. Takes effect the next time Dimensions starts. Higher is smoother but uses more graphics memory; 4× is hardly noticeable on a Mac with Apple silicon.")
            }
            Toggle(isOn: $studioLook) {
                Text("Studio light")
                Text("Parts look like satin steel, with soft reflections and shadows. Turn it off for plain shading, or if a big part turns slowly.")
            }
            Toggle("Show axes", isOn: $showAxes)
            Toggle("Show sketch constraints", isOn: $showConstraints)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var gridSquareLabel: some View {
        Text("Grid square")
        Text("The size of one square of the sketch grid, which \"Snap to Grid\" snaps to. Automatic picks a round size that follows the zoom; a fixed size is thinned out only when zoomed far out.")
    }

    @ViewBuilder private var printingPane: some View {
        Form {
            Picker(selection: $printerID) {
                Text("Get from Bambu Studio").tag(Preferences.bambuStudioPrinterID)
                Divider()
                ForEach(Self.printerMakers, id: \.self) { maker in
                    Section(maker) {
                        ForEach(PrinterPreset.catalog.filter { $0.maker == maker }) { p in
                            Text("\(p.name) · \(p.sizeText)").tag(p.id)
                        }
                    }
                }
                Divider()
                Text("Custom size").tag(PrinterPreset.customID)
            } label: {
                Text("Printer")
                Text("The printer you print on. Check for Printing measures the parts against its build volume, exporting for printing lays the parts out on its bed, and new splits cut pieces that fit it.")
            }
            if printerID == Preferences.bambuStudioPrinterID {
                if let p = Preferences.bambuStudioPrinter {
                    Text("Bambu Studio is set to \(p.name), \(PrinterPreset("", "", "", p.volume.x, p.volume.y, p.volume.z).sizeText). Pick another printer there and Dimensions follows.")
                        .font(.caption)
                } else if Preferences.bambuFollow.state == .remembered {
                    let f = Preferences.bambuFollow
                    Text("Bambu Studio couldn't be read just now, so Dimensions keeps the printer it last said, \(f.name), \(PrinterPreset("", "", "", f.volume.x, f.volume.y, f.volume.z).sizeText).")
                        .font(.caption)
                } else {
                    Text("Bambu Studio isn't installed or hasn't picked a printer yet, so Dimensions uses \(PrinterPreset.preset(PrinterPreset.defaultID)!.sizeText) until it does.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            Picker(selection: $fitClearance) {
                ForEach(CADDocument.fitTestClearances, id: \.self) { Text(String(format: "%g mm", $0)).tag($0) }
            } label: {
                Text("Fit clearance")
                Text("The gap on each side that lets two printed parts slide together. Print File ▸ New Fit Test once and choose the hole the peg slides into snugly (one dot is 0.1 mm, five dots 0.4 mm). The assistant sizes lids, pegs and pockets with it.")
            }
            if !filamentFits.isEmpty {
                Section {
                    FilamentFitList()
                } header: {
                    Text("Fit clearance by filament")
                } footer: {
                    Text("Found with Print ▸ Test Piece. Parts in these filaments use their own number instead of the one above.")
                }
            }
            LabeledContent {
                VStack(alignment: .trailing) {
                    Text(boltTests.isEmpty ? "Standard" : "Tested: \(boltTests.sizes.joined(separator: ", "))")
                    if !boltTests.isEmpty {
                        Button("Use Standard Sizes") { boltTests = BoltTestResults() }
                            .help("Forget what the Bolt Fit Test found, for every size")
                    }
                }
            } label: {
                Text("Bolt holes")
                Text("How wide holes and nut pockets are made for bolts. Print File ▸ New Bolt Fit Test for a size you use, and click what fits under Print ▸ Bolt Fit. Sizes without a test are standard. What is already in a part stays as it is.")
            }
            LabeledContent {
                HStack(spacing: DS.Spacing.space2) {
                    NumberField(title: "Price", value: $filamentPrice, limit: { max(0, $0) })
                        .frame(width: 80)
                        .multilineTextAlignment(.trailing)
                        .labelsHidden()
                        .accessibilityLabel("Filament price per kilogram")
                    Text(Locale.current.currency?.identifier ?? "USD").foregroundStyle(.secondary)
                }
            } label: {
                Text("Filament price per kg")
                Text("Check for Printing shows what a part's filament costs. Leave it at 0 to show only the weight.")
            }
            if printerID == PrinterPreset.customID {
                LabeledContent("Build volume (mm)") {
                    HStack(spacing: DS.Spacing.space2) {
                        volumeField("Width", $printerX)
                        Text("×").foregroundStyle(.secondary)
                        volumeField("Depth", $printerY)
                        Text("×").foregroundStyle(.secondary)
                        volumeField("Height", $printerZ)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func volumeField(_ title: String, _ value: Binding<Double>) -> some View {
        // A size no printer has goes to the nearest one that is used, so the field never shows another size than the checks take.
        let range = Preferences.printerCustomRange
        return NumberField(title: title, value: value, digits: 1, limit: { min(max($0, range.lowerBound), range.upperBound) })
            .help(String(format: "%g to %g mm", range.lowerBound, range.upperBound))
            .frame(width: 64)
            .multilineTextAlignment(.trailing)
            .labelsHidden()
            .accessibilityLabel(title)
    }

    /// The makers in the printer list, in its order.
    private static let printerMakers: [String] = PrinterPreset.catalog.reduce(into: []) { if !$0.contains($1.maker) { $0.append($1.maker) } }
}

private extension NavModifier {
    /// The column's key as VoiceOver should say it ("Left button, Shift").
    var accessibilityName: String {
        switch self {
        case .plain: return "no modifier key"
        case .shift: return "Shift"
        case .control: return "Control"
        case .option: return "Option"
        case .command: return "Command"
        }
    }
}

private extension Binding where Value == NavBindings {
    subscript(modifier: NavModifier) -> Binding<NavAction> {
        Binding<NavAction>(get: { wrappedValue[modifier] }, set: { wrappedValue[modifier] = $0 })
    }
}


#if os(macOS)
/// Put in the Settings window's content: opens the window at the height the user last dragged it to, and keeps that up
/// to date. Done on the window itself because a content-sized window opens at the content's natural height, whatever
/// ideal height the view asks for.
private struct SettingsHeightMemory: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Tracker() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class Tracker: NSView {
        private var observed = false

        override func viewDidMoveToWindow() {
            guard let window, !observed else { return }
            observed = true
            let saved = UserDefaults.standard.double(forKey: Preferences.settingsHeight)
            if saved >= 360 {
                // After SwiftUI has sized the window to its content, or it would size it back.
                DispatchQueue.main.async { [weak window] in
                    guard let window else { return }
                    let visible = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? CGFloat(saved)
                    let height = min(CGFloat(saved), visible - (window.frame.height - window.contentLayoutRect.height))
                    var frame = window.frame
                    let delta = height - window.contentLayoutRect.height
                    frame.origin.y -= delta  // keep the top edge where it is
                    frame.size.height += delta
                    window.setFrame(frame, display: true)
                }
            }
            NotificationCenter.default.addObserver(self, selector: #selector(resized),
                                                   name: NSWindow.didEndLiveResizeNotification, object: window)
        }

        @objc private func resized() {
            guard let window else { return }
            UserDefaults.standard.set(Double(window.contentLayoutRect.height), forKey: Preferences.settingsHeight)
        }
    }
}
#endif

// The Render view's options panel (Mac). The settings themselves are in RenderSettings.swift, which the iPad app shares.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import SwiftUI
import simd

/// The Render view's options, at the top left of the view while it is on, in two tabs. Simple: the floor, the room, the light
/// and the shadows, everything an everyday render needs. Advanced: each of the settings a quality preset sets, one by one. The
/// quality preset, the turntable and the export are in the toolbar (`RenderToolbar`), with a button that shows and hides this
/// panel. A double-click on a control puts it back to its default and Reset puts back all of them. The X hides the panel (the
/// view stays on); leaving the Render workspace turns the view off.
struct RenderPanel: View {
    @Bindable var model: DocumentModel
    @Environment(\.accent) private var accent
    static let width: CGFloat = 324
    private let labelWidth: CGFloat = 90
    private let valueWidth: CGFloat = 56  // wide enough for "100 %" as some languages write it
    private let defaults = RenderSettings()
    @State private var tab: Tab

    /// Inside a sheet (a phone): as wide as the sheet, with no card of its own.
    var inSheet = false

    init(model: DocumentModel, tab: Tab = .simple, inSheet: Bool = false) {
        self.inSheet = inSheet
        _model = Bindable(model)
        _tab = State(initialValue: tab)
    }

    enum Tab: String, CaseIterable {
        case simple = "Simple", advanced = "Advanced"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Spacing.space6) {
                HStack {
                    Text("Render").font(.headline)
                    Spacer()
                    Button("Reset") { model.renderSettings = RenderSettings.fresh }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .disabled(model.renderSettings == RenderSettings.fresh)
                        .help("Put every render setting back to its default")
                    HeaderIconButton(systemImage: "xmark", help: "Close these options (the Render view stays on; View ▸ Render Options brings them back)") {
                        model.showRenderOptions = false
                    }
                }
                SegmentedRow(items: Tab.allCases.map { t in
                    SegmentedRow.Item(title: t.rawValue, selected: tab == t) { tab = t }
                })
            }
            .padding(.horizontal, DS.Spacing.space6)
            .padding(.top, DS.Spacing.space6)
            .padding(.bottom, DS.Spacing.space5)
            Divider()
            // Taller than the window: the tab scrolls.
            ViewThatFits(in: .vertical) {
                tabContent
                ScrollView { tabContent }.scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(width: inSheet ? nil : Self.width)
        .modifier(RenderPanelCard(inSheet: inSheet))
    }

    @ViewBuilder private var tabContent: some View {
        switch tab {
        case .simple: simpleTab
        case .advanced: advancedTab
        }
    }

    private var simpleTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Spacing.space6) {
                floorGroup
                Divider()
                lightingGroup
                Divider()
                shadowsGroup
                Divider()
                if model.renderSettings.rayTraced {
                    keyLightGroup
                    Divider()
                    switchRow("Denoise", isOn: $model.renderSettings.denoise,
                              help: "Clean the grain out of the picture while it is still being traced, so it looks finished in a second or two. Very fine detail can soften a little until more samples are in")
                    Divider()
                }
                switchRow("Show edges", isOn: $model.renderSettings.showEdges, help: "Draw the lines along the edges of the bodies")
                switchRow("Printed look", isOn: $model.renderSettings.printedLook,
                          help: "Show the bodies as FDM printed: Bambu Studio slices them with the presets picked in it, and the beads it lays are drawn, with their layer lines, top surface and seam")
                #if os(macOS)
                // While Bambu Studio slices, or when it cannot, the drawn print look stands in: say so, quietly.
                if model.renderSettings.printedLook, let status = model.printedModel.status.message {
                    Text(status)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                #endif
                switchRow("Load and heat meter", isOn: $model.renderSettings.showMeter,
                          help: "Show what each quality costs: GPU time per frame, frame rate, app CPU and memory, and macOS's thermal state")
                Text("The quality, turntable and export are in the toolbar. While rendering, the floor replaces the grid. Double-click any control to reset it.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DS.Spacing.space6)
        }
    }

    private var advancedTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Spacing.space6) {
                Text("Each setting a quality preset sets, by itself. Change one and the preset becomes Custom.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                physicalGroup
                Divider()
                occlusionGroup
                Divider()
                cameraGroup
                Divider()
                glassGroup
            }
            .padding(DS.Spacing.space6)
            Divider()
            VStack(alignment: .leading, spacing: DS.Spacing.space6) {
                sliderRow("Noise", value: $model.renderSettings.noise, range: 0...1, reset: defaults.noise, show: percent)
                    .help("A little grain over the backdrop, the floor and the bodies")
                Text("Double-click any control to reset it.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
            .padding(DS.Spacing.space6)
        }
    }

    // MARK: groups

    private var floorGroup: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            header("Floor", detail: model.renderSettings.floor.title)
            HStack(spacing: DS.Spacing.space2) {
                ForEach(RenderSettings.Floor.presets) { floor in
                    let c = floor.rgb
                    ColorSwatch(color: Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z)),
                                name: floor.title, current: model.renderSettings.floor == floor) {
                        model.renderSettings.floor = floor
                    }
                    .help(floor.title)
                }
            }
            row("Custom") {
                ColorPicker("Custom floor colour", selection: customFloor, supportsOpacity: false)
                    .labelsHidden()
                    .help("Pick any colour for the floor")
                Text(model.renderSettings.customFloor.hex).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                if model.renderSettings.floor != .custom {
                    Button("Use") { model.renderSettings.floor = .custom }
                        .help("Use the custom colour for the floor")
                }
            }
            sliderRow("Reflection", value: $model.renderSettings.reflection, range: 0...1, reset: defaults.reflection, show: percent)
            sliderRow("Blur", value: $model.renderSettings.reflectionBlur, range: 0...1, reset: defaults.reflectionBlur, show: percent)
                .disabled(model.renderSettings.reflection == 0)
                .opacity(model.renderSettings.reflection == 0 ? DS.opacityDisabled : 1)
        }
    }

    /// The colour well for the floor: picking a colour also switches the floor to it.
    private var customFloor: Binding<Color> {
        Binding(get: { let c = model.renderSettings.customFloor.components
                       return Color(.sRGB, red: c.red, green: c.green, blue: c.blue) },
                set: { new in
                    guard let c = BodyColor(new) else { return }
                    model.renderSettings.customFloor = c
                    model.renderSettings.floor = .custom
                })
    }

    private var lightingGroup: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            header("Lighting")
            PresetPicker(current: model.renderSettings.matchingPreset) { model.renderSettings.apply($0) }
            row("Room") {
                Picker("Room", selection: $model.renderSettings.environment) {
                    Section("Photographed") {
                        ForEach(RenderSettings.Environment.photographed) { Text($0.title).tag($0) }
                    }
                    Section("Drawn") {
                        ForEach(RenderSettings.Environment.drawn) { Text($0.title).tag($0) }
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .help("The room that shiny bodies reflect, and the colour of the light. A photographed room (a Poly Haven HDRI) lights the part itself with Physical light on")
            }
            if photographedRoom {
                sliderRow("Intensity", value: $model.renderSettings.environmentIntensity, range: 0.25...2,
                          reset: defaults.environmentIntensity, show: percent)
                    .help("How bright the photographed room is")
            }
            // With a photographed room the dial turns the room, so its brightest light (and the shadows) comes from there.
            let bearing = photographedRoom ? $model.renderSettings.keyBearing : $model.renderSettings.bearing
            row("Direction") {
                DirectionDial(bearing: bearing, reset: photographedRoom ? defaults.keyBearing : defaults.bearing)
                Text(photographedRoom ? "Drag to turn the room" : "Drag to rotate").foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                Text("\(Int(bearing.wrappedValue.rounded()) % 360)°").monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: valueWidth, alignment: .trailing)
            }
            .help(photographedRoom ? "Turns the photographed room: where its brightest light, and so the shadows, come from, seen from above"
                                   : "Which way the main light shines from, seen from above (0° is the far side of the part)")
            sliderRow("Brightness", value: $model.renderSettings.brightness, range: 0.2...1.5, reset: defaults.brightness, show: percent)
            sliderRow("Height", value: $model.renderSettings.height, range: 5...90, reset: defaults.height) { "\(Int($0.rounded()))°" }
                .disabled(photographedRoom)
                .opacity(photographedRoom ? DS.opacityDisabled : 1)
                .help(photographedRoom ? "A photographed room's light stands as high as it was photographed" : "How high the main light stands")
            sliderRow("Ambient", value: $model.renderSettings.ambient, range: 0...1, reset: defaults.ambient, show: percent)
        }
    }

    /// A photographed room lights the view (it needs physical light).
    private var photographedRoom: Bool { model.renderSettings.usesHDRI }

    private var shadowsGroup: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            HStack {
                header("Shadows")
                Spacer()
                Toggle("Shadows", isOn: $model.renderSettings.shadows)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .help("The bodies cast shadows on the floor and on each other")
            }
            sliderRow("Softness", value: $model.renderSettings.softness, range: 0...1, reset: defaults.softness, show: percent)
                .disabled(!model.renderSettings.shadows)
                .opacity(model.renderSettings.shadows ? 1 : DS.opacityDisabled)
        }
    }

    /// The Ray Traced quality's key light: a softbox where the room's brightest light is, traced with true soft shadows. A drawn
    /// room has its light drawn in it, so the key light needs a photographed one.
    private var keyLightGroup: some View {
        let on = model.renderSettings.keyLight && photographedRoom
        return VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            HStack {
                header("Key light")
                Spacer()
                Toggle("Key light", isOn: $model.renderSettings.keyLight)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .disabled(!photographedRoom)
                    .help(photographedRoom ? "A softbox where the room's brightest light is: a lit side, a shaded side and soft shadows, traced ray by ray"
                                           : "Needs a photographed room; a drawn room has its main light drawn in it")
            }
            Group {
                sliderRow("Strength", value: $model.renderSettings.keyLightStrength, range: 0...2, reset: defaults.keyLightStrength, show: percent)
                    .help("How strong the key light is, against the room's own brightest light (100%)")
                sliderRow("Softness", value: $model.renderSettings.keyLightSoftness, range: 0...1, reset: defaults.keyLightSoftness, show: percent)
                    .help("How big the softbox is: small gives crisp shadows, large very soft ones")
            }
            .disabled(!on)
            .opacity(on ? 1 : DS.opacityDisabled)
        }
    }

    private var physicalGroup: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            switchRow("Physical light", isOn: $model.renderSettings.physicalLight,
                      help: "Light worked out as light, shown through a filmic curve: highlights roll off instead of clipping, every body has a finish and reflects the room")
            Group {
                sliderRow("Exposure", value: $model.renderSettings.exposure, range: -2...2, reset: defaults.exposure) {
                    String(format: "%+.1f", $0)
                }
                sliderRow("Finish", value: $model.renderSettings.finish, range: 0...1, reset: defaults.finish) {
                    $0 < 0.34 ? "Matte" : $0 < 0.67 ? "Satin" : "Gloss"
                }
                .help("How glossy plain and wooden bodies are")
                sliderRow("Softbox", value: $model.renderSettings.softbox, range: 0...1, reset: defaults.softbox, show: percent)
                    .help(photographedRoom ? "A photographed room brings its own lights" : "A big soft light overhead, which also shows in shiny bodies")
                    .disabled(photographedRoom)
            }
            .disabled(!model.renderSettings.physicalLight)
            .opacity(model.renderSettings.physicalLight ? 1 : DS.opacityDisabled)
        }
    }

    private var occlusionGroup: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            header("Corners and contact")
            sliderRow("Occlusion", value: $model.renderSettings.occlusion, range: 0...1, reset: defaults.occlusion, show: percent)
                .help("Ambient occlusion: corners, gaps and the foot of the part get darker, as they do where light can hardly reach")
            sliderRow("Reach", value: $model.renderSettings.occlusionRadius, range: 0.1...1, reset: defaults.occlusionRadius, show: percent)
                .disabled(model.renderSettings.occlusion == 0)
                .opacity(model.renderSettings.occlusion == 0 ? DS.opacityDisabled : 1)
                .help("How far from a corner the darkening reaches")
            sliderRow("Contact", value: $model.renderSettings.contactShadows, range: 0...1, reset: defaults.contactShadows, show: percent)
                .help("Short, sharp shadows where bodies touch the floor and each other")
        }
    }

    private var cameraGroup: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            header("Camera")
            sliderRow("Glow", value: $model.renderSettings.bloom, range: 0...1, reset: defaults.bloom, show: percent)
                .help("A soft glow round what is brighter than the floor")
            sliderRow("Vignette", value: $model.renderSettings.vignette, range: 0...1, reset: defaults.vignette, show: percent)
                .help("Darker corners of the picture")
            sliderRow("Depth blur", value: $model.renderSettings.depthOfField, range: 0...1, reset: defaults.depthOfField, show: percent)
                .help("Depth of field: what is at the focus point stays sharp, what is nearer and farther blurs. Not part of any quality preset")
            row("Focus") {
                Button(model.pickingRenderFocus ? "Click on the model…" : "Select focus point") { model.togglePickingRenderFocus() }
                    .help(model.pickingRenderFocus ? "Click the spot that should be sharp (Esc cancels)" : "Then click on the part: that spot is sharp, the rest blurs by its distance from it")
                Spacer(minLength: 0)
                if model.renderFocusPoint != nil {
                    Button("Auto") { model.setRenderFocus(nil) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Focus on the middle of the part again")
                }
            }
        }
    }

    private var glassGroup: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            switchRow("Glass refraction", isOn: $model.renderSettings.refraction,
                      help: "Glass bends the floor and the room behind it, and thicker glass is darker. Needs physical light")
                .disabled(!model.renderSettings.physicalLight)
                .opacity(model.renderSettings.physicalLight ? 1 : DS.opacityDisabled)
        }
    }

    // MARK: pieces

    private func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    /// A group's name, quieter than the controls under it, and optionally what is chosen in it.
    private func header(_ title: String, detail: String? = nil) -> some View {
        HStack {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            if let detail {
                Spacer()
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    /// One row of the grid: the label column, then whatever the control needs.
    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: DS.Spacing.space4) {
            Text(title).frame(width: labelWidth, alignment: .leading)
            content()
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, reset: Double,
                           show: @escaping (Double) -> String) -> some View {
        row(title) {
            Slider(value: value, in: range).tint(accent)
                .accessibilityAction(named: "Reset") { value.wrappedValue = reset }
            Text(show(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: valueWidth, alignment: .trailing)
        }
        .contentShape(Rectangle())
        // A double-click puts it back; so does the menu, which says so.
        .simultaneousGesture(TapGesture(count: 2).onEnded { value.wrappedValue = reset })
        .contextMenu { Button("Reset to Default") { value.wrappedValue = reset } }
    }

    private func switchRow(_ title: String, isOn: Binding<Bool>, help: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
        .help(help)
    }
}

/// The light presets as a segmented control. The selected one is plain to see; "Custom" is where the settings are once
/// one of the lights has been adjusted, and is not something to click.
private struct PresetPicker: View {
    let current: RenderSettings.Preset?
    let choose: (RenderSettings.Preset) -> Void

    var body: some View {
        SegmentedRow(items: RenderSettings.Preset.allCases.map { preset in
            SegmentedRow.Item(title: preset.title, selected: current == preset) { choose(preset) }
        } + [SegmentedRow.Item(title: "Custom", selected: current == nil, action: nil)])
    }
}

/// An angle as a dial, for the light's direction: 0° at the top, clockwise, as seen from above. Drag it round.
struct DirectionDial: View {
    @Binding var bearing: Double
    let reset: Double
    @Environment(\.accent) private var accent
    @FocusState private var focused: Bool
    private let size: CGFloat = 34

    /// Turns the dial by `degrees`, clockwise for positive, keeping it in 0..<360.
    private func turn(_ degrees: Double) {
        let b = (bearing + degrees).truncatingRemainder(dividingBy: 360)
        bearing = b < 0 ? b + 360 : b
    }

    var body: some View {
        let radius = size / 2 - 7
        let a = bearing * .pi / 180
        let dot = CGPoint(x: size / 2 + radius * sin(a), y: size / 2 - radius * cos(a))
        ZStack {
            // With the keyboard on it, the rim turns to the accent (the system's square ring is off: the dial is round).
            Circle().strokeBorder(focused ? accent : Color.primary.opacity(0.3), lineWidth: focused ? 2 : 1)
            Path { p in
                p.move(to: CGPoint(x: size / 2, y: size / 2))
                p.addLine(to: dot)
            }
            .stroke(Color.primary.opacity(0.45), lineWidth: 1.5)
            Circle().fill(accent).frame(width: 7, height: 7).position(dot)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            let dx = g.location.x - size / 2, dy = g.location.y - size / 2
            guard hypot(dx, dy) > 2 else { return }
            let b = atan2(dx, -dy) * 180 / .pi
            bearing = b < 0 ? b + 360 : b
        })
        .simultaneousGesture(TapGesture(count: 2).onEnded { bearing = reset })
        .contextMenu { Button("Reset to Default") { bearing = reset } }
        // Tab to it, then ← → turn it 5° a step (→ clockwise).
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.rightArrow) { turn(5); return .handled }
        .onKeyPress(.leftArrow) { turn(-5); return .handled }
        .accessibilityLabel("Light direction")
        .accessibilityValue("\(Int(bearing.rounded())) degrees")
        // VoiceOver turns the dial 5° a step, clockwise for up.
        .accessibilityAdjustableAction { direction in
            turn(direction == .increment ? 5 : direction == .decrement ? -5 : 0)
        }
        .accessibilityAction(named: "Reset") { bearing = reset }
    }
}

/// The panel's card: rounded glass over the view, or nothing in a sheet (the sheet is the card).
private struct RenderPanelCard: ViewModifier {
    let inSheet: Bool

    func body(content: Content) -> some View {
        if inSheet {
            content
        } else {
            content
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.window, style: .continuous))  // what scrolls ends at the panel's edge
                .panelMaterial(in: .rect(cornerRadius: DS.Radius.window))
        }
    }
}

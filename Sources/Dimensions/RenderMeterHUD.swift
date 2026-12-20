// The Render view's load-and-heat meter as a small glass card: GPU time, frame rate, GPU busy, ray tracing, CPU, memory and heat.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// Drives the meter while it is shown: starts it, reads it four times a second, and stops it when it goes. The renderer pays
/// for nothing while it is hidden.
struct RenderMeterOverlay: View {
    let meter: RenderMeter
    let rayTraced: Bool

    var body: some View {
        RenderMeterHUD(readout: meter.readout, rayTraced: rayTraced)
            .task(id: rayTraced) {
                meter.start()
                while !Task.isCancelled {
                    meter.tick(rayTraced: rayTraced)
                    try? await Task.sleep(for: .seconds(RenderMetrics.publishInterval))
                }
            }
            .onDisappear { meter.stop() }
    }
}

/// The numbers, one to a row, in a card that stays out of the way: small, in the corner, and not a target for clicks.
struct RenderMeterHUD: View {
    let readout: RenderMeter.Readout
    let rayTraced: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            row("GPU", readout.gpuText + " / frame")
            row("Frames", readout.fpsText)
            row("GPU busy", readout.busyText + " est.")
            if rayTraced { row("Traced", readout.samplesText) }
            row("App CPU", readout.cpuText)
            row("Memory", readout.memoryText)
            GridRow {
                Text("Heat").foregroundStyle(.secondary)
                HStack(spacing: DS.Spacing.space3) {
                    Circle().fill(readout.heat.color).frame(width: 7, height: 7)
                    Text(readout.heat.title)
                }
            }
            if readout.lowPower { row("Low Power", "On") }
        }
        .font(.caption.monospacedDigit())
        .padding(.horizontal, DS.Spacing.space5)
        .padding(.vertical, DS.Spacing.space4)
        .background {
            // Reduce Transparency asks for solid surfaces: the card is then the window's own colour, not glass.
            if reduceTransparency {
                RoundedRectangle(cornerRadius: DS.Radius.xl2, style: .continuous).fill(.background)
            }
        }
        .modifier(MeterCardMaterial(solid: reduceTransparency))
        .help(Heat.help)
        // One element, read as text: without a role SwiftUI leaves its value out, and VoiceOver would say only "Render meter".
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits([.isStaticText, .updatesFrequently])
        .accessibilityLabel("Render meter")
        .accessibilityValue(readout.summary)
        .accessibilityHint(Heat.help)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value)
        }
    }
}

/// The card's glass, the panels' own material, left off when the card is drawn solid.
private struct MeterCardMaterial: ViewModifier {
    let solid: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if solid {
            content
        } else {
            content.panelMaterial(in: .rect(cornerRadius: DS.Radius.xl2))
        }
    }
}

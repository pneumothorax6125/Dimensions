// Print ▸ To Buy: the screws, nuts, inserts, magnets and bearings the part needs, and the assembly page: one sheet with the parts pulled
// apart, numbered, beside what to print and what to buy.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import AppKit
import CADCore
import CADKernel
import SwiftUI
import UniformTypeIdentifiers

extension DocumentModel {
    /// What has to be bought for the part.
    var hardware: [HardwareItem] { result?.hardware(of: document) ?? [] }

    /// The list as one message to paste.
    static func hardwareText(_ items: [HardwareItem], part: String) -> String {
        (["To buy for \(part):"] + items.map { "\($0.count) × \($0.name)" + ($0.note == nil ? "" : " (length to be chosen)") }).joined(separator: "\n")
    }

    /// The assembly page of what is shown, as a PDF; nil when the picture can't be made.
    func assemblyPage() async -> Data? {
        let pixels = (width: 1850, height: 1650)
        var options = SnapshotOptions()
        options.explode = 0.6
        options.only = meshes.map(\.id).filter { !isHidden($0) }  // as drawn, whatever the workspace shows
        guard let picture = try? await ViewportSnapshot.render(self, direction: .iso, width: pixels.width, height: pixels.height, axes: false, options: options),
              let source = CGImageSourceCreateWithData(picture.png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return AssemblyPage(title: partName, date: Date().formatted(date: .abbreviated, time: .omitted), picture: image,
                            parts: printBodies.map { body in
                                let line = filamentLine(of: body.id) ?? "PLA"
                                return .init(name: body.name, detail: line, at: picture.middles[body.id].map {
                                    SIMD2(Double($0.x) / Double(pixels.width), 1 - Double($0.y) / Double(pixels.height))
                                })
                            }, hardware: hardware).pdf()
    }

    /// Asks where to put the assembly page and writes it.
    func saveAssemblyPage() {
        guard !printBodies.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let data = await assemblyPage() else {
                alert = AlertInfo(title: "The assembly page could not be made", message: "The picture of the parts could not be drawn. Try again.")
                return
            }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            panel.nameFieldStringValue = "\(CADService.safeFileName(partName)) assembly.pdf"
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                lastExport = (documentRevision, [url])
            } catch { alert = .notSaved(url) }
        }
    }
}

/// One A4 sheet on its side, in millimetres from its lower left corner.
struct AssemblyPage {
    struct Part {
        var name: String
        var detail: String
        /// Where its middle is in the picture, 0 to 1 from the lower left.
        var at: SIMD2<Double>?
    }

    var title: String
    var date: String
    var picture: CGImage
    var parts: [Part]
    var hardware: [HardwareItem]

    static let size = DrawingPage.a4
    /// Rows of the list that fit on the sheet.
    static let mostRows = 28
    private static let frame = CGRect(x: 10, y: 14, width: 185, height: 165)

    /// The column at the right: headings and rows, cut short where the sheet ends.
    var rows: [(text: String, bold: Bool)] {
        var out: [(text: String, bold: Bool)] = [("To print", true)]
        out += parts.enumerated().map { ("\($0.offset + 1)   \($0.element.name), \($0.element.detail)", false) }
        if !hardware.isEmpty {
            out.append(("To buy", true))
            out += hardware.map { ("\($0.count) ×   \($0.name)" + ($0.note == nil ? "" : ", length to choose"), false) }
        }
        guard out.count > Self.mostRows else { return out }
        let more = out.count - Self.mostRows + 1
        out.removeLast(more)
        return out + [("and \(more) more", false)]
    }

    func pdf() -> Data? {
        let data = NSMutableData(), k = DrawingPage.pointsPerMM
        var media = CGRect(x: 0, y: 0, width: Self.size.x * k, height: Self.size.y * k)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let c = CGContext(consumer: consumer, mediaBox: &media, [kCGPDFContextTitle: "\(title) assembly", kCGPDFContextCreator: "Dimensions"] as CFDictionary) else { return nil }
        c.beginPDFPage(nil)
        c.scaleBy(x: k, y: k)
        draw(in: c)
        c.endPDFPage()
        c.closePDF()
        return data as Data
    }

    private func draw(in c: CGContext) {
        func text(_ s: String, _ x: Double, _ y: Double, _ size: Double, bold: Bool = false, width: Double? = nil, centred: Bool = false) {
            var line = DrawingPage.line(s, size, bold: bold)
            if let width, let short = CTLineCreateTruncatedLine(line, width, .end, DrawingPage.line("…", size, bold: bold)) { line = short }
            let shift = centred ? CTLineGetTypographicBounds(line, nil, nil, nil) / 2 : 0
            c.textPosition = CGPoint(x: x - shift, y: y)
            CTLineDraw(line, c)
        }
        text(title, 10, 194, 7, bold: true, width: 215)
        text(date, 262, 194, 3.5, width: 30)

        let frame = Self.frame
        c.interpolationQuality = .high
        c.draw(picture, in: frame)
        c.setLineWidth(0.25)
        for (i, part) in parts.enumerated() {
            guard let at = part.at else { continue }
            let p = CGPoint(x: frame.minX + at.x * frame.width, y: frame.minY + at.y * frame.height), r = 3.4
            let ring = CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            c.setStrokeColor(CGColor(gray: 0, alpha: 1))
            c.fillEllipse(in: ring)
            c.strokeEllipse(in: ring)
            text("\(i + 1)", p.x, p.y - 1.3, 3.8, bold: true, centred: true)
        }

        var y = 176.0
        for row in rows {
            if row.bold, y < 176 { y -= 3 }
            text(row.text, 201, y, row.bold ? 4.5 : 3.6, bold: row.bold, width: 88)
            y -= row.bold ? 6.8 : 5.6
        }
    }
}

struct HardwarePanel: View {
    let model: DocumentModel
    @State private var copied = false

    var body: some View {
        let items = model.hardware
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            Text("To Buy").font(.headline)
            if items.isEmpty {
                Text("This part needs no screws, nuts, inserts, magnets or bearings. The ones you place with Add Bolt or a ready-made hole are listed here.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.space4) {
                        ForEach(items) { item in
                            VStack(alignment: .leading, spacing: DS.Spacing.space1) {
                                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.space3) {
                                    Text("\(item.count) ×").monospacedDigit().foregroundStyle(.secondary)
                                    Text(item.name).textSelection(.enabled)
                                }
                                if let note = item.note { Text(note).font(.caption).foregroundStyle(.secondary) }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if !items.isEmpty {
                    Button(copied ? "Copied" : "Copy as Text") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(DocumentModel.hardwareText(items, part: model.partName), forType: .string)
                    }
                }
                Spacer()
                Button("Assembly Page…") { model.saveAssemblyPage() }
                    .disabled(model.printBodies.isEmpty)
                    .help("One sheet with the parts pulled apart and numbered, what to print and what to buy")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: items) { copied = false }
    }
}
#endif

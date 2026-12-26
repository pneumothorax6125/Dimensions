// The About panel: the standard macOS one, with credits naming what Dimensions is built on and
// carrying the license notices those components ask every copy of the app to include.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CADKernel

@MainActor
enum AboutPanel {
    static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        // The standard panel frames the credits with a border line; take it off.
        for window in NSApp.windows where window.isVisible {
            styleCredits(in: window.contentView)
        }
        NSApp.activate()
    }

    /// Border and side padding for the scroll view that holds our credits, so no other window is touched.
    private static func styleCredits(in view: NSView?) {
        guard let view else { return }
        if let scroll = view as? NSScrollView, let text = scroll.documentView as? NSTextView,
           text.string.hasPrefix("Acknowledgements") {
            scroll.borderType = .noBorder
            // Without the border the text runs to the panel edges; give it room at the sides.
            text.textContainerInset = NSSize(width: 20, height: 4)
        }
        for sub in view.subviews { styleCredits(in: sub) }
    }

    /// Something Dimensions includes, credited by name, with its license notice further down.
    private struct Component {
        var name: String
        var role: String
        var copyright: String
        var license: String
        var url: String?
        var notice: String
    }

    /// What the LGPL asks of an application that uses OCCT: tell the user the library is separate and replaceable,
    /// and where its source is. (Dimensions' own source is public too, which makes relinking straightforward.)
    private static let occtReplacement = """
        Dimensions uses Open CASCADE Technology as a separate library, libDimensionsOCCT.dylib, in the Frameworks \
        folder inside the Dimensions application package. It is built, unmodified, from the Open CASCADE \
        Technology \(occtVersion) source (https://github.com/Open-Cascade-SAS/OCCT, tag V\(occtVersion.replacingOccurrences(of: ".", with: "_"))). \
        You may replace it with your own build of a compatible version of that library; macOS then requires \
        the application to be signed again (codesign --force --deep --sign - Dimensions.app). The build settings \
        and replacement steps are at https://simplmaker.com/docs/reference/open-cascade/ , and Dimensions' own \
        source code is at https://github.com/pneumothorax6125/Dimensions .
        """

    /// The same for Netgen, which the stress test meshes with. Our build carries a small patch, kept in Dimensions' source.
    private static let netgenReplacement = """
        Dimensions uses the Netgen mesh generator as separate libraries, libnglib.dylib and libngcore.dylib, in the \
        Frameworks folder inside the Dimensions application package. They are built from Netgen 6.2.2608 \
        (https://github.com/NGSolve/netgen, tag v6.2.2608) with one modification: STL edges are kept per geometry, and a \
        function to free a geometry is added (scripts/netgen-patches/0001-stl-edges-per-geometry.patch in Dimensions' \
        source, built by scripts/build-netgen.sh). You may replace them with your own build of a compatible version; \
        macOS then requires the application to be signed again (codesign --force --deep --sign - Dimensions.app). \
        Dimensions' own source code is at https://github.com/pneumothorax6125/Dimensions .
        """

    private static let components = [
        Component(name: "Netgen 6.2.2608",
                  role: "The mesh generator the stress test fills a part with.",
                  copyright: "Copyright © Joachim Schöberl and the Netgen/NGSolve contributors.",
                  license: "GNU LGPL 2.1, linked as a replaceable library.",
                  url: "https://ngsolve.org",
                  notice: netgenReplacement + "\n\nThe GNU LGPL 2.1 follows at the end."),
        Component(name: "Open CASCADE Technology \(occtVersion)",
                  role: "The geometric modelling kernel.",
                  copyright: "Copyright © OPEN CASCADE SAS and contributors.",
                  license: "GNU LGPL 2.1 with the Open CASCADE exception.",
                  url: "https://dev.opencascade.org",
                  notice: occtReplacement + "\n\n" + LicenseTexts.occtException + "\n\nThe GNU LGPL 2.1 follows at the end."),
        Component(name: "DelaBella",
                  role: "Delaunay triangulation, part of OpenCASCADE's mesher.",
                  copyright: "Copyright © 2018 GUMIX – Marcin Sokalski.",
                  license: "MIT License.",
                  url: nil,
                  notice: LicenseTexts.delabella),
        Component(name: "flex",
                  role: "FlexLexer.h, used by OpenCASCADE's STEP reader.",
                  copyright: "Copyright © 1993 The Regents of the University of California.",
                  license: "BSD License.",
                  url: nil,
                  notice: LicenseTexts.flex),
        Component(name: "Sparkle",
                  role: "Software updates.",
                  copyright: "Copyright © 2006–2017 Andy Matuschak and contributors.",
                  license: "MIT License; bundled code under BSD and zlib-style licenses.",
                  url: "https://sparkle-project.org",
                  notice: LicenseTexts.sparkle),
        Component(name: "TelemetryDeck SDK",
                  role: "Anonymous usage statistics (can be turned off in Settings).",
                  copyright: "Copyright © 2020 Daniel Jilg.",
                  license: "MIT License.",
                  url: "https://telemetrydeck.com",
                  notice: LicenseTexts.telemetryDeck),
        Component(name: "Lucide",
                  role: "Line icons.",
                  copyright: "Copyright © Lucide Contributors; portions © Cole Bemis (Feather).",
                  license: "ISC License; Feather portions MIT License.",
                  url: "https://lucide.dev",
                  notice: LicenseTexts.lucide + "\n\n" + LicenseTexts.feather),
        Component(name: "Instrument Sans",
                  role: "The letters of Drawing With Sizes.",
                  copyright: "Copyright 2022 The Instrument Sans Project Authors.",
                  license: "SIL Open Font License 1.1.",
                  url: "https://github.com/Instrument/instrument-sans",
                  notice: DrawingFont.licence),
    ]

    /// Built the first time the panel opens: the license texts are long.
    private static let credits: NSAttributedString = {
        let text = NSMutableAttributedString()
        let small = NSFont.systemFontSize(for: .small)

        func paragraph(_ alignment: NSTextAlignment, spacing: CGFloat) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            style.paragraphSpacing = spacing
            return style
        }
        let centered = paragraph(.center, spacing: 2), left = paragraph(.natural, spacing: 2)
        let body = paragraph(.natural, spacing: 6)

        func add(_ string: String, font: NSFont = .systemFont(ofSize: small), color: NSColor = .labelColor,
                 style: NSParagraphStyle = centered, link: String? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
            if let link { attributes[.link] = URL(string: link) }
            text.append(NSAttributedString(string: string + "\n", attributes: attributes))
        }
        func heading(_ string: String, style: NSParagraphStyle = centered) {
            add("", style: style)
            add(string, font: .boldSystemFont(ofSize: small + 1), style: style)
        }

        // The copyright line is already under the credits, from Info.plist.
        add("Acknowledgements", font: .boldSystemFont(ofSize: small + 1))
        add("Dimensions is a fork of SimplMaker by Atle Mo. It is not affiliated with or endorsed by the SimplMaker project.",
            color: .secondaryLabelColor)
        add("github.com/atlemo/SimplMaker", link: "https://github.com/atlemo/SimplMaker")
        add("github.com/pneumothorax6125/Dimensions", link: "https://github.com/pneumothorax6125/Dimensions")
        add("Both are free software, released under the GNU General Public License, version 3 or later.",
            color: .secondaryLabelColor)
        add("Dimensions makes use of facilities provided by the Open CASCADE Technology software.",
            color: .secondaryLabelColor)
        for c in components {
            add("")
            add(c.name, font: .boldSystemFont(ofSize: small))
            for line in [c.role, c.copyright, c.license] { add(line, color: .secondaryLabelColor) }
            if let url = c.url { add(url.replacingOccurrences(of: "https://", with: ""), link: url) }
        }

        // The notices, then the long license last.
        let notices = components.map { ($0.name, $0.notice) }
            + [("GNU Lesser General Public License 2.1 (Open CASCADE Technology)", LicenseTexts.lgpl21)]
        for (name, notice) in notices {
            heading(name, style: left)
            add(reflowed(notice), font: .systemFont(ofSize: small - 1), color: .secondaryLabelColor, style: body)
        }
        return text
    }()

    /// Hard-wrapped license text as one line per paragraph, so it wraps to the narrow panel. A blank
    /// line ends a paragraph, and so does a line that starts a numbered item or a copyright notice.
    static func reflowed(_ text: String) -> String {
        var paragraphs: [String] = [], lines: [String] = []
        func endParagraph() {
            if !lines.isEmpty { paragraphs.append(lines.joined(separator: " ")) }
            lines = []
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("Copyright") || line.firstMatch(of: /^(\d+\.|\(?[a-z0-9]\))\s/) != nil {
                endParagraph()
            }
            if !line.isEmpty { lines.append(line) }
        }
        endParagraph()
        return paragraphs.joined(separator: "\n")
    }
}

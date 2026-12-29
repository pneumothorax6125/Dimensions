// Print ▸ Prints & Spools: what was printed, in what and how it went, and how much is left on each spool. Also what Print says about the
// part's filament, and whether a spool has enough left for it.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import Foundation
import SwiftUI

extension DocumentModel {
    /// What the shown bodies take: Bambu Studio's number once it has sliced them as they are now, else the app's estimate of the bodies alone.
    var printGrams: Double? { currentEstimate?.grams ?? filamentGrams() }

    /// The print as the log would note it now.
    func logEntry(spool: String?) -> PrintLogEntry? {
        guard let grams = printGrams else { return nil }
        let seconds = currentEstimate?.seconds
        var settings = [PrintCheckPanel.settingsText(infill: printProcess?.infill ?? FilamentEstimate.infill, walls: printProcess?.wallLoops ?? FilamentEstimate.walls, fromBambu: false)]
        if let layer = printProcess?.layerHeight { settings.append(String(format: "%g mm layers", layer)) }
        var e = PrintLogEntry(part: partName, printer: Preferences.printerTitle, filament: filamentLabel, grams: grams, seconds: seconds,
                              settings: settings.joined(separator: ", "), spool: spool)
        e.design = PrintedDesign(of: document)
        return e
    }

    /// Back to the sizes a print was made with, those the part still has.
    func bringBackSizes(of printed: PrintedDesign) {
        let changes = printed.changes(to: document).sizes, values = parameterValues
        guard !changes.isEmpty else { return }
        mutate("Sizes As Printed") { doc in for c in changes { doc.setParameterExpression(c.name, c.printed, values: values) } }
    }

    /// What the part can be given against what went wrong. Nil when it has that already.
    struct FaultFix { var title: String, help: String, act: @MainActor () -> Void }

    func fix(for fault: PrintLogEntry.Fault) -> FaultFix? {
        switch fault {
        case .lifted:
            document.printChoices.brim == .outside ? nil
                : FaultFix(title: "Add a Brim", help: "A flat rim round the first layer holds the corners down. You peel it off afterwards") { self.setPrintChoice("Brim") { $0.brim = .outside } }
        case .sagged:
            document.printChoices.supports == true ? nil
                : FaultFix(title: "Turn On Supports", help: "They hold up what hangs in the air while it prints. You break them off afterwards") { self.setPrintChoice("Supports") { $0.supports = true } }
        case .tight, .loose:
            FaultFix(title: "Show Where…", help: "Click the hole or the wall. The gap there is noted for the filament, and the size to change is offered") { self.startFaultPick(fault) }
        case .broke:
            FaultFix(title: "Show Where…", help: "Click the place. It is printed solid next time") { self.startFaultPick(fault) }
        }
    }

    /// What else helps, or what to do when the part has the fix already.
    static func hint(for fault: PrintLogEntry.Fault, fixed: Bool) -> String {
        switch fault {
        case .lifted: (fixed ? "It has a brim now. If that isn't enough, wash" : "Also wash") + " the plate with dish soap, or lay the part on a bigger side."
        case .sagged: fixed ? "Supports are on now. Another side down may need none." : "Another side down may need no supports."
        case .tight, .loose: "The gap found is used for everything you make in this filament from now on."
        case .broke: "Layers part more easily than they break: another side down can be stronger, too."
        }
    }

    /// The same for what goes to Bambu Studio now, to know it by its name when the printer is done with it. Over several plates each is a
    /// print of its own, and what one of them takes isn't known.
    func sentEntry(name: String) -> PrintLogEntry? {
        guard var e = logEntry(spool: nil) else { return nil }
        e.part = name
        var onePlate = printBodies.count == 1 && document.printPlan.count(of: printBodies[0].id) == 1
        if let estimate = currentEstimate { onePlate = estimate.plates == 1 }
        if !onePlate { e.grams = 0; e.seconds = nil }
        return e
    }

    /// Whether the spools have enough for this print. Nil when none is of its filament, or it takes several filaments.
    func spoolLine(_ log: PrintLog) -> (text: String, enough: Bool)? {
        // While it is being sliced nothing is said: the weight of the bodies alone could promise too much.
        guard estimateStatus != .working, let grams = printGrams, let spool = log.spools(of: filamentLabel, for: grams).first else { return nil }
        let left = PrintCheckPanel.gramsText(spool.grams)
        return spool.grams >= grams ? ("\(left) of \(spool.title)", true)
            : ("Not enough left: the fullest spool, \(spool.title), has \(left) and this takes \(PrintCheckPanel.gramsText(grams)).", false)
    }

    /// What to know about the filaments of the shown bodies; what the part is set to already is left out.
    var filamentAdvice: [(filament: String, advice: [FilamentAdvice])] {
        var lines: [String] = []
        for b in printBodies { let l = filamentLine(of: b.id) ?? "PLA"; if !lines.contains(l) { lines.append(l) } }
        return lines.map { line in
            (line, FilamentAdvice.about(line, ownFit: Preferences.filamentFitResults[line] != nil).map { a in
                var a = a
                switch a.remedy {
                case .walls(let n)?: if (printProcess?.wallLoops ?? 0) >= n { a.remedy = nil }
                case .brim?: if document.printChoices.brim == .outside { a.remedy = nil }
                case nil: break
                }
                return a
            })
        }.filter { !$0.1.isEmpty }
    }

    func follow(_ remedy: FilamentAdvice.Remedy) {
        switch remedy {
        case .walls(let n): setPrintChoice("Walls") { $0.walls = n }
        case .brim: setPrintChoice("Brim") { $0.brim = .outside }
        }
    }
}

/// Print's words about the filament.
struct FilamentAdviceRows: View {
    let model: DocumentModel

    var body: some View {
        let all = model.filamentAdvice
        ForEach(all, id: \.filament) { f in
            if all.count > 1 { Text(f.filament).fontWeight(.medium) }
            ForEach(f.advice, id: \.text) { a in
                HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.space4) {
                    Text(a.text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if let remedy = a.remedy {
                        Spacer(minLength: 0)
                        Button(remedy.title) { model.follow(remedy) }.controlSize(.small)
                    }
                }
            }
        }
    }
}

/// "On the spool", under the filament's weight. Nothing without a spool of it.
struct SpoolRow: View {
    let model: DocumentModel
    @AppStorage(Preferences.printLogKey) private var stored = ""

    var body: some View {
        if let line = model.spoolLine(PrintLog(text: stored) ?? PrintLog()) {
            if line.enough { LabeledContent("On the spool", value: line.text) } else { PanelMessage(line.text) }
        }
    }
}

extension PrintLogEntry.Fault {
    /// It is about how two things fit.
    var isFit: Bool { self == .tight || self == .loose }
    /// The fix has to know where it was.
    var needsPlace: Bool { isFit || self == .broke }
}

struct PrintLogPanel: View {
    let model: DocumentModel
    var close: () -> Void = {}
    @AppStorage(Preferences.printLogKey) private var stored = ""
    /// Nil: the one with enough left; "": none.
    @State private var chosenSpool: String?
    @State private var onlyThisPart = false
    @State private var adding = Spool(filament: "", grams: 1000)

    private var log: PrintLog { PrintLog(text: stored) ?? PrintLog() }
    private func change(_ body: (inout PrintLog) -> Void) {
        var l = log
        body(&l)
        stored = l.text
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.space6) {
                newPrint
                Divider()
                PrinterLinkRows(link: .shared)
                Divider()
                spools
                Divider()
                prints
            }
        }
        .frame(maxHeight: 520)
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: this print

    @ViewBuilder private var newPrint: some View {
        let grams = model.printGrams ?? 0, fitting = log.spools(of: model.filamentLabel, for: grams)
        let spool = chosenSpool ?? fitting.first?.id ?? ""
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            Text("Prints & Spools").font(.headline)
            if let entry = model.logEntry(spool: log.spools.contains { $0.id == spool } ? spool : nil) {
                Text(Self.words(entry)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !log.spools.isEmpty {
                    Picker("Spool", selection: Binding(get: { spool }, set: { chosenSpool = $0 })) {
                        Text("None").tag("")
                        ForEach(log.spools) { Text("\($0.title) (\(PrintCheckPanel.gramsText($0.grams)))").tag($0.id) }
                    }
                }
                Button("I Printed This") {
                    change { $0.add(entry) }
                    model.markPrint(.printedAll, of: model.printBodies.map(\.id))
                }
                .help("Add it to the log" + (entry.spool == nil ? "" : ", take what it used off the spool") + " and mark what is on the plate as printed")
            } else {
                Text("Show a body first: hidden ones aren't printed.").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: spools

    private var spools: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            Text("Spools").font(.subheadline.weight(.semibold))
            ForEach(log.spools) { s in
                HStack(spacing: DS.Spacing.space3) {
                    Text(s.title).lineLimit(1).help(s.title)
                    Spacer(minLength: 0)
                    if s.tag != nil { Image(systemName: "sensor.tag.radiowaves.forward").foregroundStyle(.secondary).help("The printer reads what is left on this spool, to about 1 %") }
                    grams(Binding(get: { s.grams }, set: { v in change { $0.change(spool: s.id) { $0.grams = v } } }))
                    remove("Forget this spool. The prints that came off it stay in the log") { change { $0.removeSpool(s.id) } }
                }
            }
            HStack(spacing: DS.Spacing.space3) {
                TextField("Filament", text: $adding.filament, prompt: Text(model.filamentLabel == "filament" ? "PLA Basic" : model.filamentLabel))
                TextField("Colour", text: $adding.name, prompt: Text("Colour"))
                grams($adding.grams)
                Button("Add") {
                    var s = adding
                    s.filament = s.filament.trimmingCharacters(in: .whitespaces)
                    if s.filament.isEmpty { s.filament = model.filamentLabel == "filament" ? "PLA Basic" : model.filamentLabel }
                    change { $0.add(s) }
                    adding = Spool(filament: "", grams: 1000)
                }
                .controlSize(.small)
            }
            .labelsHidden()
        }
    }

    private func grams(_ value: Binding<Double>) -> some View {
        HStack(spacing: DS.Spacing.space1) {
            NumberField(title: "Grams left", value: value, digits: 0, limit: { max(0, $0) })
                .labelsHidden().frame(width: 52).multilineTextAlignment(.trailing)
            Text("g").foregroundStyle(.secondary)
        }
    }

    private func remove(_ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "xmark") }
            .buttonStyle(.borderless).help(help).accessibilityLabel("Remove")
    }

    // MARK: the log

    @ViewBuilder private var prints: some View {
        let all = log.entries, shown = onlyThisPart ? all.filter { $0.part == model.partName } : all
        VStack(alignment: .leading, spacing: DS.Spacing.space5) {
            HStack {
                Text("Printed").font(.subheadline.weight(.semibold))
                Spacer()
                if !all.isEmpty { Toggle("Only this part", isOn: $onlyThisPart).controlSize(.small) }
            }
            if shown.isEmpty {
                Text(all.isEmpty ? "Nothing yet. After a print, click I Printed This and note how it went." : "This part has not been printed yet.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(shown.prefix(50)) { e in
                VStack(alignment: .leading, spacing: DS.Spacing.space2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(e.part).fontWeight(.medium).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(e.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
                        remove("Take it out of the log, and put what it used back on its spool") { change { $0.remove(e.id) } }
                    }
                    Text(Self.words(e)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Picker("How it went", selection: Binding(get: { e.outcome }, set: { v in change { $0.change(e.id) { $0.outcome = v } } })) {
                        Text("Not said").tag(PrintLogEntry.Outcome.waiting)
                        Text("Good").tag(PrintLogEntry.Outcome.good)
                        Text("Problem").tag(PrintLogEntry.Outcome.problem)
                    }
                    .pickerStyle(.segmented).controlSize(.small).labelsHidden()
                    if e.outcome == .problem { fault(e) }
                    if e.part == model.partName, let printed = e.design { design(printed) }
                    TextField("Note", text: Binding(get: { e.note }, set: { v in change { $0.change(e.id) { $0.note = v } } }),
                              prompt: Text(e.outcome == .problem ? "What went wrong?" : "A note for next time"))
                        .labelsHidden()
                }
            }
        }
    }

    /// What went wrong, and what the open part can be given against it.
    @ViewBuilder private func fault(_ e: PrintLogEntry) -> some View {
        Picker("What went wrong", selection: Binding(get: { e.fault }, set: { v in change { $0.change(e.id) { $0.fault = v } } })) {
            Text("What went wrong?").tag(PrintLogEntry.Fault?.none)
            ForEach(PrintLogEntry.Fault.allCases, id: \.self) { Text($0.title).tag(PrintLogEntry.Fault?.some($0)) }
        }
        .labelsHidden()
        if let fault = e.fault {
            if e.part == model.partName {
                let fix = model.fix(for: fault)
                HStack {
                    if let fix { Button(fix.title) { fix.act(); if fault.needsPlace { close() } }.help(fix.help) }
                    if !fault.isFit { Button("Compare Sides") { close(); model.showSideCompare = true } }
                }
                .controlSize(.small)
                Text(DocumentModel.hint(for: fault, fixed: fix == nil)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Open \(e.part) to see what helps.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Which state of the part it was.
    @ViewBuilder private func design(_ printed: PrintedDesign) -> some View {
        let changed = printed.words(against: model.document)
        HStack(alignment: .firstTextBaseline) {
            Text((printed.version.map { "Printed as \($0). " } ?? "") + (changed ?? "The part is still as it was printed."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !printed.changes(to: model.document).sizes.isEmpty {
                Spacer(minLength: 0)
                Button("Bring Back") { model.bringBackSizes(of: printed) }.controlSize(.small)
                    .help("Set the sizes to what they were when this was printed. You can undo it")
            }
        }
    }

    /// "42 g of PETG, 2 h 5 min, 15 % infill and 2 walls, on a Bambu Lab P2S".
    static func words(_ e: PrintLogEntry) -> String {
        // The printer tells of a print, not of its weight: that is only known for what this app sent.
        let what = e.grams > 0 ? "\(PrintCheckPanel.gramsText(e.grams)) of \(e.filament.isEmpty ? "filament" : e.filament)" : e.filament
        return [what, e.seconds.map(PrintEstimate.timeText), e.settings, "on \(e.printer)"]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Connecting the printer, and what it is doing.
struct PrinterLinkRows: View {
    let link: PrinterLink
    @State private var address = ""
    @State private var code = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.space4) {
            if link.isSetUp || link.status != .off {
                HStack(alignment: .firstTextBaseline) {
                    Text("Printer").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Disconnect") { link.disconnect() }.controlSize(.small)
                        .help("Stop listening to the printer and forget its access code. The prints and spools stay")
                }
                Text(link.words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                FoldedRows("Fill This In from the Printer") {
                    VStack(alignment: .leading, spacing: DS.Spacing.space3) {
                        Text("For a Bambu Lab printer on this network. Its address and access code are on the printer's screen, in the network settings. "
                            + "Dimensions only reads: it notes each print and what is left on Bambu spools in the AMS, while it is open.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        TextField("Address", text: $address, prompt: Text("Address, such as 192.168.1.20"))
                        SecureField("Access code", text: $code, prompt: Text("Access code"))
                        Button("Connect") {
                            link.setUp(address: address, code: code)
                            code = ""
                        }
                        .disabled(address.isEmpty || code.isEmpty)
                    }
                    .labelsHidden()
                    .padding(.top, DS.Spacing.space2)
                }
            }
        }
    }
}
#endif

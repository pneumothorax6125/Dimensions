// Listens to the user's Bambu Lab printer on the home network, so that Prints & Spools fills itself in. It only reads: the one thing it ever
// sends is the request for a full report. The access code is kept in the Keychain.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
#if os(macOS)
import CADCore
import CryptoKit
import Foundation
import Network
import Security

@MainActor @Observable final class PrinterLink {
    static let shared = PrinterLink()

    enum Status: Equatable { case off, connecting, on, failed(String) }

    private(set) var status = Status.off
    private(set) var watch = PrinterWatch()

    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var reader = MQTT.Reader()
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// Counts the connections, so that a word from an old one is not taken for the new one's.
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var serial = ""
    /// Tests talk to a stand-in without a certificate.
    @ObservationIgnored private let standIn: (port: NWEndpoint.Port, serial: String)?

    @ObservationIgnored var readLog: () -> PrintLog = { Preferences.printLog }
    @ObservationIgnored var writeLog: (PrintLog) -> Void = { Preferences.printLog = $0 }

    init(standIn: (port: NWEndpoint.Port, serial: String)? = nil) { self.standIn = standIn }

    // MARK: on and off

    var isSetUp: Bool { Preferences.printerAddress != nil }

    /// At the app's start, and when it is set up.
    func startIfSetUp() {
        guard let address = Preferences.printerAddress else { return }
        guard let code = PrinterCode.read() else { status = .failed("The access code is gone. Disconnect, then connect again."); return }
        open(address, code: code)
    }

    /// Nil when it was kept, else what went wrong.
    func setUp(address: String, code: String) {
        let address = address.trimmingCharacters(in: .whitespaces), code = code.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty, !code.isEmpty else { return }
        guard PrinterCode.write(code) else { status = .failed("The access code couldn't be saved in the Keychain."); return }
        Preferences.printerAddress = address
        Preferences.printerCertificate = nil
        watch = PrinterWatch()
        open(address, code: code)
    }

    /// Forgets the printer. The log and the spools stay.
    func disconnect() {
        close()
        PrinterCode.write(nil)
        Preferences.printerAddress = nil
        Preferences.printerCertificate = nil
        watch = PrinterWatch()
        status = .off
    }

    func close() {
        round += 1
        timer?.cancel()
        connection?.cancel()
        connection = nil
        watch.lost()
    }

    // MARK: the connection

    func open(_ address: String, code: String) {
        close()
        let mine = round
        reader = MQTT.Reader()
        serial = standIn?.serial ?? ""
        status = .connecting
        let parameters: NWParameters
        if standIn != nil { parameters = .tcp } else {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { [weak self] _, trust, done in
                let chain = SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate]
                let leaf = chain?.first
                var name: CFString?
                if let leaf { SecCertificateCopyCommonName(leaf, &name) }
                let print = leaf.map { SHA256.hash(data: SecCertificateCopyData($0) as Data).map { String(format: "%02x", $0) }.joined() }
                let serial = name as String?
                MainActor.assumeIsolated { done(self?.accept(serial: serial, fingerprint: print) ?? false) }
            }, .main)
            parameters = NWParameters(tls: tls)
        }
        let c = NWConnection(host: NWEndpoint.Host(address), port: standIn?.port ?? 8883, using: parameters)
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, self.round == mine else { return }
                switch state {
                case .ready:
                    c.send(content: MQTT.connect(client: "dimensions-\(UUID().uuidString.prefix(8))", user: "bblp", password: code, keepAlive: 60), completion: .idempotent)
                    self.receive(c, mine)
                case .failed, .waiting: self.dropped(Self.unreachable)
                default: break
                }
            }
        }
        c.start(queue: .main)
        // One that takes the connection and then says nothing is not a printer.
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, self.round == mine, self.status == .connecting else { return }
            self.dropped(Self.unreachable)
        }
    }

    static let unreachable = "The printer doesn't answer. Check that it is on, on the same network, and that the address is right."

    /// The certificate carries the printer's serial number, which its reports go by. The first one is remembered; from then on only that
    /// printer gets the access code.
    private func accept(serial: String?, fingerprint: String?) -> Bool {
        guard let serial, let fingerprint, (8...32).contains(serial.count), serial.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        if let known = Preferences.printerCertificate, known != fingerprint {
            close()
            status = .failed("Something else answers at this address than before. If the printer is new or was reset, disconnect and connect again.")
            return false
        }
        Preferences.printerCertificate = fingerprint
        self.serial = serial
        return true
    }

    private func receive(_ c: NWConnection, _ mine: Int) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, over, error in
            MainActor.assumeIsolated {
                guard let self, self.round == mine else { return }
                do { for m in try self.reader.take(data ?? Data()) { self.take(m, c, mine) } } catch { return self.dropped(Self.unreachable) }
                guard self.round == mine else { return }
                if over || error != nil { self.dropped(Self.unreachable) } else { self.receive(c, mine) }
            }
        }
    }

    private func take(_ message: MQTT.Message, _ c: NWConnection, _ mine: Int) {
        guard round == mine else { return }
        switch message {
        case .signedIn(0):
            status = .on
            c.send(content: MQTT.subscribe("device/\(serial)/report"), completion: .idempotent)
            c.send(content: MQTT.publish("device/\(serial)/request", Data(#"{"pushing":{"sequence_id":"0","command":"pushall","version":1,"push_target":1}}"#.utf8)), completion: .idempotent)
            timer?.cancel()
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled, self?.round == mine else { return }
                    c.send(content: MQTT.ping, completion: .idempotent)
                }
            }
        case .signedIn:
            close()  // no use trying again with the same code
            status = .failed("The printer refused the access code. Disconnect, and enter the one on its screen.")
        case .published(_, let body): take(report: body)
        case .other: break
        }
    }

    /// Tries again in a minute: printers are switched off all the time.
    private func dropped(_ why: String) {
        close()
        status = .failed(why)
        let mine = round
        guard standIn == nil else { return }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, let self, self.round == mine else { return }
            self.startIfSetUp()
        }
    }

    // MARK: what it says

    func take(report data: Data, now: Date = Date()) {
        var w = watch
        let finished = w.take(data, now: now)
        if w != watch { watch = w }
        var log = readLog()
        var changed = log.sync(w.report.trays.sorted { $0.key < $1.key }.map(\.value)) { filament, hex in
            AppearancePanel.filamentLines.first { $0.name == filament }?.colors.first { $0.color.hex.uppercased() == hex }?.name ?? hex
        }
        if let finished { changed = log.note(finished, printer: Preferences.printerTitle) || changed }
        if changed { writeLog(log) }
    }

    /// The printer in a line, for the panel.
    var words: String {
        switch status {
        case .off: return ""
        case .connecting: return "Connecting…"
        case .failed(let why): return why
        case .on:
            let r = watch.report
            guard let state = r.state else { return "Connected." }
            guard state.printing else { return "Connected. Nothing is printing." }
            let left = r.minutesLeft.map { $0 > 0 ? ", \(PrintEstimate.timeText(Double($0) * 60)) left" : "" } ?? ""
            return "\(state == .paused ? "Paused" : "Printing") \(r.job.isEmpty ? "something" : r.job): \(r.percent) %\(left)."
        }
    }
}

/// The printer's access code, in the Keychain.
enum PrinterCode {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Dimensions printer access code", kSecAttrAccount as String: "bblp"]
    }

    static func read() -> String? {
        var found: CFTypeRef?
        let q = query.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(q as CFDictionary, &found) == errSecSuccess, let d = found as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    /// Nil takes it out.
    @discardableResult static func write(_ code: String?) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard let code else { return true }
        return SecItemAdd(query.merging([kSecValueData as String: Data(code.utf8)]) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}
#endif

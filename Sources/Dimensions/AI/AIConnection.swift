// Starts and stops the AI interface: the MCP server on a loopback port, the secret that guards it, and the file
// that tells a relay where it is. Off until the user turns it on in Settings ▸ AI.
// What it serves is CADService's: this class decides only whether there is a server.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation
import os

@MainActor
@Observable
final class AIConnection {
    enum Status: Equatable {
        case off
        case running(port: UInt16)
        case failed(String)
    }

    static let shared = AIConnection()
    static let enabledKey = "aiEnabled"
    static let portKey = "aiPort"
    /// Where it listens unless that is taken: a fixed number, so a connection a user set up survives restarts.
    static let defaultPort: UInt16 = 47821

    private(set) var status = Status.off
    private(set) var token: String
    /// The assistants that have connected since the app started, most recent first.
    private(set) var clients: [AIClientActivity] = []

    /// What the server reads for each request, from any thread.
    private let secrets: OSAllocatedUnfairLock<(token: String, port: UInt16)>
    private let defaults: UserDefaults
    private let file: MCPConnectionFile
    private let service: CADService
    /// What the assistants did, for Settings ▸ AI.
    let log: AIActivityLog
    private let version: String
    /// Whether this build has the AI mode at all (see AIFeature). Without it nothing here ever starts.
    let isAvailable: Bool
    @ObservationIgnored private var http: MCPHTTPServer?

    init(defaults: UserDefaults = .standard, file: MCPConnectionFile = .standard, service: CADService = CADService(),
         version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
         available: Bool = AIFeature.isAvailable, log: AIActivityLog = AIActivityLog()) {
        self.defaults = defaults; self.file = file; self.service = service; self.version = version; self.log = log
        isAvailable = available
        isEnabled = available && defaults.bool(forKey: Self.enabledKey)
        let initial = file.read()?.token ?? MCPConnectionFile.makeToken()
        token = initial
        secrets = OSAllocatedUnfairLock(initialState: (token: initial, port: 0))
    }

    /// Whether the user turned it on (kept in the preferences; Settings ▸ AI).
    private(set) var isEnabled: Bool

    /// The port the server has, when it is running.
    var port: UInt16? { if case .running(let p) = status { return p } else { return nil } }

    /// The address a client connects to.
    var endpoint: String? { port.map { "http://127.0.0.1:\($0)/mcp" } }

    // MARK: switching

    func setEnabled(_ on: Bool) {
        guard isAvailable else { return }
        defaults.set(on, forKey: Self.enabledKey)
        isEnabled = on
        Task { await refresh() }
    }

    /// At launch: brings the server up if the user turned it on.
    func startIfEnabled() {
        Task { await refresh() }
    }

    /// The last `refresh` asked for: the next one waits for it, so two at once never start two servers.
    @ObservationIgnored private var refreshing: Task<Void, Never>?

    /// Makes the server match what is wanted: running when it is turned on, stopped otherwise.
    func refresh() async {
        let before = refreshing
        let task = Task { await before?.value; await matchSetting() }
        refreshing = task
        await task.value
    }

    private func matchSetting() async {
        guard isAvailable else { isEnabled = false; status = .off; return }  // not in this build: no server, no file
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        guard isEnabled else { stop(); status = .off; return }
        if case .running = status { return }
        let preferred = UInt16(exactly: defaults.integer(forKey: Self.portKey)).flatMap { $0 == 0 ? nil : $0 } ?? Self.defaultPort
        let handler = MCPHTTPHandler(
            server: AITools.makeServer(service: service, version: version, onInitialize: { [weak self] name, clientVersion in
                Task { @MainActor in self?.noteClient(name: name, version: clientVersion) }
            }, onToolCall: { [log, weak self] call in
                Task { @MainActor in
                    log.record(call)
                    self?.noteCall()
                }
            }),
            token: { [secrets] in secrets.withLock { $0.token } },
            port: { [secrets] in secrets.withLock { $0.port } })
        // A taken port is no reason not to start: any free one will do, and it is remembered.
        for candidate in [preferred, 0] as [UInt16] {
            let server = MCPHTTPServer(handler: handler)
            do {
                let bound = try await server.start(port: candidate, bound: { [secrets] port in secrets.withLock { $0.port = port } })
                guard defaults.bool(forKey: Self.enabledKey) else {  // turned off while it was starting
                    server.stop()
                    status = .off
                    return
                }
                http = server
                defaults.set(Int(bound), forKey: Self.portKey)
                status = .running(port: bound)
                writeFile(running: true, port: bound)
                return
            } catch {
                if candidate == 0 { status = .failed("\(error)") }
            }
        }
    }

    /// An assistant said hello.
    func noteClient(name: String, version: String, at date: Date = Date()) {
        clients.removeAll { $0.rawName == name }
        clients.insert(AIClientActivity(rawName: name, version: version, lastSeen: date), at: 0)
    }

    /// An assistant used a tool. A call doesn't say whose it is, so it only counts for one when there is only one.
    private func noteCall() {
        if clients.count == 1 { clients[0].lastSeen = Date() }
    }

    /// When the named kind of assistant ("Claude Desktop") last connected.
    func lastConnected(_ displayName: String) -> Date? {
        clients.filter { $0.displayName == displayName }.map(\.lastSeen).max()
    }

    func stop() {
        guard isAvailable else { return }
        http?.stop()
        http = nil
        clients = []  // nobody is connected to a server that is not there
        file.markStopped()
        secrets.withLock { $0.port = 0 }
    }

    /// A new secret: whoever has the old one is locked out, and the connection details a user pasted somewhere stop working.
    func regenerateToken() {
        let fresh = MCPConnectionFile.makeToken()
        token = fresh
        secrets.withLock { $0.token = fresh }
        if let port { writeFile(running: true, port: port) }
    }

    private func writeFile(running: Bool, port: UInt16) {
        try? file.write(MCPConnectionInfo(port: Int(port), token: token, pid: ProcessInfo.processInfo.processIdentifier,
                                          running: running, version: version))
    }

    // MARK: what a user pastes into a client

    /// The service the tools call; the tests build their own server around it.
    var serviceForTests: CADService { service }

    /// For Claude Code. `--scope user` makes it available in every folder; without it Claude Code ties the server to the
    /// folder the command is run in (a "project").
    var claudeCodeCommand: String? {
        endpoint.map { "claude mcp add --scope user --transport http \(ClaudeDesktopConfig.serverName) \($0) --header \"Authorization: Bearer \(token)\"" }
    }
}

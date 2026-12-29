// Not a test of its own: runs the AI's calls saved in a file against an empty part, to find what goes wrong in the app.
// BATCH_PROBE=/path/calls.json swift test --filter BatchProbe
// The file is a list of {"tool": name, "arguments": {...}}, or the arguments of one batch.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import CADCore
import Foundation
import Testing
@testable import Dimensions

@Suite @MainActor struct BatchProbe {
    nonisolated static var path: String? { ProcessInfo.processInfo.environment["BATCH_PROBE"] }

    @Test(.enabled(if: path != nil)) func run() async throws {
        let file = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(fileURLWithPath: Self.path!)))
        let rig = AIServiceTests.Rig()
        let (id, model) = await rig.open(CADDocument())
        model.undoManager = UndoManager()
        let server = AITools.makeServer(service: rig.service, version: "test")
        var calls: [(String, JSONValue)] = []
        if case .array(let list) = file {
            for c in list { if case .string(let tool)? = c["tool"] { calls.append((tool, c["arguments"] ?? [:])) } }
        } else {
            calls = [("batch", file), ("check_design", [:])]
        }
        for (tool, arguments) in calls {
            guard case .object(var fields) = arguments else { continue }
            fields["document_id"] = .string(id)
            let request: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(tool), "arguments": .object(fields)]]
            let start = Date()
            let data = try #require(await server.handle(Data(request.text().utf8)))
            let answer = try JSONDecoder().decode(JSONValue.self, from: data)
            let said = answer["result"]?["structuredContent"] ?? answer
            print("PROBE \(tool) \(String(format: "%.1f", Date().timeIntervalSince(start))) s: "
                + (tool == "batch" && said["success"] == .bool(true) ? (said["bodies"]?.text() ?? "") : said.text()))
        }
    }
}

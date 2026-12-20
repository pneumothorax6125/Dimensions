// STEP files written and read from several threads at once (an export while a part opens, two windows exporting).
// OpenCascade keeps the STEP settings in one table for the whole process and fills it in on first use: two threads at it
// together crashed (Interface_Static::Standards).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CADKernel

@Suite struct ConcurrentSTEPTests {
    @Test func stepFilesCanBeWrittenAndReadAtOnce() async throws {
        let box = try KBody.primitive(.box(width: 20, length: 10, height: 5), on: .xy, featureID: "b")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The table is filled in only the first time, so every thread is held at a gate and let go at once.
        let gate = DispatchGroup()
        gate.enter()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in 0..<16 {
                group.addTask {
                    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                        Thread {
                            gate.wait()
                            do {
                                for i in 0..<10 {
                                    let url = folder.appendingPathComponent("\(worker)-\(i).step")
                                    try KBody.exportSTEP([box], to: url)
                                    let back = try KBody.importSTEP(Data(contentsOf: url), featureID: "r\(worker)")
                                    #expect(abs(try back.measure().volume - 1000) < 1e-3)
                                }
                                done.resume()
                            } catch { done.resume(throwing: error) }
                        }.start()
                    }
                }
            }
            try await Task.sleep(for: .milliseconds(200))  // every thread waiting at the gate
            gate.leave()
            try await group.waitForAll()
        }
    }
}

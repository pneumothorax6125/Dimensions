// The stiffness of all elements together, before anything is held or joined. Parts that rest on each other are solved again and again with
// other nodes pressing, and only the joints change between one time and the next: this part is worked out once and kept.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Dispatch
import simd

/// The lower triangle over all degrees of freedom (node × 3 + axis), row by row, each row's columns in order.
struct ElementMatrix: Sendable {
    /// Where each row starts in `columns` and `values`, and one more for the end.
    private(set) var start: [Int]
    private(set) var columns: [Int32]
    private(set) var values: [Double]

    /// `step`: called now and then with how far it is, 0 to 1; it throws to stop.
    init(_ model: StressModel, step: (Double) throws -> Void = { _ in }) rethrows {
        let mesh = model.mesh
        try self.init(mesh, step: step) { e in model.stiffness(of: e, mesh.elements[e].n.map { mesh.nodes[Int($0)] }) }
    }

    /// The same from any 30 × 30 matrix (row by row, symmetric) of each element.
    init(_ mesh: TetMesh, step: (Double) throws -> Void = { _ in }, of element: @Sendable (Int) -> [Double]) rethrows {
        let n = mesh.nodes.count * 3, count = mesh.elements.count
        func dof(_ e: Int, _ r: Int) -> Int { Int(mesh.elements[e].n[r / 3]) * 3 + r % 3 }

        // How many entries go in each row, those of several elements at the same place counted apart.
        var from = [Int](repeating: 0, count: n + 1)
        for e in 0..<count {
            let at = (0..<30).map { dof(e, $0) }
            for r in 0..<30 { for c in 0...r { from[max(at[r], at[c]) + 1] += 1 } }
        }
        for i in 0..<n { from[i + 1] += from[i] }

        // The elements a block at a time on all cores, then put in their rows.
        var entries = [(column: Int32, value: Double)](repeating: (0, 0), count: from[n])
        var next = from
        let block = 2048
        for first in stride(from: 0, to: count, by: block) {
            try step(Double(first) / Double(count))
            let here = min(block, count - first)
            var made = [[Double]](repeating: [], count: here)
            made.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let out = buffer
                DispatchQueue.concurrentPerform(iterations: here) { k in
                    out[k] = element(first + k)
                }
            }
            for k in 0..<here {
                let at = (0..<30).map { dof(first + k, $0) }, stiffness = made[k]
                for r in 0..<30 {
                    for c in 0...r {
                        let lower = at[r] >= at[c], row = lower ? at[r] : at[c]
                        entries[next[row]] = (Int32(lower ? at[c] : at[r]), stiffness[lower ? r * 30 + c : c * 30 + r])
                        next[row] += 1
                    }
                }
            }
        }

        // Each row in order, with what falls on the same place added up at its front.
        var kept = [Int](repeating: 0, count: n)
        let starts = from
        entries.withUnsafeMutableBufferPointer { all in
            kept.withUnsafeMutableBufferPointer { sizes in
                nonisolated(unsafe) let all = all, sizes = sizes
                let chunk = 512
                DispatchQueue.concurrentPerform(iterations: (n + chunk - 1) / chunk) { block in
                    for i in block * chunk..<min((block + 1) * chunk, n) where starts[i] < starts[i + 1] {
                        var row = UnsafeMutableBufferPointer(rebasing: all[starts[i]..<starts[i + 1]])
                        row.sort { $0.column < $1.column }
                        var last = 0
                        for k in 1..<row.count {
                            if row[k].column == row[last].column { row[last].value += row[k].value } else { last += 1; row[last] = row[k] }
                        }
                        sizes[i] = last + 1
                    }
                }
            }
        }
        start = [0]
        columns = []; values = []
        let size = kept.reduce(0, +)
        start.reserveCapacity(n + 1); columns.reserveCapacity(size); values.reserveCapacity(size)
        for i in 0..<n {
            for k in from[i]..<from[i] + kept[i] { columns.append(entries[k].column); values.append(entries[k].value) }
            start.append(columns.count)
        }
    }
}

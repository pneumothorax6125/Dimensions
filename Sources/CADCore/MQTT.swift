// The little of MQTT 3.1.1 it takes to listen to a printer: sign in, subscribe, ask once, stay awake.
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

public enum MQTT {
    public static func connect(client: String, user: String, password: String, keepAlive: UInt16) -> Data {
        // Clean session, with a name and a password.
        packet(0x10, text("MQTT") + Data([4, 0xC2]) + short(keepAlive) + text(client) + text(user) + text(password))
    }

    public static func subscribe(_ topic: String) -> Data { packet(0x82, short(1) + text(topic) + Data([0])) }
    public static func publish(_ topic: String, _ body: Data) -> Data { packet(0x30, text(topic) + body) }
    public static let ping = Data([0xC0, 0])

    private static func short(_ n: UInt16) -> Data { Data([UInt8(n >> 8), UInt8(n & 255)]) }
    private static func text(_ s: String) -> Data { let d = Data(s.utf8.prefix(65535)); return short(UInt16(d.count)) + d }
    private static func packet(_ head: UInt8, _ body: Data) -> Data {
        var out = Data([head]), n = body.count
        repeat { out.append(UInt8(n % 128) | (n >= 128 ? 128 : 0)); n /= 128 } while n > 0
        return out + body
    }

    public enum Message: Equatable, Sendable {
        /// The answer to signing in; 0 is yes.
        case signedIn(UInt8)
        case published(topic: String, Data)
        case other
    }

    public struct Broken: Error {}

    /// Cuts what arrives into messages.
    public struct Reader: Sendable {
        private var waiting = Data()
        /// Far more than a printer's full report.
        static let most = 4 << 20

        public init() {}

        public mutating func take(_ data: Data) throws -> [Message] {
            waiting.append(data)
            var out: [Message] = []
            while true {
                let b = [UInt8](waiting.prefix(5))
                var size = 0, k = 1, whole = false
                while k < b.count {
                    size |= Int(b[k] & 127) << (7 * (k - 1))
                    k += 1
                    if b[k - 1] < 128 { whole = true; break }
                }
                guard whole else { if b.count == 5 { throw Broken() }; break }
                guard size <= Self.most else { throw Broken() }
                guard waiting.count >= k + size else { break }
                let body = [UInt8](waiting.dropFirst(k).prefix(size))
                waiting = Data(waiting.dropFirst(k + size))
                switch b[0] >> 4 {
                case 2: guard body.count == 2 else { throw Broken() }; out.append(.signedIn(body[1]))
                case 3:
                    guard body.count >= 2 else { throw Broken() }
                    let n = Int(body[0]) << 8 | Int(body[1]), from = 2 + n + (b[0] & 6 == 0 ? 0 : 2)
                    guard body.count >= from else { throw Broken() }
                    out.append(.published(topic: String(decoding: body[2..<(2 + n)], as: UTF8.self), Data(body[from...])))
                default: out.append(.other)
                }
            }
            return out
        }
    }
}

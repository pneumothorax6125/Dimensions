// What the built app package carries: the libraries it needs, inside it, found through the package's own Frameworks folder
// and not the build machine's ThirdParty folder. Runs on a package built by scripts/bundle-app.sh (BUNDLE_APP, or dist/).
// Copyright © 2026 pneumothorax6125
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing

@Suite struct BundleTests {
    static let app: URL = {
        if let path = ProcessInfo.processInfo.environment["BUNDLE_APP"] { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("dist/Dimensions.app")
    }()
    static var built: Bool { FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/MacOS/Dimensions").path) }

    static func otool(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    @Test(.enabled(if: built)) func theBundleCarriesNetgen() throws {
        let frameworks = Self.app.appendingPathComponent("Contents/Frameworks")
        for lib in ["libnglib.dylib", "libngcore.dylib"] {
            #expect(FileManager.default.fileExists(atPath: frameworks.appendingPathComponent(lib).path), "\(lib) in the package")
        }
        let binary = Self.app.appendingPathComponent("Contents/MacOS/Dimensions").path
        let links = try Self.otool(["-L", binary])
        #expect(links.contains("@rpath/libnglib.dylib"))
        let loads = try Self.otool(["-l", binary])
        #expect(!loads.contains("ThirdParty/netgen"), "no rpath to the build machine's Netgen")
    }
}

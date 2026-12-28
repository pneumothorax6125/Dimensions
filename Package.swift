// swift-tools-version: 6.2
// Dimensions — a small parametric CAD tool for macOS.
// Copyright © 2026 Atle Mo
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import PackageDescription

// OpenCASCADE is built by scripts/build-occt.sh into ThirdParty/occt (override with OCCT_ROOT).
// On macOS it is linked as lib/libDimensionsOCCT.dylib (LGPL: the user must be able to replace it); the rpath
// below finds it in a development build, and bundle-app.sh copies it into the app and drops that rpath.
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let occt = ProcessInfo.processInfo.environment["OCCT_ROOT"] ?? "\(packageRoot)/ThirdParty/occt"

// iPadOS: scripts/build-occt-ios.sh builds OCCT for the device and the simulator, and the two archives are put together
// as ThirdParty/occt-ios/DimensionsOCCT.xcframework (see the note there). It is always linked statically. Without the framework
// the package still builds for the Mac; only the iOS pieces are left out.
let occtIOS = ProcessInfo.processInfo.environment["OCCT_IOS_ROOT"] ?? "\(packageRoot)/ThirdParty/occt-ios"
let hasIOSKernel = FileManager.default.fileExists(atPath: "\(occtIOS)/DimensionsOCCT.xcframework")
// Netgen (the Stress Test's mesher) is built by scripts/build-netgen.sh into ThirdParty/netgen (override with NETGEN_ROOT).
let netgen = ProcessInfo.processInfo.environment["NETGEN_ROOT"] ?? "\(packageRoot)/ThirdParty/netgen"

// SwiftPM writes the deployment target into the binary as its SDK version too, and macOS 26 and later then draw the app the
// old way (short toolbar, old greys). Record the SDK that is installed instead; the deployment target stays 15.0. A manifest
// cannot run xcrun, so the version is read from the SDK's own settings file. bundle-app.sh passes the same numbers, which is
// harmless; if the file is not found the flags are left out and the build behaves as before.
let macSDKVersion: String? = {
    let env = ProcessInfo.processInfo.environment
    var developerDirs = [env["DEVELOPER_DIR"], try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"),
                         "/Applications/Xcode.app/Contents/Developer"].compactMap { $0 }
    developerDirs.append("/Library/Developer/CommandLineTools")
    for dir in developerDirs {
        for sdk in ["Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk", "SDKs/MacOSX.sdk"] {
            let plist = "\(dir)/\(sdk)/SDKSettings.plist"
            if let dict = NSDictionary(contentsOfFile: plist), let v = dict["Version"] as? String { return v }
        }
    }
    return nil
}()
let macSDKLinkFlags: [String] = macSDKVersion.map { ["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "15.0", "-Xlinker", $0] } ?? []

let package = Package(
    name: "Dimensions",
    platforms: [.macOS("15.0"), .iOS("18.0")],
    products: [
        .executable(name: "Dimensions", targets: ["Dimensions"]),
        // The stdio relay for MCP clients that start servers as programs (Claude Desktop); bundle-app.sh puts it in the app.
        .executable(name: "dimensions-mcp", targets: ["DimensionsMCP"]),
        // The Quick Look extensions for .dimensions files (Finder's thumbnails and space-bar preview); bundle-app.sh makes them
        // into .appex bundles in the app's PlugIns.
        .executable(name: "DimensionsThumbnail", targets: ["DimensionsThumbnail"]),
        .executable(name: "DimensionsPreview", targets: ["DimensionsPreview"]),
        // Used by the Xcode app project (Dimensions.xcodeproj).
        .library(name: "CADCore", targets: ["CADCore"]),
        .library(name: "CADKernel", targets: ["CADKernel"]),
        .library(name: "CADStress", targets: ["CADStress"]),
    ],
    dependencies: [
        // Auto-updates (appcast + EdDSA-signed archives). A binary framework, embedded by scripts/bundle-app.sh.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
        // Anonymous usage statistics (TelemetryDeck); can be turned off in Settings.
        .package(url: "https://github.com/TelemetryDeck/SwiftSDK", from: "2.14.0"),
    ],
    targets: (hasIOSKernel ? [
        // OpenCASCADE for iOS: a static library for the device and one for the simulator.
        Target.binaryTarget(name: "DimensionsOCCTiOS", path: "ThirdParty/occt-ios/DimensionsOCCT.xcframework"),
    ] : []) + [
        // C API over OpenCASCADE (C++ inside, plain C header outside).
        .target(
            name: "CKernel",
            dependencies: hasIOSKernel ? [.target(name: "DimensionsOCCTiOS", condition: .when(platforms: [.iOS]))] : [],
            path: "Sources/CKernel",
            cxxSettings: [
                .unsafeFlags(["-I\(occt)/include/opencascade", "-Wno-deprecated-declarations"], .when(platforms: [.macOS])),
                // The headers are the same for the device and the simulator.
                .unsafeFlags(["-I\(occtIOS)/iphoneos/include/opencascade", "-Wno-deprecated-declarations"], .when(platforms: [.iOS])),
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(occt)/lib", "-Xlinker", "-rpath", "-Xlinker", "\(occt)/lib"], .when(platforms: [.macOS])),
                .linkedLibrary("DimensionsOCCT", .when(platforms: [.macOS])),
                .linkedFramework("Foundation"),
                .linkedFramework("AppKit", .when(platforms: [.macOS])),
                .linkedFramework("IOKit", .when(platforms: [.macOS])),
            ]
        ),
        // C API over Netgen's mesher, for the Stress Test: fills a closed surface with tetrahedra. Netgen is built by
        // scripts/build-netgen.sh into ThirdParty/netgen and linked as dylibs (LGPL-2.1, replaceable, like OCCT).
        .target(
            name: "CMesher",
            path: "Sources/CMesher",
            cxxSettings: [.unsafeFlags(["-I\(netgen)/include", "-I\(netgen)/include/include", "-Wno-deprecated-declarations"],
                                       .when(platforms: [.macOS]))],
            linkerSettings: [
                .unsafeFlags(["-L\(netgen)/lib", "-Xlinker", "-rpath", "-Xlinker", "\(netgen)/lib"], .when(platforms: [.macOS])),
                .linkedLibrary("nglib", .when(platforms: [.macOS])),
            ]
        ),
        // Pure Swift: parameters, expressions, sketches, solver, document model. No UI, no kernel.
        .target(name: "CADCore", path: "Sources/CADCore"),
        // Swift wrapper over CKernel + the timeline regenerator.
        .target(name: "CADKernel", dependencies: ["CADCore", "CKernel"], path: "Sources/CADKernel"),
        // The Stress Test's engine: quadratic tetrahedra, the stiffness of each, and the solve (Accelerate). No UI.
        // Always optimised, Debug included (the app run from Xcode): unoptimised, the solve of a 17 000-element part took 40 s
        // instead of under one.
        .target(name: "CADStress", dependencies: ["CADCore", "CMesher"], path: "Sources/CADStress",
                swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))],
                linkerSettings: [.linkedFramework("Accelerate")]),
        // The macOS app (SwiftUI + Metal).
        .executableTarget(
            name: "Dimensions",
            dependencies: ["CADCore", "CADKernel", "CADStress", .product(name: "Sparkle", package: "Sparkle"),
                           .product(name: "TelemetryDeck", package: "SwiftSDK")],
            path: "Sources/Dimensions",
            // The Render view's photographed rooms (Poly Haven HDRIs, CC0) and the drawings' letters (Instrument Sans, OFL), copied as
            // they are into SwiftPM's resource bundle; bundle-app.sh puts that bundle in the app's Contents/Resources, where
            // HDRILibrary looks first.
            resources: [.copy("Resources/HDRI"), .copy("Resources/Fonts")],
            // SwiftPM executables only look for frameworks next to the binary; an .app keeps them in Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                             .unsafeFlags(macSDKLinkFlags, .when(platforms: [.macOS]))]
        ),
        // Plain Foundation: forwards MCP messages from standard input to the running app. No CAD, no UI.
        .executableTarget(name: "DimensionsMCP", path: "Sources/DimensionsMCP"),
        // App extensions: they start at NSExtensionMain, not main, and read only the picture stored in the file.
        .executableTarget(name: "DimensionsThumbnail", path: "Sources/DimensionsThumbnail",
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]),
        .executableTarget(name: "DimensionsPreview", path: "Sources/DimensionsPreview",
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]),
        .testTarget(name: "CADCoreTests", dependencies: ["CADCore"], path: "Tests/CADCoreTests"),
        .testTarget(name: "CADKernelTests", dependencies: ["CADCore", "CADKernel"], path: "Tests/CADKernelTests"),
        .testTarget(name: "CADStressTests", dependencies: ["CADCore", "CADKernel", "CADStress"], path: "Tests/CADStressTests"),
        .testTarget(name: "DimensionsMCPTests", dependencies: ["DimensionsMCP"], path: "Tests/DimensionsMCPTests"),
        // DimensionsMCP is a dependency only so that the relay program is built before the tests that start it.
        .testTarget(name: "DimensionsTests", dependencies: ["Dimensions", "DimensionsMCP"], path: "Tests/DimensionsTests"),
    ],
    cxxLanguageStandard: .cxx17
)

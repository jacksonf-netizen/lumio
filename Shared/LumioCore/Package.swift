// swift-tools-version: 6.0
// LumioCore: the Mac app's core, kept apart from its user interface so it's tested on its own (and
// can run its tests on Linux). No user interface and no playback engine here (see Mac/LumioMac).
//
//   IPTVCore      Models, Xtream client, EPG, database, repositories, server links, playback
//                 state machine. Foundation + GRDB only (no SwiftUI / AppKit / AVFoundation).
//   LumioUpdate   Update signatures (CryptoKit on Apple platforms, swift-crypto elsewhere) and,
//                 on the Mac, installing them; shared by the Mac app and its installer service.

import PackageDescription

let package = Package(
    name: "LumioCore",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "IPTVCore", targets: ["IPTVCore"]),
        .library(name: "LumioUpdate", targets: ["LumioUpdate"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.11.1"),
        // CryptoKit's API where CryptoKit doesn't exist (Linux, for the tests). Not linked on the Mac.
        .package(url: "https://github.com/apple/swift-crypto.git", from: "5.1.1"),
    ],
    targets: [
        .target(
            name: "LumioUpdate",
            dependencies: [.product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))]
        ),
        .target(
            name: "IPTVCore",
            dependencies: ["LumioUpdate", .product(name: "GRDB", package: "GRDB.swift")],
            linkerSettings: [
                // System zlib, used to inflate gzipped XMLTV guides.
                .linkedLibrary("z"),
            ]
        ),
        .testTarget(
            name: "IPTVCoreTests",
            dependencies: ["IPTVCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "LumioUpdateTests",
            dependencies: ["LumioUpdate", .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux]))]
        ),
    ]
)

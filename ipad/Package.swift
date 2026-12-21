// swift-tools-version: 5.10
// SPDX-License-Identifier: GPL-3.0-or-later
// The UI-independent half of the iPad app: every state transition it shows is
// here and tested with `swift test`, on Linux too. The app itself is built by
// MaterialAudio.xcodeproj, which compiles these sources with App/.
import PackageDescription

let package = Package(
    name: "MaterialAudioCore",
    platforms: [.iOS("17.0"), .macOS("14.0")],
    products: [.library(name: "MaterialAudioCore", targets: ["MaterialAudioCore"])],
    dependencies: [
        // CryptoKit's API on Linux, for the tests only: the app uses CryptoKit.
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.4.0"),
    ],
    targets: [
        .target(name: "MaterialAudioCore", dependencies: [
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        .testTarget(name: "MaterialAudioCoreTests", dependencies: ["MaterialAudioCore"]),
    ]
)

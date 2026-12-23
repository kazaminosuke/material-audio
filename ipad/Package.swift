// swift-tools-version: 5.10
// SPDX-License-Identifier: GPL-3.0-or-later
// The UI-independent half of the iPad app: every state transition it shows is
// here and tested with `swift test`, on Linux too. It links the Rust core, so
// run it through tools/ipad-loopback.sh, which builds that first. The app itself is
// built by MaterialAudio.xcodeproj, which compiles these sources with App/.
import PackageDescription

let core = Context.packageDirectory + "/../spotify-core/target/release"
let mcu = Context.packageDirectory + "/../third_party/material-color-utilities"

let package = Package(
    name: "MaterialAudioCore",
    platforms: [.iOS("17.0"), .macOS("14.0")],
    products: [.library(name: "MaterialAudioCore", targets: ["MaterialAudioCore"])],
    dependencies: [
        // CryptoKit's API on Linux, for the tests only: the app uses CryptoKit.
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "4.5.2"),
    ],
    targets: [
        .systemLibrary(name: "CSwiftifyCore"),
        .target(
            name: "CMaterialColor",
            cxxSettings: [
                .unsafeFlags(["-I", mcu]),
            ]
        ),
        .target(name: "MaterialAudioCore", dependencies: [
            "CSwiftifyCore",
            "CMaterialColor",
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ], linkerSettings: [
            .unsafeFlags(["-L", core]),
            .linkedLibrary("spotify_core"),
            .linkedLibrary("asound", .when(platforms: [.linux])),
            .linkedFramework("AudioToolbox", .when(platforms: [.macOS])),
            .linkedFramework("AudioUnit", .when(platforms: [.macOS])),
            .linkedFramework("CoreAudio", .when(platforms: [.macOS])),
            .linkedFramework("Security", .when(platforms: [.macOS])),
            .linkedFramework("CoreFoundation", .when(platforms: [.macOS])),
            .linkedFramework("SystemConfiguration", .when(platforms: [.macOS])),
        ]),
        .testTarget(name: "MaterialAudioCoreTests", dependencies: ["MaterialAudioCore"]),
    ],
    cxxLanguageStandard: .cxx20
)

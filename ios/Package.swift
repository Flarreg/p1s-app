// swift-tools-version: 6.0
// SwiftPM description of the app, for building on Linux with xtool
// (scripts/build-ipa-linux.sh). On a Mac, scripts/build-ios.sh and
// project.yml are used instead; this file isn't needed there.
import PackageDescription

// The Rust static library and its C header, made by the build script.
let rustLib = Context.packageDirectory + "/build/linux/rust"

let package = Package(
    name: "P1S",
    platforms: [.iOS(.v17)],
    products: [.library(name: "P1S", targets: ["P1S"])],
    targets: [
        // module.modulemap here links libp1s_ffi.a.
        .systemLibrary(name: "p1s_ffiFFI", path: "build/linux/module"),
        .target(
            name: "P1S",
            dependencies: ["p1s_ffiFFI"],
            path: "P1S",
            // The asset catalog needs Apple's actool, which Linux lacks; the
            // icon comes from xtool.yml and the accent colour from Settings.
            exclude: ["Resources"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .unsafeFlags(["-L", rustLib]),
                .linkedLibrary("c++"),
                .linkedLibrary("iconv"),
            ]
        ),
    ]
)

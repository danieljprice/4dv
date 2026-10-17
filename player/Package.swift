// swift-tools-version:5.9
import PackageDescription

// App extensions start in _NSExtensionMain (as Xcode links them) and must not export
// `main`: the extension runtime looks `main` up and calls it, which would recurse.
let extensionLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain",
                  "-Xlinker", "-unexported_symbol", "-Xlinker", "_main"]),
]

let package = Package(
    name: "FourDVPlayer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FourDVPlayer", targets: ["FourDVPlayer"]),
        .executable(name: "FourDVPreview", targets: ["FourDVPreview"]),
        .executable(name: "FourDVThumbnail", targets: ["FourDVThumbnail"]),
        .library(name: "FourDVKit", targets: ["FourDVKit"]),
    ],
    targets: [
        // Format reading, decoding and GPU blending; no UI
        .target(name: "FourDVKit"),
        // Player UI shared by the app and the Quick Look preview
        .target(name: "FourDVUI", dependencies: ["FourDVKit"]),
        // SwiftUI player application
        .executableTarget(name: "FourDVPlayer", dependencies: ["FourDVKit", "FourDVUI"]),
        // Quick Look extensions (bundled into the app by scripts/make_app.sh)
        .executableTarget(name: "FourDVPreview", dependencies: ["FourDVKit", "FourDVUI"],
                          linkerSettings: extensionLinkerSettings),
        .executableTarget(name: "FourDVThumbnail", dependencies: ["FourDVKit"],
                          linkerSettings: extensionLinkerSettings),
        .testTarget(name: "FourDVKitTests", dependencies: ["FourDVKit"],
                    resources: [.copy("Fixtures")]),
    ]
)

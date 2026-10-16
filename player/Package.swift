// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FourDVPlayer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FourDVPlayer", targets: ["FourDVPlayer"]),
        .library(name: "FourDVKit", targets: ["FourDVKit"]),
    ],
    targets: [
        // Format reading, decoding and GPU blending; no UI
        .target(name: "FourDVKit"),
        // SwiftUI player application
        .executableTarget(name: "FourDVPlayer", dependencies: ["FourDVKit"]),
        .testTarget(name: "FourDVKitTests", dependencies: ["FourDVKit"],
                    resources: [.copy("Fixtures")]),
    ]
)

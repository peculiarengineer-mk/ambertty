// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VNCKit",
    platforms: [.iOS(.v18), .macCatalyst(.v18), .macOS(.v14)],
    products: [
        .library(name: "VNCKit", targets: ["VNCKit"]),
    ],
    targets: [
        .target(
            name: "VNCKit",
            linkerSettings: [
                .linkedLibrary("z"),
            ]
        ),
        .testTarget(
            name: "VNCKitTests",
            dependencies: ["VNCKit"]
        ),
    ],
    swiftLanguageModes: [.v6]
)

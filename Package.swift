// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MDPreviewCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "MDPreviewCore", targets: ["MDPreviewCore"]),
    ],
    targets: [
        .target(
            name: "CMD4C",
            path: "Sources/CMD4C"
        ),
        .target(
            name: "MDPreviewCore",
            dependencies: ["CMD4C"]
        ),
        .testTarget(
            name: "MDPreviewCoreTests",
            dependencies: ["MDPreviewCore", "CMD4C"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)

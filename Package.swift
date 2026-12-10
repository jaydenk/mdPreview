// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MDPreviewCore",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "MDPreviewCore", targets: ["MDPreviewCore"]),
        .executable(name: "mdpreview", targets: ["mdpreview"]),
        .library(name: "MDPreviewApp", targets: ["MDPreviewApp"]),
    ],
    targets: [
        .target(
            name: "CMD4C",
            path: "Sources/CMD4C"
        ),
        .target(
            name: "MDPreviewCore",
            dependencies: ["CMD4C"],
            resources: [
                .embedInCode("Resources/highlight.min.js"),
                .embedInCode("Resources/languages/powershell.min.js"),
                .embedInCode("Resources/languages/dockerfile.min.js"),
            ]
        ),
        .testTarget(
            name: "MDPreviewCoreTests",
            dependencies: ["MDPreviewCore", "CMD4C"],
            resources: [.copy("Fixtures")]
        ),
        .target(
            name: "MDPreviewTerminal",
            dependencies: ["MDPreviewCore"]
        ),
        .executableTarget(
            name: "mdpreview",
            dependencies: ["MDPreviewTerminal"]
        ),
        .testTarget(
            name: "MDPreviewTerminalTests",
            dependencies: ["MDPreviewTerminal", "MDPreviewCore", "mdpreview"],
            resources: [.copy("Fixtures")]
        ),
        .target(
            name: "MDPDocumentBase",
            path: "Sources/MDPDocumentBase"
        ),
        .target(
            name: "MDPreviewApp",
            dependencies: ["MDPreviewCore", "MDPDocumentBase"],
            resources: [
                .copy("Resources/Web"),
                .copy("Resources/Themes"),
                .copy("Resources/Help"),
            ]
        ),
        .testTarget(
            name: "MDPreviewAppTests",
            dependencies: ["MDPreviewApp", "MDPreviewCore"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)

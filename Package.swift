// swift-tools-version: 6.2

import PackageDescription

// SymlCore and the command-line tool build on every platform Swift supports,
// so the project model and timeline maths can be tested on Linux.
// Modules that use Apple frameworks (Metal, ScreenCaptureKit, VideoToolbox, AppKit)
// are only declared when the package is built on macOS.

var products: [Product] = [
    .library(name: "SymlCore", targets: ["SymlCore"]),
    .executable(name: "syml", targets: ["syml"]),
]

// The command-line tool saves videos where the modules for it exist. Its tests record a
// synthetic source to have something to save.
var commandLineDependencies: [Target.Dependency] = ["SymlCore"]
var commandLineTestDependencies: [Target.Dependency] = ["SymlCommandLine"]
#if os(macOS)
    commandLineDependencies += ["SymlExport", "SymlRender"]
    commandLineTestDependencies += ["syml", "SymlCapture", "SymlTestSupport"]
#endif

var targets: [Target] = [
    .target(name: "SymlCore"),
    .target(name: "SymlCommandLine", dependencies: commandLineDependencies),
    .executableTarget(name: "syml", dependencies: ["SymlCommandLine"]),
    .testTarget(
        name: "SymlCoreTests",
        dependencies: ["SymlCore"],
        resources: [.copy("Fixtures")]
    ),
    .testTarget(name: "SymlCommandLineTests", dependencies: commandLineTestDependencies),
]

#if os(macOS)
    products += [
        .library(name: "SymlRender", targets: ["SymlRender"]),
        .library(name: "SymlCapture", targets: ["SymlCapture"]),
        .library(name: "SymlExport", targets: ["SymlExport"]),
        .library(name: "SymlDesign", targets: ["SymlDesign"]),
        // The app's executable. scripts/build-app.sh wraps it in Syml.app; the product
        // is not called Syml because it would clash with `syml` on a case-insensitive disk.
        .executable(name: "SymlApp", targets: ["SymlApp"]),
    ]
    targets += [
        .target(name: "SymlRender", dependencies: ["SymlCore"]),
        // Goldens holds the pictures that rendered frames are compared with.
        .testTarget(name: "SymlRenderTests", dependencies: ["SymlRender"], resources: [.copy("Goldens")]),
        .target(name: "SymlCapture", dependencies: ["SymlCore"]),
        // A limit shared by the test targets that write or read movies. No product has it.
        .target(name: "SymlTestSupport", path: "Tests/SymlTestSupport"),
        .testTarget(
            name: "SymlCaptureTests", dependencies: ["SymlCapture", "SymlCore", "SymlTestSupport"]),
        .target(name: "SymlExport", dependencies: ["SymlCore", "SymlRender"]),
        // The tests record a synthetic source to get a real package to export.
        .testTarget(
            name: "SymlExportTests",
            dependencies: ["SymlExport", "SymlRender", "SymlCapture", "SymlCore", "SymlTestSupport"]),
        // Design tokens as plain values; the app turns them into SwiftUI colours and fonts.
        .target(name: "SymlDesign"),
        .testTarget(name: "SymlDesignTests", dependencies: ["SymlDesign"]),
        .executableTarget(
            name: "SymlApp",
            dependencies: ["SymlCore", "SymlDesign", "SymlCapture", "SymlExport", "SymlRender"]),
        .testTarget(name: "SymlAppTests", dependencies: ["SymlApp", "SymlTestSupport"]),
    ]
#endif

let package = Package(
    name: "Syml",
    platforms: [.macOS(.v15)],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v6]
)

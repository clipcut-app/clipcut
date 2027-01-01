// swift-tools-version: 6.2

import PackageDescription

// ClipCutCore and the command-line tool build on every platform Swift supports,
// so the project model and timeline maths can be tested on Linux.
// Modules that use Apple frameworks (Metal, ScreenCaptureKit, VideoToolbox, AppKit)
// are only declared when the package is built on macOS.

var products: [Product] = [
    .library(name: "ClipCutCore", targets: ["ClipCutCore"]),
    .executable(name: "clipcut", targets: ["clipcut"]),
]

// The command-line tool saves videos where the modules for it exist. Its tests record a
// synthetic source to have something to save.
var commandLineDependencies: [Target.Dependency] = ["ClipCutCore"]
var commandLineTestDependencies: [Target.Dependency] = ["ClipCutCommandLine"]
#if os(macOS)
    commandLineDependencies += ["ClipCutExport", "ClipCutRender"]
    commandLineTestDependencies += ["clipcut", "ClipCutCapture", "ClipCutTestSupport"]
#endif

var targets: [Target] = [
    .target(name: "ClipCutCore"),
    .target(name: "ClipCutCommandLine", dependencies: commandLineDependencies),
    .executableTarget(name: "clipcut", dependencies: ["ClipCutCommandLine"]),
    .testTarget(
        name: "ClipCutCoreTests",
        dependencies: ["ClipCutCore"],
        resources: [.copy("Fixtures")]
    ),
    .testTarget(name: "ClipCutCommandLineTests", dependencies: commandLineTestDependencies),
]

#if os(macOS)
    products += [
        .library(name: "ClipCutRender", targets: ["ClipCutRender"]),
        .library(name: "ClipCutCapture", targets: ["ClipCutCapture"]),
        .library(name: "ClipCutExport", targets: ["ClipCutExport"]),
        .library(name: "ClipCutDesign", targets: ["ClipCutDesign"]),
        // The app's executable. scripts/build-app.sh wraps it in ClipCut.app; the product
        // is not called ClipCut because it would clash with `clipcut` on a case-insensitive disk.
        .executable(name: "ClipCutApp", targets: ["ClipCutApp"]),
    ]
    targets += [
        .target(name: "ClipCutRender", dependencies: ["ClipCutCore"]),
        // Goldens holds the pictures that rendered frames are compared with.
        .testTarget(name: "ClipCutRenderTests", dependencies: ["ClipCutRender"], resources: [.copy("Goldens")]),
        .target(name: "ClipCutCapture", dependencies: ["ClipCutCore"]),
        .executableTarget(name: "TrialProbe", dependencies: ["ClipCutCapture"]),
        // A limit shared by the test targets that write or read movies. No product has it.
        .target(name: "ClipCutTestSupport", path: "Tests/ClipCutTestSupport"),
        .testTarget(
            name: "ClipCutCaptureTests", dependencies: ["ClipCutCapture", "ClipCutCore", "ClipCutTestSupport"]),
        .target(name: "ClipCutExport", dependencies: ["ClipCutCore", "ClipCutRender"]),
        // The tests record a synthetic source to get a real package to export.
        .testTarget(
            name: "ClipCutExportTests",
            dependencies: ["ClipCutExport", "ClipCutRender", "ClipCutCapture", "ClipCutCore", "ClipCutTestSupport"]),
        // Design tokens as plain values; the app turns them into SwiftUI colours and fonts.
        .target(name: "ClipCutDesign"),
        .testTarget(name: "ClipCutDesignTests", dependencies: ["ClipCutDesign"]),
        .executableTarget(
            name: "ClipCutApp",
            dependencies: ["ClipCutCore", "ClipCutDesign", "ClipCutCapture", "ClipCutExport", "ClipCutRender"]),
        .testTarget(name: "ClipCutAppTests", dependencies: ["ClipCutApp", "ClipCutTestSupport"]),
    ]
#endif

let package = Package(
    name: "ClipCut",
    platforms: [.macOS(.v15)],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v6]
)

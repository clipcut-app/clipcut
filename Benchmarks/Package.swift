// swift-tools-version: 6.0
import PackageDescription

// A package of its own, so that building or testing ClipCut never builds the benchmarks.
let package = Package(
    name: "Benchmarks",
    platforms: [.macOS(.v15)],
    dependencies: [.package(name: "ClipCut", path: "..")],
    targets: [
        .executableTarget(
            name: "clipcut-benchmarks",
            dependencies: ["ClipCutCore", "ClipCutCapture", "ClipCutExport", "ClipCutRender"].map {
                .product(name: $0, package: "ClipCut")
            })
    ],
    swiftLanguageModes: [.v6]
)

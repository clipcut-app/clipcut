import Foundation
import Testing

@testable import ClipCutRender

/// The golden picture comparison itself, on pictures made here. No GPU.
@Suite struct GoldenImageTests {
    /// A folder of its own for each test, removed when the test ends.
    final class Scratch: Sendable {
        let url = FileManager.default.temporaryDirectory.appending(path: "clipcut-goldens-\(UUID().uuidString)")
        var folder: GoldenFolder {
            GoldenFolder(
                goldens: url.appending(path: "goldens"), recorded: nil, failures: url.appending(path: "failures"))
        }
        var recording: GoldenFolder {
            GoldenFolder(goldens: folder.goldens, recorded: folder.goldens, failures: folder.failures)
        }

        init() throws {
            try FileManager.default.createDirectory(at: folder.goldens, withIntermediateDirectories: true)
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        func hasFailure(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.failures.appending(path: name).path)
        }
    }

    let scratch: Scratch

    init() throws { scratch = try Scratch() }

    /// Every colour channel takes every value somewhere in a 32 x 24 picture.
    func picture() -> GoldenImage {
        var pixels: [UInt8] = []
        for y in 0..<24 {
            for x in 0..<32 {
                pixels += [UInt8(x * 8 + y % 8), UInt8(y * 10 + x % 10), UInt8((x * 24 + y) % 256), 255]
            }
        }
        return GoldenImage(width: 32, height: 24, pixels: pixels)
    }

    func golden(_ name: String) -> URL { scratch.folder.goldens.appending(path: "\(name).png") }

    @Test func aPictureReadBackFromItsFileIsTheSame() throws {
        try picture().write(to: golden("chart"))
        #expect(try GoldenImage(contentsOf: golden("chart")) == picture())
    }

    @Test func labMatchesKnownColours() {
        let white = GoldenImage.lab(255, 255, 255)
        #expect(abs(white.l - 100) < 0.01 && abs(white.a) < 0.01 && abs(white.b) < 0.01)
        let red = GoldenImage.lab(255, 0, 0)
        #expect(abs(red.l - 53.24) < 0.01 && abs(red.a - 80.09) < 0.01 && abs(red.b - 67.20) < 0.01)
        #expect(GoldenImage.lab(0, 0, 0).l == 0)
    }

    @Test func theSamePictureMatches() throws {
        try picture().write(to: golden("chart"))
        #expect(try scratch.folder.mismatch(of: picture(), named: "chart") == nil)
        #expect(!scratch.hasFailure("chart.actual.png"))
    }

    @Test func aDifferenceTooSmallToSeeMatches() throws {
        try picture().write(to: golden("chart"))
        var drawn = picture()
        for y in 0..<24 {
            for x in 0..<32 {
                // One stored level, up or down, in every channel of every pixel.
                drawn[x, y] = drawn[x, y].map { $0 < 128 ? $0 + 1 : $0 - 1 }
            }
        }
        #expect(drawn != picture())
        #expect(try scratch.folder.mismatch(of: drawn, named: "chart") == nil)
    }

    @Test func onePixelOfAnotherColourFailsAndIsMarkedInTheDiff() throws {
        try picture().write(to: golden("chart"))
        var drawn = picture()
        drawn[20, 7] = [255, 255, 255]
        let problem = try #require(try scratch.folder.mismatch(of: drawn, named: "chart"))
        #expect(problem.hasPrefix("chart: 1 pixel differs from the golden picture, the worst by ΔE"), "\(problem)")
        #expect(problem.contains("at (20, 7)"), "\(problem)")
        #expect(problem.contains(scratch.folder.failures.path), "\(problem)")

        let failures = scratch.folder.failures
        #expect(try GoldenImage(contentsOf: failures.appending(path: "chart.actual.png")) == drawn)
        #expect(try GoldenImage(contentsOf: failures.appending(path: "chart.expected.png")) == picture())
        let diff = try GoldenImage(contentsOf: failures.appending(path: "chart.diff.png"))
        for y in 0..<24 {
            for x in 0..<32 {
                let pixel = diff[x, y]
                if (x, y) == (20, 7) {
                    #expect(pixel == [255, 0, 80])
                } else {
                    #expect(pixel[0] == pixel[1] && pixel[1] == pixel[2] && pixel[0] >= 160, "\(x), \(y): \(pixel)")
                }
            }
        }
    }

    @Test func aPictureOfAnotherSizeFails() throws {
        try picture().write(to: golden("chart"))
        let wider = GoldenImage(width: 48, height: 16, pixels: picture().pixels)
        let problem = try #require(try scratch.folder.mismatch(of: wider, named: "chart"))
        #expect(problem.contains("the frame is 48 x 16 and the golden picture is 32 x 24"), "\(problem)")
        #expect(scratch.hasFailure("chart.actual.png") && scratch.hasFailure("chart.expected.png"))
        #expect(!scratch.hasFailure("chart.diff.png"))
    }

    @Test func aFrameWithoutAGoldenPictureFailsAndIsKept() throws {
        let problem = try #require(try scratch.folder.mismatch(of: picture(), named: "new-scene"))
        #expect(problem.hasPrefix("new-scene: there is no golden picture."), "\(problem)")
        #expect(
            try GoldenImage(contentsOf: scratch.folder.failures.appending(path: "new-scene.actual.png")) == picture())
        #expect(!FileManager.default.fileExists(atPath: golden("new-scene").path))
    }

    @Test func aFrameThatMatchesAgainLeavesNoOldFailure() throws {
        try picture().write(to: golden("chart"))
        var drawn = picture()
        drawn[0, 0] = [255, 0, 255]
        #expect(try scratch.folder.mismatch(of: drawn, named: "chart") != nil)
        #expect(try scratch.folder.mismatch(of: picture(), named: "chart") == nil)
        for kind in ["actual", "expected", "diff"] { #expect(!scratch.hasFailure("chart.\(kind).png")) }
    }

    @Test func recordingReplacesOnlyGoldenPicturesThatDifferAndSaysSo() throws {
        try picture().write(to: golden("same"))
        try picture().write(to: golden("changed"))
        var close = picture()
        close[3, 3] = close[3, 3].map { $0 + 1 }
        var changed = picture()
        changed[3, 3] = [0, 255, 0]

        #expect(try scratch.recording.mismatch(of: close, named: "same") == nil)
        for (drawn, name) in [(changed, "changed"), (picture(), "new-scene")] {
            let said = try #require(try scratch.recording.mismatch(of: drawn, named: name))
            #expect(said.hasPrefix("\(name): ") && said.contains("is now the golden picture"), "\(said)")
        }

        #expect(try GoldenImage(contentsOf: golden("same")) == picture())
        #expect(try GoldenImage(contentsOf: golden("changed")) == changed)
        #expect(try GoldenImage(contentsOf: golden("new-scene")) == picture())
        #expect(!FileManager.default.fileExists(atPath: scratch.folder.failures.path))
    }
}

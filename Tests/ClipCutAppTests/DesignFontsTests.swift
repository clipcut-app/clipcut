import AppKit
import ClipCutDesign
import CoreText
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

@Suite struct DesignFontsTests {
    /// App/Fonts in the repository, the folder scripts/build-app.sh copies into the bundle.
    static let fonts = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "../../App/Fonts", directoryHint: .isDirectory)
        .standardized

    static func variation(_ font: CTFont) -> [Int: Double] {
        CTFontCopyVariation(font) as? [Int: Double] ?? [:]
    }

    @Test func bothFacesComeFromTheBundledFiles() throws {
        for face in DesignFonts.all {
            let font = try #require(DesignFonts.font(face, in: Self.fonts, size: 12, weight: 400))
            // CoreText may add the instance to the name, as in "MartianMono-SemiExpandedRegular_Regular".
            #expect((CTFontCopyPostScriptName(font) as String).hasPrefix(face.postScriptName))
            // Built from the file itself, never a copy installed on the machine.
            let url = try #require(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)
            let expected = Self.fonts.appending(path: face.file)
            #expect(url.resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path)
        }
    }

    @Test(arguments: [400, 600])
    func martianMonoIsTheNormalWidth(weight: Int) throws {
        let font = try #require(DesignFonts.font(DesignFonts.mono, in: Self.fonts, size: 12, weight: weight))
        #expect((font as NSFont).isFixedPitch)
        // Not the file's default of 112.5, which a variation dictionary may leave out.
        #expect(Self.variation(font)[DesignFonts.widthAxis] == 100)
    }

    @Test func martianMonoIsNarrowerThanSemiExpanded() throws {
        let normal = try #require(DesignFonts.font(DesignFonts.mono, in: Self.fonts, size: 100, weight: 400))
        var wide = DesignFonts.mono
        wide.axes = [DesignFonts.widthAxis: 112.5]
        let semiExpanded = try #require(DesignFonts.font(wide, in: Self.fonts, size: 100, weight: 400))
        func width(_ font: CTFont) -> Double {
            (String(repeating: "0", count: 10) as NSString).size(withAttributes: [.font: font as NSFont]).width
        }
        // Ten zeros at 100 points: 700 points wide at width 100, 750 at 112.5.
        #expect(abs(width(normal) - 700) < 1)
        #expect(width(normal) < width(semiExpanded))
    }

    @Test(arguments: [
        Typography.body, Typography.bodyStrong, Typography.label, Typography.display,
        Typography.timecode, Typography.mono,
    ])
    func eachStyleGetsItsWeight(_ style: TypeStyle) throws {
        let face = DesignFonts.face(for: style.family)
        let font = try #require(DesignFonts.font(face, in: Self.fonts, size: style.size, weight: style.weight))
        // The default weight, 400, may be left out of the variation dictionary.
        #expect((Self.variation(font)[DesignFonts.weightAxis] ?? 400) == Double(style.weight))
    }

    @Test func refusesMissingFilesAndLinks() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "DesignFontsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        for face in DesignFonts.all {
            #expect(DesignFonts.font(face, in: scratch, size: 12, weight: 400) == nil)
            try FileManager.default.createSymbolicLink(
                at: scratch.appending(path: face.file), withDestinationURL: Self.fonts.appending(path: face.file))
            #expect(DesignFonts.font(face, in: scratch, size: 12, weight: 400) == nil)
        }
    }

    @Test func stylesFallBackToTheSystemFaceWithoutTheFiles() {
        #expect(
            DesignFonts.makeFont(Typography.timecode, in: nil)
                == Font.system(size: Typography.timecode.size, weight: .semibold, design: .monospaced))
        #expect(
            DesignFonts.makeFont(Typography.body, in: nil)
                == Font.system(size: Typography.body.size, weight: .regular, design: .default))
    }
}

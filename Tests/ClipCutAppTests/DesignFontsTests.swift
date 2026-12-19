import AppKit
import ClipCutDesign
import CoreText
import Foundation
import Testing

@testable import ClipCutApp

@Suite struct DesignFontsTests {
    /// App/Fonts in the repository, the folder scripts/build-app.sh copies into the bundle.
    static let fonts = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .appending(path: "../../App/Fonts", directoryHint: .isDirectory)
        .standardized

    init() {
        #expect(DesignFonts.register(from: Self.fonts) == [])
    }

    @Test func bothFacesResolveFromTheRegisteredFiles() throws {
        for face in DesignFonts.all {
            let name = face.postScriptName
            let font = try #require(NSFont(name: name, size: 12), "\(name) did not resolve")
            #expect(font.fontName == name)
            // The face comes from the registered file, not a copy installed on the machine.
            let url = try #require(CTFontCopyAttribute(font as CTFont, kCTFontURLAttribute) as? URL)
            let expected = Self.fonts.appending(path: face.file)
            #expect(url.resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path)
        }
    }

    @Test func typeStylesUseTheDesignFaces() {
        #expect(FontFace.resolve(.sans) == .design(DesignFonts.sans))
        #expect(FontFace.resolve(.mono) == .design(DesignFonts.mono))
    }

    @Test func martianMonoIsTheSemiExpandedWidth() throws {
        let font = try #require(DesignFonts.font(DesignFonts.mono, size: 12, weight: 400))
        #expect(font.isFixedPitch)
        let width = 0x7764_7468  // 'wdth'
        let variation = CTFontCopyVariation(font as CTFont) as? [Int: Double] ?? [:]
        // The default instance, which a variation dictionary may leave out.
        #expect((variation[width] ?? 112.5) == 112.5)
    }

    @Test(arguments: [
        Typography.body, Typography.bodyStrong, Typography.label, Typography.display,
        Typography.timecode, Typography.mono,
    ])
    func eachStyleGetsItsWeight(_ style: TypeStyle) throws {
        let face = style.family == .sans ? DesignFonts.sans : DesignFonts.mono
        let font = try #require(DesignFonts.font(face, size: style.size, weight: style.weight))
        let variation = CTFontCopyVariation(font as CTFont) as? [Int: Double] ?? [:]
        // The default weight, 400, may be left out of the variation dictionary.
        #expect((variation[DesignFonts.weightAxis] ?? 400) == Double(style.weight))
    }

    @Test func refusesMissingFilesAndLinks() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "DesignFontsTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        #expect(DesignFonts.register(from: scratch) == DesignFonts.all.map(\.file))

        for face in DesignFonts.all {
            try FileManager.default.createSymbolicLink(
                at: scratch.appending(path: face.file), withDestinationURL: Self.fonts.appending(path: face.file))
        }
        #expect(DesignFonts.register(from: scratch) == DesignFonts.all.map(\.file))
    }
}

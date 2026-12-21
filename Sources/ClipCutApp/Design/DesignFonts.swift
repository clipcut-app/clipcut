import AppKit
import ClipCutDesign
import CoreText
import Foundation
import SwiftUI
import Synchronization
import os

/// The design system's two typefaces. They ship inside ClipCut.app under
/// Contents/Resources/Fonts, and each face is built straight from its file there, so a
/// copy installed on the Mac is never used and nothing is registered with the system.
enum DesignFonts {
    struct Face: Equatable, Sendable {
        /// The file name under Contents/Resources/Fonts.
        let file: String
        /// The name of the file's default instance, which picks the face out of the file.
        let postScriptName: String
        /// Axis values set on every style, besides the weight.
        var axes: [Int: Double] = [:]
    }

    /// The OpenType tag of the weight axis, 'wght'.
    static let weightAxis = 0x7767_6874
    /// The OpenType tag of the width axis, 'wdth'.
    static let widthAxis = 0x7764_7468

    static let sans = Face(file: "SchibstedGrotesk-Variable.ttf", postScriptName: "SchibstedGrotesk-Regular")
    /// The file's default instance is SemiExpanded (width 112.5). The design draws Martian
    /// Mono at normal width, 100, like every named instance in the file.
    static let mono = Face(
        file: "MartianMono-Variable.ttf", postScriptName: "MartianMono-SemiExpandedRegular", axes: [widthAxis: 100])
    static let all = [sans, mono]

    static func face(for family: TypeStyle.Family) -> Face {
        switch family {
        case .sans: sans
        case .mono: mono
        }
    }

    /// Contents/Resources/Fonts in the app bundle.
    static var bundledDirectory: URL? {
        Bundle.main.resourceURL?.appending(path: "Fonts", directoryHint: .isDirectory)
    }

    /// A face at a size and CSS weight, built from its file in `directory`. Nil when the file
    /// is missing, is not a regular file, is a symbolic link, or does not hold the face.
    static func font(_ face: Face, in directory: URL, size: Double, weight: Int) -> CTFont? {
        let url = directory.appending(path: face.file, directoryHint: .notDirectory)
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink == false,
            let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
            let base = descriptors.first(where: {
                CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String == face.postScriptName
            })
        else { return nil }
        let axes = face.axes.merging([weightAxis: Double(weight)]) { _, weight in weight }
        let attributes = [kCTFontVariationAttribute as String: axes] as CFDictionary
        return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithAttributes(base, attributes), size, nil)
    }

    /// The SwiftUI font for a style, built once per style from the bundled files.
    static func swiftUIFont(for style: TypeStyle) -> Font {
        if let font = cache.withLock({ $0[style] }) { return font }
        let font = makeFont(style, in: testDirectory.withLock { $0 } ?? bundledDirectory)
        cache.withLock { $0[style] = font }
        return font
    }

    /// The style's design face from `directory`, or the system face of the same kind when
    /// the file can't be used, so numbers stay fixed-pitch.
    static func makeFont(_ style: TypeStyle, in directory: URL?) -> Font {
        let face = Self.face(for: style.family)
        if let directory, let font = font(face, in: directory, size: style.size, weight: style.weight) {
            return Font(font)
        }
        logger.error("Could not load \(face.file, privacy: .public); using the system font")
        let design: Font.Design = style.family == .mono ? .monospaced : .default
        return Font.system(size: style.size, weight: Font.Weight(cssWeight: style.weight), design: design)
    }

    /// The AppKit font for a style, for text drawn outside SwiftUI. Falls back like
    /// `makeFont`. Not cached: keep the result rather than asking on every draw.
    static func appKitFont(for style: TypeStyle) -> NSFont {
        let face = Self.face(for: style.family)
        if let directory = bundledDirectory,
            let font = font(face, in: directory, size: style.size, weight: style.weight)
        {
            return font as NSFont
        }
        logger.error("Could not load \(face.file, privacy: .public); using the system font")
        let weight: NSFont.Weight = style.weight >= 600 ? .semibold : style.weight >= 500 ? .medium : .regular
        return style.family == .mono
            ? .monospacedSystemFont(ofSize: style.size, weight: weight)
            : .systemFont(ofSize: style.size, weight: weight)
    }

    // Temporary, for the strip pictures.
    static func useForTests(_ directory: URL) {
        testDirectory.withLock { $0 = directory }
        cache.withLock { $0 = [:] }
    }
    private static let testDirectory = Mutex<URL?>(nil)

    private static let cache = Mutex<[TypeStyle: Font]>([:])
    private static let logger = Logger(subsystem: "io.github.clipcut-app.ClipCut", category: "fonts")
}

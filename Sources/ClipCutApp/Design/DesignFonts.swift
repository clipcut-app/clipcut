import AppKit
import CoreText
import os

/// The design system's two typefaces. They ship inside ClipCut.app under
/// Contents/Resources/Fonts and are registered for this process only.
enum DesignFonts {
    struct Face: Equatable, Sendable {
        /// The file name under Contents/Resources/Fonts.
        let file: String
        /// The name of the file's default instance. Lookups by family name find nothing.
        let postScriptName: String
    }

    static let sans = Face(file: "SchibstedGrotesk-Variable.ttf", postScriptName: "SchibstedGrotesk-Regular")
    /// The default instance is the SemiExpanded width, which is the width the design uses.
    static let mono = Face(file: "MartianMono-Variable.ttf", postScriptName: "MartianMono-SemiExpandedRegular")
    static let all = [sans, mono]

    /// The OpenType tag of the weight axis, 'wght'.
    static let weightAxis = 0x7767_6874

    /// Registers the bundled fonts once, the first time a type style needs a face, and
    /// holds the files that could not be registered. Text in those faces uses the system font.
    static let bundled: [String] = {
        let missing = registerBundled()
        if !missing.isEmpty {
            Logger(subsystem: "io.github.clipcut-app.ClipCut", category: "fonts")
                .error("Could not register \(missing.joined(separator: ", "), privacy: .public)")
        }
        return missing
    }()

    /// Registers the fonts in the app bundle, and only those. Returns the files that could
    /// not be registered.
    @discardableResult
    static func registerBundled(_ bundle: Bundle = .main) -> [String] {
        guard let resources = bundle.resourceURL else { return all.map(\.file) }
        return register(from: resources.appending(path: "Fonts", directoryHint: .isDirectory))
    }

    /// Registers each face's file in `directory` for this process only. A file that is
    /// missing, is not a regular file, or is a symbolic link is skipped. Returns the
    /// files that could not be registered. Registering a file twice is not a failure.
    @discardableResult
    static func register(from directory: URL) -> [String] {
        all.compactMap { face in
            let url = directory.appending(path: face.file, directoryHint: .notDirectory)
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink == false else { return face.file }
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { return nil }
            let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
            return code == CTFontManagerError.alreadyRegistered.rawValue ? nil : face.file
        }
    }

    /// The face at a CSS weight, or nil when the face is not registered.
    static func font(_ face: Face, size: CGFloat, weight: Int) -> NSFont? {
        guard let base = NSFont(name: face.postScriptName, size: size) else { return nil }
        let variation = NSFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
        let descriptor = base.fontDescriptor.addingAttributes([variation: [weightAxis: weight]])
        return NSFont(descriptor: descriptor, size: size)
    }
}

import Foundation

/// A folder as a sentence writes it: ~/Movies/ClipCut, or Archive/Clips on another disk.
struct SaveFolderName: Equatable, Sendable {
    /// With every folder in it, as VoiceOver reads it.
    let full: String

    init(full: String) { self.full = full }

    init(_ folder: URL, home: String = CaptureEngine.home) {
        let path = Self.readable(folder.path(percentEncoded: false))
        let trimmed = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        if !home.isEmpty, home != "/", trimmed == home || trimmed.hasPrefix(home + "/") {
            full = "~" + trimmed.dropFirst(home.count)
        } else if trimmed.hasPrefix("/Volumes/") {
            full = String(trimmed.dropFirst("/Volumes/".count))
        } else {
            full = trimmed
        }
    }

    /// A name with spaces for line breaks, which would end the one line a sentence has, and
    /// without the hidden marks that would turn its words around. Anyone who can write to a
    /// shared disk can name a folder so.
    static func readable(_ name: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            if scalar.properties.isBidiControl { continue }
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: scalars.append(" ")
            default: scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// The longest way to write it that `fits`: in full, then with one ellipsis for the
    /// folders in the middle, then with its last name cut in the middle too.
    func shortened(_ fits: (String) -> Bool) -> String {
        if fits(full) { return full }
        let parts = full.split(separator: "/").map(String.init)
        guard parts.count > 1, let last = parts.last else { return Self.cut(full, fits) }
        var start = (full.hasPrefix("/") ? "/" : "") + parts[0]
        let middle = parts.count > 2 ? "/…/" : "/"
        // A disk can have a long name as well.
        if !fits(start + middle + Self.ends(of: last, 8)) { start = Self.ends(of: start, 8) }
        return start + middle + Self.cut(last) { fits(start + middle + $0) }
    }

    /// A name with as little cut out of its middle as makes it fit.
    static func cut(_ name: String, _ fits: (String) -> Bool) -> String {
        if fits(name) { return name }
        var kept = max(name.count - 1, 2)
        while kept > 2, !fits(ends(of: name, kept)) { kept -= 1 }
        return ends(of: name, kept)
    }

    private static func ends(of name: String, _ kept: Int) -> String {
        name.count > kept ? "\(name.prefix((kept + 1) / 2))…\(name.suffix(kept / 2))" : name
    }
}

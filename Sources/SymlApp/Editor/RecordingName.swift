import Foundation
import SymlCore

/// The rules for a recording's name, which names its package and every MP4 saved from it.
///
/// Everything is looked at one scalar at a time. As characters a separator can hide: a `/`
/// followed by a combining accent is one character that does not equal `/`.
enum RecordingName {
    /// The longest name a file can be given, in UTF-8 bytes. It leaves room for a number and
    /// `.mp4`, and for the longer hidden name an MP4 has while it is written.
    static let longestFile = 200
    /// The longest name that can be typed, which leaves room for ` 10000` after it.
    static let longest = longestFile - 6

    /// A name as it is being typed or pasted: no separators, line breaks or characters that
    /// can't be seen, and no longer than a name can be. Spaces are left alone, since the next
    /// word may be on its way.
    static func typed(_ text: String, longest: Int = longest) -> String {
        cut(String(String.UnicodeScalarView(text.unicodeScalars.compactMap(kept))), to: max(longest, 0))
    }

    /// The name to use once typing has ended, or for a name that was set in Finder. Nil when
    /// nothing is left of it.
    static func finished(_ text: String, longest: Int = longest) -> String? {
        var name = String(String.UnicodeScalarView(text.unicodeScalars.compactMap(kept)))
        // Taking one thing off an end can bring another there, and so can cutting it.
        var before: String
        repeat {
            before = name
            name = trimmed(name)
            if name.unicodeScalars.count == before.unicodeScalars.count { name = cut(name, to: longest) }
        } while name.unicodeScalars.count != before.unicodeScalars.count
        return name.isEmpty ? nil : name
    }

    /// The name a recording is given when it is made, from when that was.
    static func dated(_ date: Date, calendar: Calendar = .current) -> String {
        String(
            CaptureEngine.packageName(at: date, calendar: calendar).dropLast(ProjectFile.packageExtension.count + 1))
    }

    /// Whether a name is one that a recording was given when it was made: a word, the day and
    /// the time, and a number if there were two in that second.
    static func isDated(_ name: String) -> Bool {
        name.wholeMatch(of: /\S+ \d{4}-\d{2}-\d{2} at \d{2}\.\d{2}\.\d{2}( \d+)?/) != nil
    }

    /// A file's name for a sentence on one or two lines. A long one keeps both ends.
    static func short(_ file: String, longest: Int = 44) -> String {
        let end = longest * 2 / 5
        return file.count > longest ? "\(file.prefix(longest - 1 - end))…\(file.suffix(end))" : file
    }

    /// The name for an MP4 of the recording. A name set in Finder can hold anything.
    static func forMP4(of name: String, recordedAt date: Date, calendar: Calendar = .current) -> String {
        finished(name, longest: longestFile) ?? dated(date, calendar: calendar)
    }

    /// What takes a scalar's place, if anything does.
    private static func kept(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        switch scalar {
        case "/", ":": return "-"
        // These two join letters and emoji, and the tags spell out flags such as Scotland's.
        case "\u{200C}", "\u{200D}", "\u{E0020}"..."\u{E007F}": return scalar
        default: break
        }
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator: return " "
        // Nothing to see, but some turn the text after them around, so that a name can be
        // read as another.
        case .format: return nil
        default: return scalar
        }
    }

    /// Without spaces at the ends, dots at the start and a typed extension, and with one space
    /// where there were several.
    private static func trimmed(_ name: String) -> String {
        let space: Unicode.Scalar = " "
        var scalars = Array(name.unicodeScalars.split(separator: space).joined(separator: [space]))
        for typed in [".mp4"] + ProjectFile.readableExtensions.map({ "." + $0 })
        where String(String.UnicodeScalarView(scalars.suffix(typed.utf8.count))).lowercased() == typed {
            scalars.removeLast(typed.utf8.count)
        }
        return String(String.UnicodeScalarView(scalars.drop { $0 == "." }))
    }

    /// Cut between characters, never inside one.
    private static func cut(_ name: String, to limit: Int) -> String {
        guard name.utf8.count > limit else { return name }
        var (kept, bytes) = ("", 0)
        for character in name {
            bytes += character.utf8.count
            guard bytes <= limit else { break }
            kept.append(character)
        }
        guard kept.isEmpty, limit == longest || limit == longestFile else { return kept }
        // One character of endless accents.
        return String(String.UnicodeScalarView(name.unicodeScalars.prefix(limit / 4)))
    }
}

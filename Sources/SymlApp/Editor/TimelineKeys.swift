/// The timeline's keys from the spec. Like the preview's, they work whenever the editor
/// window is in front and nothing focused takes the key first.
enum TimelineKey: Equatable, Sendable {
    case up, down, markStart, markEnd, cut, addZoom, delete, trimStart, trimEnd, escape

    /// The arrows, ⌫ and Esc go by where the key is on a Mac keyboard. I, O, C, A and the
    /// brackets go by what the key types, so they follow the keyboard layout. Where the
    /// brackets need ⌥ (German, Swiss, Nordic, French, Italian, Spanish layouts), the two
    /// keys right of P stand in for them, as on a US keyboard: there those keys type a
    /// letter such as ü or å, an accent (^ or ` as a dead key), + or $. Where they type
    /// ASCII marks of their own, as / and = on Dvorak, the layout has the brackets
    /// elsewhere and they stay as they are. On layouts without Latin letters (Cyrillic,
    /// Greek), I, O, C and A go by where they are on a US keyboard.
    init?(keyCode: UInt16, characters: String?) {
        switch keyCode {
        case 126: self = .up
        case 125: self = .down
        case 51, 117: self = .delete
        case 53: self = .escape
        default:
            switch characters?.lowercased() {
            case "i": self = .markStart
            case "o": self = .markEnd
            case "c": self = .cut
            case "a": self = .addZoom
            case "[": self = .trimStart
            case "]": self = .trimEnd
            default:
                guard Self.standsInForKey(characters) else { return nil }
                switch keyCode {
                case 34: self = .markStart
                case 31: self = .markEnd
                case 8: self = .cut
                case 0: self = .addZoom
                case 33: self = .trimStart
                case 30: self = .trimEnd
                default: return nil
                }
            }
        }
    }

    /// Whether a key typing `characters` takes the place of one the layout lacks: a dead
    /// key types nothing or its accent, and the rest are letters or marks outside ASCII,
    /// + or $.
    static func standsInForKey(_ characters: String?) -> Bool {
        guard let characters, !characters.isEmpty else { return true }
        return ["+", "$", "^", "`"].contains(characters) || !characters.unicodeScalars.allSatisfy(\.isASCII)
    }
}

extension TimelineModel {
    /// Does what `key` asks: ↑ and ↓ go to the previous or next line or handle, I and O
    /// mark at the playhead, C cuts the mark or else at the playhead, A zooms in on the
    /// same, ⌫ takes away what is selected, `[` and `]` trim to the playhead, Esc lets go of
    /// the selection. Returns false for Esc with nothing selected, so the key goes on as
    /// usual.
    func press(_ key: TimelineKey) -> Bool {
        switch key {
        case .up: stepToStop(forward: false)
        case .down: stepToStop(forward: true)
        case .markStart: markAtPlayhead(.start)
        case .markEnd: markAtPlayhead(.end)
        case .cut: cut()
        case .addZoom: addZoom()
        case .delete: delete()
        case .trimStart: trimToPlayhead(.start)
        case .trimEnd: trimToPlayhead(.end)
        case .escape:
            guard selection != nil else { return false }
            clearSelection()
        }
        return true
    }
}

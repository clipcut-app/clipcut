import Foundation

/// The preview's keys from the spec. They work whenever the editor window is in front and
/// nothing focused takes the key first: a focused slider keeps its arrows, a focused
/// button its Space.
enum PreviewKey: Equatable, Sendable {
    case space, left, right, home, end

    /// The key on a Mac keyboard with this virtual key code. Fn with ← or → arrives as
    /// Home or End.
    init?(keyCode: UInt16) {
        switch keyCode {
        case 49: self = .space
        case 123: self = .left
        case 124: self = .right
        case 115: self = .home
        case 119: self = .end
        default: return nil
        }
    }
}

extension PreviewPlayback {
    /// Does what `key` asks: Space plays or pauses, ← and → move one frame (one second
    /// with Shift), Home and End go to the start and the last frame. Returns false for a
    /// combination the spec gives no meaning, so the key goes on as usual.
    func press(_ key: PreviewKey, shift: Bool, clock: Double) -> Bool {
        switch (key, shift) {
        case (.space, false): togglePlay(clock: clock)
        case (.left, false): step(frames: -1)
        case (.right, false): step(frames: 1)
        case (.left, true): step(seconds: -1)
        case (.right, true): step(seconds: 1)
        case (.home, false): toStart()
        case (.end, false): toEnd()
        default: return false
        }
        return true
    }
}

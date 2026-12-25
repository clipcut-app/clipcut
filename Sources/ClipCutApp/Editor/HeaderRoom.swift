import CoreGraphics

/// The room at the header's far end, for Save MP4, the save row or the question about closing.
/// It goes from one width to the next as they change, so it has to know each width beforehand.
struct HeaderRoom: Equatable {
    enum Part: Hashable {
        case button
        case row
        case question(MP4Saver.CloseQuestion)
    }

    /// A part as it is laid out. The save row gets narrower as Stop goes, and has it again in
    /// the next save.
    struct Layout: Hashable {
        let part: Part
        var hasStop = false
    }

    /// Nil until the first part has been measured.
    private(set) var width: CGFloat?
    private var part: Part?
    private var widths: [Layout: CGFloat] = [:]

    /// A part comes in. If it was never laid out like this, its room is made once it has been
    /// measured. Returns whether the change slides.
    mutating func show(_ layout: Layout) -> Bool {
        guard part != layout.part, let width = widths[layout] else { return false }
        return make(width, for: layout.part)
    }

    /// A part was measured while `shown` is the one that is in, or coming in. Returns whether
    /// the change slides.
    mutating func measured(_ width: CGFloat, for layout: Layout, shown: Part) -> Bool {
        widths[layout] = width
        guard layout.part == shown else { return false }
        return make(width, for: shown)
    }

    private mutating func make(_ width: CGFloat, for part: Part) -> Bool {
        // Nothing fades as Stop goes, so nothing slides. The file chip comes back with Save MP4
        // and only fades in, so it gets its room at once.
        let slides = self.width != nil && self.part != part && part != .button
        self.part = part
        self.width = width
        return slides
    }
}

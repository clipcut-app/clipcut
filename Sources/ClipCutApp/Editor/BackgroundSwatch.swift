import ClipCutCore

/// The six backgrounds the inspector offers.
enum BackgroundSwatch: Int, CaseIterable, Sendable {
    case leader, acetate, bench, rust, stock, slate

    var name: String {
        switch self {
        case .leader: "Leader"
        case .acetate: "Acetate"
        case .bench: "Bench"
        case .rust: "Rust"
        case .stock: "Stock"
        case .slate: "Slate"
        }
    }

    var color: RGBAColor {
        switch self {
        case .leader: RGBAColor(red: 0x4A, green: 0x52, blue: 0x33)
        case .acetate: RGBAColor(red: 0xEB, green: 0xE6, blue: 0xD3)
        case .bench: RGBAColor(red: 0x1E, green: 0x20, blue: 0x17)
        case .rust: RGBAColor(red: 0x8A, green: 0x3B, blue: 0x22)
        case .stock: RGBAColor(red: 0xC9, green: 0xB9, blue: 0x8A)
        case .slate: RGBAColor(red: 0x3C, green: 0x4A, blue: 0x52)
        }
    }

    /// The swatch `background` came from. Nil for a colour or gradient set outside the app.
    init?(_ background: Background) {
        guard case .solid(let color) = background, let match = Self.allCases.first(where: { $0.color == color })
        else { return nil }
        self = match
    }

    /// The swatch an arrow key goes to from `current`, round the ends. With none chosen
    /// it is the first or the last.
    static func next(from current: BackgroundSwatch?, forward: Bool) -> BackgroundSwatch {
        let all = allCases
        guard let current else { return forward ? .leader : .slate }
        return all[(current.rawValue + (forward ? 1 : all.count - 1)) % all.count]
    }
}

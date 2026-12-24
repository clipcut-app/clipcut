import AppKit
import ClipCutDesign

/// A sentence that names a folder, on one line of limited width. Only the folder is ever
/// shortened.
struct FittedSentence: Equatable {
    let text: String
    /// The folder's whole name, for a tooltip, when `text` has it shortened.
    private(set) var tooltip: String?

    /// `sentence` is given what writes a folder's name, and returns the words with it.
    init(
        _ sentence: @escaping ((SaveFolderName) -> String) -> String, in room: CGFloat, style: TypeStyle
    ) {
        let attributes = Self.attributes(for: style)
        var shortened: String?
        text = sentence { folder in
            let name = folder.shortened { name in Self.width(of: sentence { _ in name }, attributes) <= room }
            if name != folder.full { shortened = folder.full }
            return name
        }
        tooltip = shortened
    }

    /// The width of one line, as SwiftUI sets it in the same style.
    static func width(of text: String, style: TypeStyle) -> CGFloat {
        width(of: text, attributes(for: style))
    }

    /// A folder's own name, cut in the middle past `room`.
    static func name(of folder: URL, in room: CGFloat, style: TypeStyle) -> String {
        let attributes = attributes(for: style)
        return SaveFolderName.cut(folder.lastPathComponent) { width(of: $0, attributes) <= room }
    }

    private static func width(of text: String, _ attributes: [NSAttributedString.Key: Any]) -> CGFloat {
        NSAttributedString(string: text, attributes: attributes).size().width.rounded(.up)
    }

    private static func attributes(for style: TypeStyle) -> [NSAttributedString.Key: Any] {
        [.font: DesignFonts.appKitFont(for: style), .kern: style.tracking]
    }
}

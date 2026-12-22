import Foundation

/// What the header's file chip says about the last MP4 saved from this window.
struct FileChip: Equatable {
    var file: MP4Saver.Saved
    /// The recording has been edited since, so the file is no longer what the window shows.
    var isBeforeLastEdit: Bool

    var name: String { file.fileName }

    /// `9.8 MB`, or `9.8 MB · before last edit`.
    var detail: String {
        let size = MP4Saver.size(Int64(file.bytes))
        return isBeforeLastEdit ? "\(size) · before last edit" : size
    }

    static let tooltip = "Drag the file out, or click to show it in Finder."

    /// What VoiceOver reads: the file, its size, and what can be done with it.
    var spoken: String {
        let about = "\(name), \(Self.spokenSize(Int64(file.bytes)))" + (isBeforeLastEdit ? ", before last edit" : "")
        return "\(about). Press to show in Finder. Command C copies the file."
    }

    /// A size as it is said: `9.8 megabytes`, `1 kilobyte`.
    static func spokenSize(_ bytes: Int64) -> String {
        let parts = MP4Saver.size(bytes).split(separator: " ")
        guard let number = parts.first, let short = parts.last else { return "" }
        let units = ["KB": "kilobyte", "MB": "megabyte", "GB": "gigabyte"]
        guard let unit = units[String(short)] else { return String(number) }
        return "\(number) \(unit)\(number == "1" ? "" : "s")"
    }
}

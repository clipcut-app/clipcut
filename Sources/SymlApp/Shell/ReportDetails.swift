import AppKit

/// Where a report goes. The addresses are here and nowhere else in the code.
enum ReportRoute {
    static let repository = "https://github.com/syml-app/syml"
    /// The bug form, in `.github/ISSUE_TEMPLATE`.
    static let form = "bug.yml"
    static let address = "divot.cliched-65@icloud.com"
}

/// What a report says about Syml and this Mac. The window shows all of it, and nothing else
/// goes with a report. It holds no name of a display, a folder, a computer or a person.
struct ReportDetails: Equatable, Sendable {
    struct Display: Equatable, Sendable {
        var width: Int
        var height: Int
        /// Pixels to a point.
        var scale: Double
        /// Nil when macOS doesn't say.
        var framesPerSecond: Int?

        /// `3456 × 2234 at 2×, 120 Hz`
        var text: String {
            let times = scale == scale.rounded() ? "\(Int(scale))" : String(format: "%.1f", scale)
            return "\(width) × \(height) at \(times)×" + (framesPerSecond.map { ", \($0) Hz" } ?? "")
        }
    }

    /// `1.0 (214)`
    var version: String
    /// `26.2 (25C56)`
    var system: String
    /// `Mac15,7, Apple M3 Pro`
    var mac: String
    var displays: [Display]
    /// The last one since Syml opened, if there was any.
    var lastError: ReportedError?

    private var error: String { lastError?.sentence ?? "None" }

    /// One detail, as the window lists it.
    struct Row: Equatable, Identifiable {
        var name: String
        var lines: [String]
        var id: String { name }

        /// As VoiceOver reads it.
        var spoken: String { ([name] + lines).joined(separator: ", ") }
    }

    var rows: [Row] {
        [
            Row(name: "Syml", lines: [version]),
            Row(name: "macOS", lines: [system]),
            Row(name: "Mac", lines: [mac]),
            Row(name: "Displays", lines: displays.isEmpty ? ["None"] : displays.map(\.text)),
            Row(name: "Last error", lines: [error]),
        ]
    }

    /// For the clipboard and an email, a line for each detail.
    var text: String {
        let displays = displays.isEmpty ? "None" : displays.map(\.text).joined(separator: "; ")
        return ["Syml \(version)", "macOS \(system)", mac, "Displays: \(displays)", "Last error: \(error)"]
            .joined(separator: "\n")
    }

    /// What the link fills in on the bug form, by the ids of its fields.
    var fields: [(id: String, value: String)] {
        [
            ("version", version), ("macos", "\(system), \(mac)"),
            ("displays", displays.map(\.text).joined(separator: "\n")), ("last-error", error),
        ]
    }

    /// The bug form with the details filled in. GitHub gets them as the page opens.
    var form: URL? {
        let query = [("template", ReportRoute.form)] + fields.map { ($0.id, $0.value) }
        return URL(string: "\(ReportRoute.repository)/issues/new?\(Self.query(query))")
    }

    /// An email to write in, with the details under two questions.
    var email: URL? {
        let body = "What happened:\n\n\nSteps to make it happen again, if you can:\n\n\n\(text)"
        let query = [("subject", "Problem with Syml"), ("body", body.replacing("\n", with: "\r\n"))]
        return URL(string: "mailto:\(ReportRoute.address)?\(Self.query(query))")
    }

    private static func query(_ items: [(String, String)]) -> String {
        items.map { "\(encoded($0.0))=\(encoded($0.1))" }.joined(separator: "&")
    }

    /// Everything but letters and digits is encoded, so that no value can end its field: a plus
    /// would be read as a space, and an ampersand as the next field.
    private static func encoded(_ text: String) -> String {
        text.utf8.map { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                String(UnicodeScalar(byte))
            default: String(format: "%%%02X", byte)
            }
        }.joined()
    }
}

extension ReportDetails {
    /// Read now: displays come and go.
    @MainActor static func ofThisMac(lastError: ReportedError?) -> ReportDetails {
        let info = Bundle.main.infoDictionary
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let patch = system.patchVersion == 0 ? "" : ".\(system.patchVersion)"
        return ReportDetails(
            version: version(
                info?["CFBundleShortVersionString"] as? String, build: info?["CFBundleVersion"] as? String),
            system: version(
                "\(system.majorVersion).\(system.minorVersion)\(patch)", build: value(of: "kern.osversion")),
            mac: [value(of: "hw.model"), value(of: "machdep.cpu.brand_string")].compactMap(\.self)
                .joined(separator: ", "),
            displays: NSScreen.screens.map { screen in
                let pixels = screen.convertRectToBacking(screen.frame).size
                let rate = screen.maximumFramesPerSecond
                return Display(
                    width: Int(pixels.width.rounded()), height: Int(pixels.height.rounded()),
                    scale: screen.backingScaleFactor, framesPerSecond: rate > 0 ? rate : nil)
            }, lastError: lastError)
    }

    /// `1.0 (214)`, and the number alone when the build has the same one, as in a release.
    static func version(_ number: String?, build: String?) -> String {
        guard let number else { return "unknown" }
        guard let build, build != number else { return number }
        return "\(number) (\(build))"
    }

    /// What the kernel says of this Mac under a name, such as its model. Only the names above
    /// are asked for: others hold the computer's name.
    private static func value(of name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

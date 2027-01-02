import AppKit
import Observation

/// What the Report a problem window shows, and its three buttons. Syml sends nothing itself: a
/// press opens the browser or the mail app, or copies.
@MainActor @Observable
final class ReportModel {
    /// No app opened for a press.
    enum Failure: Equatable {
        case browser, mail

        var sentence: String {
            switch self {
            case .browser: "Could not open your browser. Copy the details and use the address below."
            case .mail: "Could not open a mail app. Copy the details and write to the address below."
            }
        }
    }

    /// What the window asks of macOS. Tests replace it.
    struct System {
        var details: @MainActor () -> ReportDetails
        var copy: @MainActor (String) -> Void = { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        /// Opens a link in the app for it. False when there is none, or it doesn't open.
        var open: @MainActor (URL) async -> Bool = { await ReportModel.open($0) }
    }

    /// What is shown is what is handed over, so it is read only as the window is asked for and
    /// as the last error changes.
    private(set) var details: ReportDetails
    /// Until the window closes, or has other details.
    private(set) var isCopied = false
    private(set) var failure: Failure?
    @ObservationIgnored private let system: System
    /// The last press, until the window closes. Only that one may still say that nothing opened.
    @ObservationIgnored private var press = 0

    init(system: System) {
        self.system = system
        details = system.details()
    }

    func refresh() {
        let new = system.details()
        guard new != details else { return }
        details = new
        isCopied = false
    }

    func copy() {
        system.copy(details.text)
        isCopied = true
    }

    func openGitHub() async { await hand(details.form, or: .browser) }

    func writeEmail() async { await hand(details.email, or: .mail) }

    func closed() {
        isCopied = false
        failure = nil
        press += 1
    }

    private func hand(_ link: URL?, or failure: Failure) async {
        self.failure = nil
        press += 1
        let own = press
        var isOpened = false
        if let link { isOpened = await system.open(link) }
        if !isOpened, press == own { self.failure = failure }
    }

    private static func open(_ link: URL) async -> Bool {
        // Asked first: for a link that no app opens, macOS shows an alert of its own.
        guard NSWorkspace.shared.urlForApplication(toOpen: link) != nil else { return false }
        return await withCheckedContinuation { opened in
            NSWorkspace.shared.open(link, configuration: NSWorkspace.OpenConfiguration()) { @Sendable _, error in
                opened.resume(returning: error == nil)
            }
        }
    }
}

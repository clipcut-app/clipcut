import AppKit

/// Keeps ClipCut to one running copy. macOS opens a second one when there are two ClipCut
/// apps on the disk, or with `open -n`.
///
/// Its screen capture service can't tell two copies of an app apart. When both ask it for
/// anything, a recording under way stops, or films the windows it was told to leave out.
/// So the copy that was opened last must not use it at all.
@MainActor enum OtherCopy {
    /// What decides which of two copies was opened first.
    struct Launch: Equatable {
        var processID: pid_t
        /// `nil` for an app started without Launch Services, as from a terminal.
        var date: Date?

        /// Both copies ask this about each other and must get opposite answers, or two
        /// opened at once would both quit, or both stay.
        func cameBefore(_ other: Launch) -> Bool {
            if let date, let otherDate = other.date, date != otherDate { return date < otherDate }
            return processID < other.processID
        }
    }

    /// The copy of ClipCut that was already open when this one started, if there is one.
    static var openedFirst: NSRunningApplication? {
        guard let name = Bundle.main.bundleIdentifier else { return nil }
        let own = Launch(NSRunningApplication.current)
        return NSRunningApplication.runningApplications(withBundleIdentifier: name).first {
            $0.processIdentifier != own.processID && !$0.isTerminated && Launch($0).cameBefore(own)
        }
    }

    /// Brings `first` to the front, as opening it from the Dock would, and gives it the
    /// recordings this copy was asked to open.
    static func handOver(_ recordings: [URL], to first: NSRunningApplication) async {
        if let app = first.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            if recordings.isEmpty {
                _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
            } else {
                _ = try? await NSWorkspace.shared.open(
                    recordings, withApplicationAt: app, configuration: configuration)
            }
        }
        NSApp.yieldActivation(to: first)
        first.activate(from: .current)
    }
}

extension OtherCopy.Launch {
    init(_ app: NSRunningApplication) {
        self.init(processID: app.processIdentifier, date: app.launchDate)
    }
}

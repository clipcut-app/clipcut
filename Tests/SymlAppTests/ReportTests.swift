import AppKit
import Foundation
import SymlCapture
import SymlDesign
import Testing

@testable import SymlApp

/// Report a problem: what a report says, where its buttons lead, and the window.
@MainActor @Suite struct ReportTests {
    /// Stands in for macOS: what this Mac is, the clipboard and the apps that open links.
    @MainActor final class Mac {
        var details: ReportDetails
        var copied: [String] = []
        var opened: [URL] = []
        var opens = true
        /// Runs while a link is being opened.
        var meanwhile: () -> Void = {}

        init(_ details: ReportDetails) { self.details = details }

        var system: ReportModel.System {
            ReportModel.System(
                details: { self.details }, copy: { self.copied.append($0) },
                open: {
                    self.opened.append($0)
                    self.meanwhile()
                    return self.opens
                })
        }
    }

    static let details = ReportDetails(
        version: "1.0 (214)", system: "26.2 (25C56)", mac: "Mac15,7, Apple M3 Pro",
        displays: [
            .init(width: 3456, height: 2234, scale: 2, framesPerSecond: 120),
            .init(width: 2560, height: 1440, scale: 1, framesPerSecond: 100),
        ], lastError: .encoderFailed)

    let mac = Mac(details)

    /// A file at the top of the repository or under it.
    static func file(_ path: String) throws -> String {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    static func items(of link: URL?) throws -> [String: String] {
        let link = try #require(link)
        let parts = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
        let items = try #require(parts.queryItems).map { ($0.name, $0.value ?? "") }
        return try #require(Set(items.map(\.0)).count == items.count ? Dictionary(uniqueKeysWithValues: items) : nil)
    }

    // MARK: What it says

    @Test func theWindowListsEachDetail() {
        #expect(
            Self.details.rows.map(\.spoken) == [
                "Syml, 1.0 (214)", "macOS, 26.2 (25C56)", "Mac, Mac15,7, Apple M3 Pro",
                "Displays, 3456 × 2234 at 2×, 120 Hz, 2560 × 1440 at 1×, 100 Hz",
                "Last error, Save stopped: the video could not be encoded.",
            ])
        var none = Self.details
        none.displays = []
        none.lastError = nil
        #expect(none.rows.suffix(2).map(\.lines) == [["None"], ["None"]])
        #expect(none.text.hasSuffix("Displays: None\nLast error: None"))
        #expect(ReportDetails.Display(width: 800, height: 600, scale: 1.5).text == "800 × 600 at 1.5×")
    }

    @Test func aBuildWithTheVersionsOwnNumberIsLeftOut() {
        #expect(ReportDetails.version("0.3.0", build: "0.3.0") == "0.3.0")
        #expect(ReportDetails.version("0.0.0", build: "1") == "0.0.0 (1)")
        #expect(ReportDetails.version("26.2", build: nil) == "26.2")
        #expect(ReportDetails.version(nil, build: "1") == "unknown")
    }

    @Test func thisMacIsDescribedWithoutNames() {
        _ = NSApplication.shared
        let details = ReportDetails.ofThisMac(lastError: nil)
        print("QA report: \(details.text)")
        #expect(details.system.wholeMatch(of: /\d+\.\d+(\.\d+)? \(\w+\)/) != nil)
        // The model and the chip.
        #expect(details.mac.contains(", "))
        #expect(details.displays.count == NSScreen.screens.count)
        #expect(details.displays.allSatisfy { $0.width > 0 && $0.height > 0 })
        // Asked of the kernel: `ProcessInfo.hostName` can wait for the network.
        var host = [CChar](repeating: 0, count: 256)
        gethostname(&host, host.count - 1)
        let computer = String(decoding: host.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        let names = NSScreen.screens.map(\.localizedName) + [computer, NSFullUserName()]
        for name in names where !name.isEmpty {
            #expect(!details.text.localizedCaseInsensitiveContains(name), "\(name)")
        }
    }

    // MARK: The form

    @Test func theFormOpensWithTheDetailsFilledIn() throws {
        let link = try #require(Self.details.form)
        #expect(link.absoluteString.hasPrefix("https://github.com/syml-app/syml/issues/new?template=bug.yml&"))
        #expect(
            try Self.items(of: link) == [
                "template": "bug.yml", "version": "1.0 (214)", "macos": "26.2 (25C56), Mac15,7, Apple M3 Pro",
                "displays": "3456 × 2234 at 2×, 120 Hz\n2560 × 1440 at 1×, 100 Hz",
                "last-error": "Save stopped: the video could not be encoded.",
            ])
    }

    /// No value can end its field or start another.
    @Test func whatIsInAValueStaysInIt() throws {
        var details = Self.details
        details.version = "1.0+2&title=x#y%41 ?=;é"
        for link in [details.form, details.email] {
            let text = try #require(link?.absoluteString)
            #expect(!text.contains("+") && !text.contains("#") && !text.contains("title=x") && !text.contains(" "))
        }
        #expect(try Self.items(of: details.form)["version"] == details.version)
        #expect(try Self.items(of: details.email)["body"]?.contains("Syml \(details.version)\r\n") == true)
    }

    /// A field that was renamed would stay empty, and nobody would notice.
    @Test func theFormHasEveryFieldTheLinkFillsIn() throws {
        let form = try Self.file(".github/ISSUE_TEMPLATE/\(ReportRoute.form)")
        let fields = form.components(separatedBy: "  - type: ").dropFirst().compactMap { field in
            field.firstMatch(of: /\n    id: ([\w-]+)\n/).map {
                (id: String($0.1), isNeeded: field.contains("required: true"))
            }
        }
        let filled = Self.details.fields.map(\.id)
        #expect(Set(filled).isSubset(of: fields.map(\.id)), "\(fields.map(\.id))")
        // Besides those, a person has to write only what happened.
        #expect(fields.filter { $0.isNeeded && !filled.contains($0.id) }.map(\.id) == ["what"])
        #expect(form.contains("**This is public.**"))
        #expect(form.contains("\(ReportRoute.repository)/security/advisories/new"))
    }

    // MARK: The email

    @Test func theEmailAsksTwoQuestionsAndHasTheDetails() throws {
        let link = try #require(Self.details.email)
        #expect(link.absoluteString.hasPrefix("mailto:divot.cliched-65@icloud.com?subject=Problem%20with%20Syml&body="))
        let body = try #require(try Self.items(of: link)["body"])
        #expect(
            body
                == """
                What happened:


                Steps to make it happen again, if you can:


                Syml 1.0 (214)
                macOS 26.2 (25C56)
                Mac15,7, Apple M3 Pro
                Displays: 3456 × 2234 at 2×, 120 Hz; 2560 × 1440 at 1×, 100 Hz
                Last error: Save stopped: the video could not be encoded.
                """.replacing("\n", with: "\r\n"))
        // The address people have for other reports.
        #expect(try Self.file("CODE_OF_CONDUCT.md").contains(ReportRoute.address))
    }

    // MARK: The buttons

    @Test func copySaysSoUntilTheWindowClosesOrTheDetailsChange() {
        let model = ReportModel(system: mac.system)
        model.copy()
        #expect(mac.copied == [Self.details.text])
        #expect(model.isCopied)
        model.refresh()
        #expect(model.isCopied)
        mac.details.displays.removeLast()
        // What is copied is what is shown.
        #expect(model.details == Self.details)
        model.refresh()
        #expect(model.details == mac.details)
        #expect(!model.isCopied)
        model.copy()
        model.closed()
        #expect(!model.isCopied)
        #expect(mac.opened.isEmpty)
    }

    @Test func aButtonThatOpensNothingSaysWhatToDo() async {
        let model = ReportModel(system: mac.system)
        #expect(mac.opened.isEmpty)
        mac.opens = false
        await model.openGitHub()
        #expect(
            model.failure?.sentence == "Could not open your browser. Copy the details and use the address below.")
        await model.writeEmail()
        #expect(
            model.failure?.sentence == "Could not open a mail app. Copy the details and write to the address below.")
        #expect(mac.opened == [Self.details.form, Self.details.email])
        mac.opens = true
        await model.openGitHub()
        #expect(model.failure == nil)
        mac.opens = false
        await model.writeEmail()
        model.closed()
        #expect(model.failure == nil)
        // A mail app that takes a while to fail, and the window closes before that.
        mac.meanwhile = { model.closed() }
        await model.writeEmail()
        #expect(model.failure == nil)
    }

    // MARK: The window

    /// The window is made but never put on screen.
    @Test func theWindowGrowsDownwardToSayThatNothingOpened() async throws {
        _ = NSApplication.shared
        @MainActor final class Made { var window: NSWindow? }
        let made = Made()
        let watcher = NotificationCenter.default.addObserver(
            forName: OwnWindowSharing.windowWasMade, object: nil, queue: nil
        ) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { if window?.title == "Report a problem" { made.window = window } }
        }
        defer { NotificationCenter.default.removeObserver(watcher) }
        let report = ReportWindowController(model: ReportModel(system: mac.system))
        let window = report.makeWindow()
        #expect(made.window === window, "left out of recordings")
        #expect(!window.styleMask.contains(.resizable))
        let before = window.frame
        let content = window.contentRect(forFrameRect: before)
        #expect(content.width == 560)
        // 24, Copy, 16, five details with two displays, 16, a line, 24, and two rows of about 99 and 121.
        #expect((455...505).contains(content.height), "\(content.height)")
        try keep(window, as: "report")

        mac.opens = false
        await report.model.openGitHub()
        for _ in 0..<100 where window.frame.height == before.height {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        // No more than the room that is kept clear of the toolbar.
        #expect((18...44).contains(window.frame.height - before.height), "\(window.frame) after \(before)")
        #expect(window.frame.maxY == before.maxY)
        try keep(window, as: "report-no-browser")
    }

    /// An error comes while the window is open, and its sentence takes two lines.
    @Test func theWindowGrowsForALongError() async throws {
        _ = NSApplication.shared
        mac.details.lastError = nil
        let report = ReportWindowController(model: ReportModel(system: mac.system))
        let window = report.makeWindow()
        let before = window.frame
        mac.details.lastError = .recordingUnreadable
        report.model.refresh()
        for _ in 0..<100 where window.frame.height == before.height {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect((12...24).contains(window.frame.height - before.height), "\(window.frame) after \(before)")
        #expect(window.frame.maxY == before.maxY)
        try keep(window, as: "report-long-error")
    }

    /// Return does nothing until a button has the keyboard, and the address is not typed in.
    @Test func theAddressCanBeSelectedAndNothingIsADefaultButton() throws {
        _ = NSApplication.shared
        let window = ReportWindowController(model: ReportModel(system: mac.system)).makeWindow()
        func views(in view: NSView?) -> [NSView] { view.map { [$0] + $0.subviews.flatMap { views(in: $0) } } ?? [] }
        window.contentView?.layoutSubtreeIfNeeded()
        let fields = views(in: window.contentView).compactMap { $0 as? NSTextField }
        let address = try #require(fields.first { $0.stringValue == ReportRoute.address })
        #expect(address.isSelectable && !address.isEditable)
        #expect(window.defaultButtonCell == nil)
    }

    /// Puts a picture of the window where CI keeps the frames that differ from their golden ones.
    func keep(_ window: NSWindow, as name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["SYML_GOLDEN_FAILURES"] else { return }
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        let folder = URL(filePath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(picture.representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).actual.png"))
    }
}

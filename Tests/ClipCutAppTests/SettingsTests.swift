import AppKit
import ClipCutCapture
import ClipCutDesign
import Foundation
import Testing

@testable import ClipCutApp

/// The Settings window and what it shows, with folders on the real file system. The window
/// is made but never put on screen.
@MainActor final class SettingsTests {
    let root: URL
    let standard: URL
    let clips: URL
    let defaults: UserDefaults
    let suite = "SettingsTests-\(UUID().uuidString)"
    let settings: SettingsWindowController
    var model: SettingsModel { settings.model }

    init() throws {
        _ = NSApplication.shared
        // Without links in the path, as a resolved bookmark gives it.
        let temporary = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(temporary) }
        root = URL(filePath: String(cString: temporary)).appending(path: suite, directoryHint: .isDirectory)
        standard = root.appending(path: "Movies/ClipCut", directoryHint: .isDirectory)
        clips = root.appending(path: "Clips", directoryHint: .isDirectory)
        defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        let folder = SaveFolder(
            standard: standard, defaults: defaults, bookmarks: .files(creating: [], resolving: []),
            limit: SaveFolderTests.noLimit)
        settings = SettingsWindowController(model: SettingsModel(folder: folder))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
        UserDefaults().removePersistentDomain(forName: suite)
    }

    @Test func showsTheFolderAndKeepsAnotherAtOnce() async throws {
        #expect(!model.isChosen)
        #expect(model.folder.full == standard.path)
        #expect(
            model.note.sentence(naming: \.full)
                == "Saved MP4s go here too. Recordings you already have stay where they are.")

        try await model.choose(clips)
        #expect(model.isChosen)
        #expect(!model.isMissing)
        #expect(model.folder.full == clips.path)
        #expect(model.folderInUse.path == clips.path)
        // As after a relaunch.
        #expect(SaveFolder(standard: standard, defaults: defaults).name.full == clips.path)

        model.reset()
        #expect(!model.isChosen)
        #expect(model.folderInUse == standard)
        #expect(!SaveFolder(standard: standard, defaults: defaults).isChosen)
    }

    @Test func aMissingFolderIsNamedAndStaysTheChoice() async throws {
        try await model.choose(clips)
        try FileManager.default.removeItem(at: clips)
        await model.refresh()
        #expect(model.isMissing)
        #expect(model.isChosen)
        #expect(model.folder.full == clips.path)
        #expect(model.folderInUse == standard)
        #expect(
            model.note.sentence { _ in "Archive/Clips" }
                == "Archive/Clips is not available. Recordings go to \(standard.path) until it is back.")

        try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
        await model.refresh()
        #expect(!model.isMissing)

        // Reset while it is missing.
        try FileManager.default.removeItem(at: clips)
        await model.refresh()
        model.reset()
        #expect(!model.isMissing)
        #expect(model.note.missing == nil)
    }

    @Test func aFolderThatAnswersLateIsNoLongerMissing() async throws {
        try await model.choose(clips)
        let answer = DispatchSemaphore(value: 0)
        var bookmarks = SaveFolderBookmarks.files(creating: [], resolving: [])
        let resolve = bookmarks.resolve
        bookmarks.resolve = {
            answer.wait()
            return try resolve($0)
        }
        // The limit passes at once, so only the late answer can put it right.
        let model = SettingsModel(
            folder: SaveFolder(standard: standard, defaults: defaults, bookmarks: bookmarks, limit: {}))
        await model.refresh()
        #expect(model.isMissing)
        answer.signal()
        for _ in 0..<1_000 where model.isMissing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isMissing)
        #expect(model.folderInUse.path == clips.path)
    }

    @Test func aRefusalWaitsForTheWindow() async throws {
        struct Refused: Error {}
        var bookmarks = SaveFolderBookmarks.files(creating: [], resolving: [])
        bookmarks.make = { _ in throw Refused() }
        let folder = SaveFolder(
            standard: standard, defaults: defaults, bookmarks: bookmarks, limit: SaveFolderTests.noLimit)
        let settings = SettingsWindowController(model: SettingsModel(folder: folder))
        settings.keep(clips)
        for _ in 0..<1_000 where settings.refused == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(settings.refused == clips)
        #expect(!settings.model.isChosen)
    }

    private static let plainIcon = NSImage(size: NSSize(width: 64, height: 64))

    @Test func aFolderThatMacOSWillNotKeepIsNamed() async throws {
        // An alert asks macOS for the app's icon as it is made, on the main thread. The first
        // answer can take over a minute on a CI Mac that has just started. An icon of that name
        // set before is used at once.
        _ = Self.plainIcon.setName(NSImage.applicationIconName)
        let archive = URL(filePath: "/Volumes/Archive/Clips", directoryHint: .isDirectory)
        let alert = settings.refusal(of: archive)
        #expect(alert.messageText == "Could not switch to Archive/Clips.")
        #expect(alert.informativeText.hasPrefix("Recordings still go to "))
        #expect(alert.informativeText.hasSuffix("ClipCut."))
        #expect(alert.buttons.map(\.title) == ["OK"])

        // The folder in use, also while the chosen one is missing.
        try await model.choose(clips)
        #expect(model.refusal(of: archive).detail.hasSuffix("Clips."))
        try FileManager.default.removeItem(at: clips)
        await model.refresh()
        #expect(model.refusal(of: archive).detail.hasSuffix("ClipCut."))

        let long = "/Volumes/Archive/2026/Clients/Northwind/Onboarding recordings for the spring release"
        #expect(model.refusal(of: URL(filePath: long)).message.hasPrefix("Could not switch to Archive/…/Onboarding"))
    }

    @Test func theWindowIsAsWideAsItsRowAndLeftOutOfRecordings() throws {
        @MainActor final class Made { var window: NSWindow? }
        let made = Made()
        let watcher = NotificationCenter.default.addObserver(
            forName: OwnWindowSharing.windowWasMade, object: nil, queue: nil
        ) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { if window?.title == "Settings" { made.window = window } }
        }
        defer { NotificationCenter.default.removeObserver(watcher) }
        let window = settings.makeWindow()
        #expect(made.window === window)
        #expect(window.title == "Settings")
        #expect(!window.styleMask.contains(.resizable))
        #expect(!window.styleMask.contains(.miniaturizable))
        let content = window.contentRect(forFrameRect: window.frame)
        #expect(content.width == 560)
        // 24, the label, 12, the folder, 12, one line, 24.
        #expect((130...160).contains(content.height), "\(content.height)")
    }

    @Test func aLongFolderIsShortenedAndTheWindowGrowsDownward() async throws {
        let deep = root.appending(
            path: "Clients/Northwind/Onboarding recordings for the spring release", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        // The app's own ~/Movies/ClipCut, only for its name. The one in `root` has a random
        // name, and the line under the folder wraps differently with each.
        let folder = SaveFolder(
            standard: CaptureEngine.moviesFolder, defaults: defaults,
            bookmarks: .files(creating: [], resolving: []), limit: SaveFolderTests.noLimit)
        let settings = SettingsWindowController(model: SettingsModel(folder: folder))
        let model = settings.model
        try await model.choose(deep)
        let path = SettingsView.path(of: model)
        #expect(path.text.contains("/…/"))
        #expect(path.tooltip == deep.path)

        let window = settings.makeWindow()
        let before = window.frame
        try FileManager.default.removeItem(at: deep)
        await model.refresh()
        #expect(model.isMissing)
        for _ in 0..<100 where window.frame.height == before.height {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.note.standard.full == "~/Movies/ClipCut")
        // The line takes a second row.
        #expect(window.frame.height - before.height == 16, "\(window.frame) after \(before)")
        #expect(window.frame.maxY == before.maxY)
        #expect(window.frame.width == before.width)
    }

    @Test func opensInTheMiddleOfItsDisplay() {
        #expect(
            SettingsWindowController.origin(
                of: CGSize(width: 560, height: 170), in: CGRect(x: 1440, y: 25, width: 1920, height: 1055))
                == CGPoint(x: 2120, y: 468))
    }
}

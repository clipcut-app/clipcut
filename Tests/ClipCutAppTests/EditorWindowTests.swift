import AppKit
import ClipCutCore
import Foundation
import Testing

@testable import ClipCutApp

@MainActor @Suite struct EditorWindowTests {
    let folder: URL
    let package: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("EditorWindowTests-\(UUID().uuidString)")
        package = folder.appendingPathComponent("Recording 2026-12-19 14.12.clipcut")
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(42_000))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try Data([0]).write(to: media.appendingPathComponent("screen.mov"))
    }

    @Test func opensAtTheDefaultSizeAndNeverSmallerThanTheMinimum() throws {
        let controller = EditorWindowController(model: EditorModel(try EditorPackage.open(package)))
        let window = controller.window
        #expect(window.contentRect(forFrameRect: window.frame).size == NSSize(width: 1440, height: 900))
        #expect(window.contentMinSize == NSSize(width: 1120, height: 760))
        #expect(window.titleVisibility == .hidden)
        #expect(window.styleMask.contains(.fullSizeContentView))
    }

    @Test func isNamedForTheRecording() throws {
        let window = EditorWindowController(model: EditorModel(try EditorPackage.open(package))).window
        #expect(window.title == "Recording 2026-12-19 14.12")
        #expect(window.accessibilityTitle() == "ClipCut editor, Recording 2026-12-19 14.12")
    }

    @Test func openingARecordingTwiceGivesOneWindow() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let first = try #require(windows.controller(for: package))
        defer { first.window.close() }

        let link = folder.appendingPathComponent("link.clipcut")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: package)
        await windows.open(link)
        #expect(windows.controller(for: link) === first)
    }

    @Test func closingTheWindowLetsTheRecordingOpenAgain() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        try #require(windows.controller(for: package)).window.close()
        #expect(windows.controller(for: package) == nil)
    }

    @Test func aRenamedRecordingIsStillTheOpenOne() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let first = try #require(windows.controller(for: package))
        defer { first.window.close() }

        let renamed = folder.appendingPathComponent("Renamed.clipcut")
        try FileManager.default.moveItem(at: package, to: renamed)
        await windows.open(renamed)
        #expect(windows.controller(for: renamed) === first)
    }

    @Test func quittingWaitsForTheSaveOfAWindowThatJustClosed() async throws {
        let windows = EditorWindows(showsWindows: false)
        await windows.open(package)
        let controller = try #require(windows.controller(for: package))
        try controller.model.apply(.setPadding(0))
        controller.window.close()
        await windows.saveAll()
        #expect(try ProjectFile.load(package: package) == controller.model.project)
    }
}

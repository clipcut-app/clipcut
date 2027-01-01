import AppKit
import ClipCutCore
import ClipCutDesign
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

/// The lines under the preview as they are drawn, in the smallest window and for a folder
/// with a long name, so that both wrap.
@MainActor @Suite(.movieTurn) struct StatusLineTests {
    struct DiskFull: Error {}

    static let folderName = SaveFolderName(
        full: "~/Movies/" + Array(repeating: "Recordings of the new sign up flow", count: 3).joined(separator: ", "))
    /// Where the preview's part of the window ends.
    static let stage = CGSize(width: 1120 - EditorView.inspectorWidth, height: 760 - EditorView.timelineHeight)

    let controller: EditorWindowController
    let fake = MP4SaverTests.FakeExport()

    init() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("StatusLineTests-\(UUID().uuidString)")
        let package = folder.appendingPathComponent("Recording 2026-12-19 14.12.clipcut")
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(2_000))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try await PreviewMovieTests.writeMovie(to: media.appendingPathComponent("screen.mov"))
        controller = EditorWindowController(
            model: EditorModel(
                try EditorPackage.open(package), autosave: ProjectAutosave(write: { _ in throw DiskFull() }, wait: {}),
                folderName: Self.folderName, exporting: fake.make(), savesTo: { .folder(folder, Self.folderName) }))
    }

    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    /// The window as it is drawn, and where the preview's picture is in it.
    func draw() throws -> (picture: NSBitmapImageRep, frame: NSRect) {
        controller.window.setContentSize(NSSize(width: 1120, height: 760))
        let view = try #require(controller.window.contentView)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
        view.layoutSubtreeIfNeeded()
        let preview = try #require(Self.preview(in: view))
        var frame = preview.convert(preview.bounds, to: view)
        if !view.isFlipped { frame.origin.y = view.bounds.height - frame.maxY }
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        return (picture, frame)
    }

    static func preview(in view: NSView) -> NSView? {
        if view is PreviewLayerView { return view }
        return view.subviews.lazy.compactMap { preview(in: $0) }.first
    }

    func color(_ picture: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> NSColor {
        let scale = picture.pixelsWide / Int(picture.size.width)
        return try #require(picture.colorAt(x: x * scale, y: y * scale))
    }

    func isSame(_ one: NSColor, _ other: NSColor) -> Bool {
        max(
            abs(one.redComponent - other.redComponent), abs(one.greenComponent - other.greenComponent),
            abs(one.blueComponent - other.blueComponent)) < 0.02
    }

    /// Whether anything is drawn on a row of the stage.
    func hasInk(_ picture: NSBitmapImageRep, row: Int) throws -> Bool {
        let ground = try color(picture, 2, row)
        return try (3..<Int(Self.stage.width) - 2).contains { try !isSame(color(picture, $0, row), ground) }
    }

    /// Puts pictures of the window where CI keeps the frames that differ from their golden ones.
    func keep(_ pictures: [String: NSBitmapImageRep]) throws {
        guard let path = ProcessInfo.processInfo.environment["CLIPCUT_GOLDEN_FAILURES"] else { return }
        let folder = URL(filePath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, picture) in pictures {
            let data = try #require(picture.representation(using: .png, properties: [:]))
            try data.write(to: folder.appending(path: "status-line-\(name).actual.png"))
        }
    }

    /// The zoom control, the full-screen button and the saved size take their part of the row in the smallest window.
    @Test func theLongestLinesFitBesideTheZoomControl() throws {
        let readout = FittedSentence.width(of: "1920 × 1080 · 60 FPS", style: Typography.mono)
        let controls = PreviewZoomControl.width + Spacing.s2 + FullScreenPreview.buttonWidth
        let room = Self.stage.width - 2 * Spacing.s6 - controls - readout - 3 * Spacing.s4
        func height(_ status: EditorStatus) throws -> Int {
            try Picture(
                of: StatusLine(status: status, besideZoom: true, retry: {}, showInFinder: {}).frame(width: room)
            ).height
        }
        let (long, movies) = (Self.folderName, SaveFolderName(full: "~/Movies/ClipCut"))
        let line = Int(Typography.label.lineHeight)
        for status in [
            EditorStatus.editsNotKept(folder: long), .waiting(folder: long), .cantWrite(folder: long),
            .savedElsewhere(skipped: long, folder: movies), .stalled, .cantRename,
            .keptMP4Name(file: String(repeating: "Signup bug ", count: 17) + ".mp4"),
            .keptMP4Name(file: String(repeating: "Signup_bug_", count: 17) + ".mp4"),
        ] {
            #expect(try height(status) <= 2 * line + 2, "\(status)")
        }
        // The two longest name both folders and what to do. They take a third line.
        for status in [
            EditorStatus.notSavedElsewhere(skipped: long, folder: movies, .diskFull(needed: "140 MB")),
            .notSavedElsewhere(skipped: long, folder: movies, .cantWrite),
        ] {
            #expect(try height(status) <= 3 * line + 2, "\(status)")
        }
    }

    @Test func twoWrappedLinesStayClearOfTheFrameAndTryAgainStaysPut() async throws {
        let model = controller.model
        try model.apply(.setPadding(0))
        await model.settle()
        #expect(controller.timeline.status == .editsNotKept(folder: Self.folderName))
        // The readout beside the line gets longer once the movie's frame rate is known, which
        // wraps the line at other words.
        _ = try draw()
        for _ in 0..<10_000 where model.recordingFramesPerSecond == 0 { try await Task.sleep(for: .milliseconds(1)) }
        try #require(model.recordingFramesPerSecond > 0)
        let alone = try draw()
        // The line wraps: with its margins it takes more than a row of 30 and 24 more.
        #expect(Self.stage.height - alone.frame.maxY > 54)

        model.saveMP4()
        #expect(controller.timeline.statusOfSave != nil)
        let saving = try draw()
        // A line that doesn't wrap takes a row of 30 and the 8 between the two.
        #expect(alone.frame.maxY - saving.frame.maxY > 38, "\(saving.frame) after \(alone.frame)")
        await settle()
        fake.end(.failure(.writeFailed("no")))
        await settle()
        #expect(controller.timeline.statusOfSave == .cantWrite(folder: Self.folderName))
        let failed = try draw()
        // As many lines as before, now with Show in Finder.
        #expect(failed.frame == saving.frame)

        for drawn in [alone, saving, failed] {
            // The frame has a hairline around it, then nothing for the rest of 8 pt.
            let edge = Int(drawn.frame.maxY.rounded(.up))
            for row in edge + 2..<edge + 7 {
                #expect(try !hasInk(drawn.picture, row: row), "row \(row), under \(drawn.frame)")
            }
            #expect(try (edge + 7..<Int(Self.stage.height)).contains { try hasInk(drawn.picture, row: $0) })
        }

        // The line about edits is drawn in the same place, with Try again.
        var (moved, area) = (0, NSRect.null)
        for row in Int(alone.frame.maxY.rounded(.up)) + 8..<Int(Self.stage.height) - 1 {
            for x in 2..<Int(Self.stage.width) - 2
            where try !isSame(color(alone.picture, x, row), color(failed.picture, x, row)) {
                moved += 1
                area = area.union(NSRect(x: x, y: row, width: 1, height: 1))
            }
        }
        #expect(moved == 0, "\(moved) points of the lower line changed, in \(area)")
        if moved > 0 { try keep(["alone": alone.picture, "failed": failed.picture]) }
    }
}

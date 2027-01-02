import AppKit
import ClipCutCore
import ClipCutDesign
import Foundation
import Testing

@testable import ClipCutApp

/// The editor's header as it is drawn, for a recording with a real movie.
@MainActor @Suite(.movieTurn) struct EditorHeaderTests {
    let folder: URL
    let controller: EditorWindowController
    let fake = MP4SaverTests.FakeExport()

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("EditorHeaderTests-\(UUID().uuidString)")
        let package = folder.appendingPathComponent(Self.package)
        let project = Project(
            recording: Recording(video: "media/screen.mov", pixelWidth: 1920, pixelHeight: 1080),
            duration: .milliseconds(2_000))
        try ProjectFile.save(project, package: package)
        let media = package.appendingPathComponent("media")
        try FileManager.default.createDirectory(at: media, withIntermediateDirectories: true)
        try await PreviewMovieTests.writeMovie(to: media.appendingPathComponent("screen.mov"))
        controller = try Self.controller(of: package, in: folder, fake)
    }

    static let package = "Recording 2026-12-19 14.12.clipcut"

    static func controller(
        of package: URL, in folder: URL, _ fake: MP4SaverTests.FakeExport
    ) throws -> EditorWindowController {
        EditorWindowController(
            model: EditorModel(
                try EditorPackage.open(package), exporting: fake.make(),
                savesTo: { .folder(folder, "~/Movies/ClipCut") }))
    }

    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func turnRunLoop(_ seconds: Double) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    func saveMP4(as name: String = "Recording 2026-12-19 14.12.mp4") async {
        controller.model.saveMP4()
        await settle()
        fake.end(.success(MP4SaverTests().saved(name)))
        await settle()
    }

    /// The header in a window of `width`, once its parts have faded in.
    func picture(width: Double, of other: EditorWindowController? = nil) throws -> NSBitmapImageRep {
        let controller = other ?? controller
        controller.window.setContentSize(NSSize(width: width, height: 760))
        let view = try #require(controller.window.contentView)
        view.layoutSubtreeIfNeeded()
        turnRunLoop(0.4)
        let height = EditorView.headerHeight
        let header = NSRect(x: 0, y: view.isFlipped ? 0 : view.bounds.height - height, width: width, height: height)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: header))
        view.cacheDisplay(in: header, to: bitmap)
        return bitmap
    }

    /// How far a point's colour is from the header's own, from 0 to 1.
    func distance(_ picture: NSBitmapImageRep, x: Int, y: Int, from ground: NSColor) throws -> Double {
        let scale = picture.pixelsWide / Int(picture.size.width)
        let color = try #require(picture.colorAt(x: x * scale, y: y * scale))
        return max(
            abs(color.redComponent - ground.redComponent), abs(color.greenComponent - ground.greenComponent),
            abs(color.blueComponent - ground.blueComponent))
    }

    @Test func aFilledPartStaysInsideItsEdges() async throws {
        await saveMP4()
        #expect(controller.model.canSave)
        #expect(controller.model.fileChip != nil)
        let picture = try picture(width: 1120)
        let ground = try #require(picture.colorAt(x: 2, y: 2))
        // Save MP4 is filled, 20 pt from the end of the header. The title bar over it is not.
        #expect(try distance(picture, x: 1094, y: 28, from: ground) > 0.5)
        for x in 0..<1120 {
            let above = try distance(picture, x: x, y: 5, from: ground)
            #expect(above < 0.02, "\(above) from the header's colour at \(x)")
        }
    }

    /// Where something is drawn just under the buttons' top edges, where they show only
    /// their sides.
    func sides(_ picture: NSBitmapImageRep, width: Int) throws -> [Int] {
        let ground = try #require(picture.colorAt(x: 2, y: 2))
        return try (0..<width).filter { try distance(picture, x: $0, y: 13, from: ground) > 0.1 }
    }

    /// The save row takes the chip's place, and Stop keeps its width.
    @Test func whileSavingTheChipMakesRoomForStop() async throws {
        await saveMP4()
        try controller.model.apply(.cut(TimeRange(start: .milliseconds(600), end: .milliseconds(900))))
        controller.model.saveMP4()
        await settle()
        #expect(controller.model.saver.canStop)
        #expect(controller.model.fileChip?.isBeforeLastEdit == true)
        // Undo and Stop, and nothing between them. Stop ends 20 pt from the header's end.
        let saving = try sides(try picture(width: 1120), width: 1120)
        let end = try #require(saving.last)
        #expect(abs(end - 1099) <= 1)
        let start = try #require(saving.last { $0 < end - 4 })
        #expect(end - start >= 50, "Stop is \(end - start) pt wide")
        let undo = try #require(saving.last { $0 < start - 4 })
        #expect(start - undo >= 200, "the save row has \(start - undo) pt")

        // Stopped: the chip of the file before is back.
        fake.end(.failure(.cancelled))
        await settle()
        #expect(controller.model.fileChip?.isBeforeLastEdit == true)
        #expect(try sides(try picture(width: 1120), width: 1120).count > saving.count)
    }

    /// The left and right edges of Undo, the first part left of Save MP4's fill.
    func undoEdges(width: Int, of other: EditorWindowController? = nil) throws -> [Int] {
        let drawn = try sides(try picture(width: Double(width), of: other), width: width)
        var save = try #require(drawn.last)
        while drawn.contains(save - 1) { save -= 1 }
        #expect(save < width - 100, "Save MP4 starts at \(save)")
        let right = try #require(drawn.last { $0 < save - 4 })
        let left = try #require(drawn.last { $0 < right - 4 })
        #expect(right - left >= 60, "Undo is \(right - left) pt wide")
        return [left, right]
    }

    /// Undo is pressed again and again, and the first press can change the chip.
    @Test(arguments: [1120, 1440])
    func undoStaysPutAsTheChipComesAndChanges(width: Int) async throws {
        let edges = try undoEdges(width: width)
        await saveMP4()
        #expect(controller.model.fileChip?.isBeforeLastEdit == false)
        #expect(try undoEdges(width: width) == edges)
        try controller.model.apply(.cut(TimeRange(start: .milliseconds(600), end: .milliseconds(900))))
        #expect(controller.model.fileChip?.isBeforeLastEdit == true)
        #expect(try undoEdges(width: width) == edges)
    }

    /// The field is open in the smallest window, beside a file from before the last edit. The
    /// system's font is narrower here than the design's: a longer length and size make up for it.
    @Test func undoStaysPutAsTheNameIsTyped() async throws {
        let package = folder.appendingPathComponent("Long.clipcut")
        try FileManager.default.copyItem(at: folder.appendingPathComponent(Self.package), to: package)
        var project = try ProjectFile.load(package: package)
        project = Project(recording: project.recording, duration: .milliseconds(60_042_000))
        try ProjectFile.save(project, package: package)
        let long = try Self.controller(of: package, in: folder, fake)
        defer { long.window.close() }
        let edges = try undoEdges(width: 1120, of: long)
        long.model.saveMP4()
        await settle()
        fake.end(
            .success(
                .init(
                    url: folder.appendingPathComponent("Why the login page loads twice.mp4"), width: 1920,
                    height: 1080, duration: .milliseconds(60_042_000), bytes: 1_234_000_000_000)))
        await settle()
        try long.model.apply(.cut(TimeRange(start: .milliseconds(600), end: .milliseconds(4_600))))
        #expect(long.model.lengthReadout == "1000:42 → 1000:38")
        #expect(long.model.fileChip?.detail == "1234 GB · before last edit")
        #expect(try undoEdges(width: 1120, of: long) == edges)
        #expect(long.rename.canStart)
        long.rename.start()
        #expect(try undoEdges(width: 1120, of: long) == edges)
        try keep(picture(width: 1120, of: long), as: "typed")
    }

    /// Puts a picture where CI keeps the frames that differ from their golden ones.
    func keep(_ picture: NSBitmapImageRep, as name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["CLIPCUT_GOLDEN_FAILURES"] else { return }
        let folder = URL(filePath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try #require(picture.representation(using: .png, properties: [:]))
        try data.write(to: folder.appending(path: "header-\(name).actual.png"))
    }

    /// Where the letters are drawn from `left` on: the first column, and the first and last row.
    func letters(_ picture: NSBitmapImageRep, from left: Int) throws -> [Int] {
        let text = try #require(NSColor(Palette.text).usingColorSpace(picture.colorSpace))
        var (columns, rows): ([Int], [Int]) = ([], [])
        for x in left - 6..<left + 100 {
            for y in 17..<39 where try distance(picture, x: x, y: y, from: text) < 0.4 {
                columns.append(x)
                rows.append(y)
            }
        }
        return try [#require(columns.min()), #require(rows.min()), #require(rows.max())]
    }

    @Test func theLettersStayWhereTheyAreAsTheFieldOpens() throws {
        let rest = try picture(width: 1440)
        let ground = try #require(rest.colorAt(x: 2, y: 2))
        let drawn = try (0..<400).filter { x in
            try (18..<38).contains { try distance(rest, x: x, y: $0, from: ground) > 0.2 }
        }
        // The name comes after the first gap, right of the mark.
        let gap = try #require(zip(drawn, drawn.dropFirst()).first { $1 - $0 >= 13 })
        controller.rename.start()
        turnRunLoop(0.1)
        let field = try #require(controller.window.firstResponder as? NSTextView)
        field.setSelectedRange(NSRange(location: field.string.utf16.count, length: 0))
        let open = try picture(width: 1440)
        try keep(rest, as: "name")
        try keep(open, as: "field")
        let (before, after) = (try letters(rest, from: gap.1), try letters(open, from: gap.1))
        #expect(zip(before, after).allSatisfy { abs($0 - $1) <= 1 }, "\(before) at rest, \(after) in the field")
        controller.rename.cancel()
    }

    /// The save row is still coming in when Save MP4 is back.
    @Test func aSaveThatFailsAtOnceLeavesNoGapInTheHeader() async throws {
        let edges = try undoEdges(width: 1120)
        controller.model.saveMP4()
        await settle()
        turnRunLoop(0.03)
        fake.end(.failure(.encodeFailed("no")))
        await settle()
        #expect(controller.model.canSave)
        #expect(try undoEdges(width: 1120) == edges)
    }

    /// The length follows the name, however short the name is.
    @Test func theLengthComesRightAfterTheName() throws {
        let picture = try picture(width: 1440)
        let ground = try #require(picture.colorAt(x: 2, y: 2))
        // Columns with anything drawn in the middle of the header, up to Undo.
        let drawn = try (0..<1000).filter { x in
            try (18..<38).contains { try distance(picture, x: x, y: $0, from: ground) > 0.2 }
        }
        let gaps = zip(drawn, drawn.dropFirst()).map { $1 - $0 }
        // The gaps beside the mark and the name are 16 pt, give or take a letter's own edge.
        let widest = try #require(gaps.max())
        #expect(widest <= 22, "\(widest) pt between two parts")
        #expect(gaps.count { $0 >= 13 } == 2)
    }
}

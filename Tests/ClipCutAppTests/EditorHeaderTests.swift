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
                try EditorPackage.open(package), exporting: fake.make(),
                savesTo: { [folder] in .folder(folder, "~/Movies/ClipCut") }))
    }

    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func turnRunLoop(_ seconds: Double) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    func saveMP4(as name: String = "recording-2026-12-19-14-12.mp4") async {
        controller.model.saveMP4()
        await settle()
        fake.end(.success(MP4SaverTests().saved(name)))
        await settle()
    }

    /// The header in a window of `width`, once its parts have faded in.
    func picture(width: Double) throws -> NSBitmapImageRep {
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
    func undoEdges(width: Int) throws -> [Int] {
        let drawn = try sides(try picture(width: Double(width)), width: width)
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

    @Test func fadePictures() async throws {
        guard let path = ProcessInfo.processInfo.environment["FADES"] else { return }
        let out = URL(filePath: path)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        await saveMP4()
        _ = try picture(width: 1120)
        let view = try #require(controller.window.contentView)
        controller.window.orderFrontRegardless()
        turnRunLoop(0.4)
        func shoot(_ name: String) throws {
            let start = Date()
            for step in 0..<14 {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: step == 0 ? 0.001 : 0.012))
                let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: out.appending(path: String(format: "%@-%02d-%04dms.png", name, step, ms)))
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))
        }
        controller.model.saveMP4()
        await settle()
        try shoot("a-save")
        _ = controller.model.saver.askToClose()
        try shoot("b-ask")
        controller.model.saver.keepSaving()
        try shoot("c-keep")
        try #require(fake.progress)(.moving)
        await settle()
        turnRunLoop(0.5)
        fake.end(.success(MP4SaverTests().saved("recording-2026-12-19-14-12.mp4")))
        await settle()
        try shoot("d-done")
        print("second save")
        controller.model.saveMP4()
        await settle()
        try shoot("e-again")
        _ = controller.model.saver.askToClose()
        try shoot("f-ask")
        try #require(fake.progress)(.moving)
        await settle()
        turnRunLoop(0.5)
        print("keep saving, Stop gone")
        controller.model.saver.keepSaving()
        try shoot("g-keep")
        fake.end(.success(MP4SaverTests().saved("recording-2026-12-19-14-12.mp4")))
        await settle()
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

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
                try EditorPackage.open(package), exporting: fake.make(), saveFolder: (folder, "~/Movies/ClipCut")))
    }

    func settle() async {
        for _ in 0..<20 { await Task.yield() }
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
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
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
        let picture = try picture(width: 1120)
        let ground = try #require(picture.colorAt(x: 2, y: 2))
        // Save MP4 is filled, 20 pt from the end of the header. The title bar over it is not.
        #expect(try distance(picture, x: 1094, y: 28, from: ground) > 0.5)
        for x in 0..<1120 {
            let above = try distance(picture, x: x, y: 5, from: ground)
            #expect(above < 0.02, "\(above) from the header's colour at \(x)")
        }
    }
}

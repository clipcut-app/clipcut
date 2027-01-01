import AppKit
import ClipCutDesign
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

/// The strip is measured once and its panel is given that width. A point too little, from
/// rounding on another display, must never wrap or squeeze a label.
@MainActor @Suite struct RecordingStripLayoutTests {
    enum Look: String, CaseIterable {
        case recording, lowDisk, folderAway, saving, confirming, writeFailed, writeFailedFarAway
    }

    static func model(_ look: Look) -> RecorderToolbarModel {
        let model = RecorderToolbarModel()
        model.showsStrip = true
        model.phase = .recording
        model.saysRecording = true
        model.recordingStartedAt = Date.now.addingTimeInterval(-3725)
        switch look {
        case .recording: break
        case .lowDisk:
            model.diskWarning = DiskWarning(
                freeBytes: 1_800_000_000, writtenBytes: 90_000_000, recordedFor: .seconds(60))
        case .saving:
            model.phase = .stopping(showsSaving: true)
            model.saysRecording = false
        case .confirming:
            model.phase = .confirmingDiscard
        case .writeFailed:
            model.saysRecording = false
            model.stopNotice = StopNotice(
                reason: .writeFailed, savedUpTo: .seconds(42), folder: SaveFolderName(CaptureEngine.moviesFolder))
        case .writeFailedFarAway:
            let folder = "/Volumes/Archive/2026/Clients/Northwind/Onboarding/" + String(repeating: "Clips ", count: 20)
            model.saysRecording = false
            model.stopNotice = StopNotice(
                reason: .writeFailed, savedUpTo: .seconds(42), folder: SaveFolderName(URL(filePath: folder)))
        case .folderAway:
            let folder = URL(filePath: "/Volumes/Archive/Northwind onboarding recordings for the spring release")
            model.folderNotice = RecordingStripView.folderNotice(
                folder, savingTo: SaveFolderName(CaptureEngine.moviesFolder))
        }
        return model
    }

    static func size(_ look: Look, offered width: CGFloat, scale: CGFloat) -> CGSize {
        let strip = RecordingStripView(model: model(look), actions: StripActions(), onMoved: {})
            .environment(\.displayScale, scale)
        let host = NSHostingController(rootView: strip)
        return host.sizeThatFits(in: CGSize(width: width, height: ToolbarPlacement.barSize.height))
    }

    /// Every label keeps its one line at full size, so the strip asks for the same width
    /// however little it is offered.
    @Test(arguments: Look.allCases, [CGFloat(1), 2])
    func noLabelGivesWay(look: Look, scale: CGFloat) {
        let ideal = NSHostingView(
            rootView: RecordingStripView(model: Self.model(look), actions: StripActions(), onMoved: {})
                .environment(\.displayScale, scale)
        ).fittingSize
        #expect(ideal.width > 200)
        #expect(ideal.width <= ToolbarPlacement.barSize.width)
        #expect(ideal.height == ToolbarPlacement.barSize.height)
        for short in [CGFloat(1), 20, 100] {
            let given = Self.size(look, offered: ideal.width - short, scale: scale)
            // The measured width is rounded up to a whole point.
            #expect(given.width.rounded(.up) == ideal.width, "\(look.rawValue) at \(scale)x, \(short) pt short")
        }
    }

    /// The strip with the time standing still, with the word or without.
    private static func draw(_ look: Look, saysRecording: Bool) throws -> Picture {
        let model = Self.model(look)
        model.recordingStartedAt = Date(timeIntervalSinceReferenceDate: 0)
        model.recordingStoppedAt = Date(timeIntervalSinceReferenceDate: 3725)
        model.saysRecording = saysRecording
        return try Picture(
            of: RecordingStripView(model: model, actions: StripActions(), onMoved: {})
                .background(Color(Palette.bench300)))
    }

    /// RECORDING is red, over the time or the Discard question and flush with it. When it goes
    /// nothing else moves.
    @Test(arguments: [Look.recording, .lowDisk, .confirming])
    func theWordSitsOverTheTimeAndGoesAtStop(look: Look) throws {
        let (on, off) = (try Self.draw(look, saysRecording: true), try Self.draw(look, saysRecording: false))
        #expect((on.width, on.height) == (off.width, off.height))
        let word = on.box(whereItDiffersFrom: off)
        #expect(on.count(Palette.splice) - off.count(Palette.splice) > 20)
        // What is under it starts where it does, give or take the space round a letter.
        let time = off.box(whereItIsNot: Palette.bench300, in: 34..<130)
        #expect(abs(word.minX - time.minX) <= 2, "\(word) over \(time)")
        #expect(word.minX >= 34 && word.maxX < 130, "\(word)")
        #expect(word.maxY < time.minY && time.minY - word.maxY < 14, "\(word) over \(time)")
    }

    /// The Discard question takes the time's place and height, so the word over it stays put.
    @Test func theWordStaysPutWhenTheDiscardQuestionComesIn() throws {
        func word(_ look: Look) throws -> CGRect {
            try Self.draw(look, saysRecording: true)
                .box(whereItDiffersFrom: Self.draw(look, saysRecording: false))
        }
        #expect(try word(.confirming) == word(.recording))
    }
}

/// The panel is narrower than what it holds while it unfolds, and as the strip grows for the
/// Discard question or the low disk line. Puts windows on screen, so it runs on the macOS CI
/// jobs, as LaunchTests does.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct RecordingBarLeftEdgeTests {
    /// The bar as drawn in a panel of `width`.
    static func picture(_ model: RecorderToolbarModel, width: CGFloat) async throws -> NSBitmapImageRep {
        let host = NSHostingView(
            rootView: RecordingToolbarView(model: model, onClose: {}, onRecord: {}, onMoved: {}))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: width, height: ToolbarPlacement.barSize.height),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        return picture
    }

    /// The colours of the grip and the start of the words, 78 pt from the left edge, or of the
    /// toolbar's grip and Close.
    static func leftEnd(of picture: NSBitmapImageRep) -> [NSColor?] {
        let scale = CGFloat(picture.pixelsWide) / picture.size.width
        return (12..<picture.pixelsHigh - 12).flatMap { y in
            (4..<Int(78 * scale)).map { x in picture.colorAt(x: x, y: y) }
        }
    }

    @Test(arguments: [RecordingStripLayoutTests.Look.lowDisk, .confirming])
    func gripAndWordStayPutAsTheStripGrows(look: RecordingStripLayoutTests.Look) async throws {
        let model = RecordingStripLayoutTests.model(look)
        let whole = Self.leftEnd(of: try await Self.picture(model, width: 760))
        #expect(Set(whole).count > 2, "the grip and the word are drawn")
        #expect(Self.leftEnd(of: try await Self.picture(model, width: 447)) == whole)
    }

    @Test func theToolbarsLeftEndStaysPutAsItUnfolds() async throws {
        let model = RecorderToolbarModel()
        let whole = Self.leftEnd(of: try await Self.picture(model, width: ToolbarPlacement.barSize.width))
        #expect(Set(whole).count > 2, "the grip and Close are drawn")
        #expect(Self.leftEnd(of: try await Self.picture(model, width: 447)) == whole)
    }
}

import AppKit
import ClipCutDesign
import Foundation
import SwiftUI
import Testing

@testable import ClipCutApp

/// Hide puts the strip away while recording carries on. Runs on the macOS CI jobs, as
/// LaunchTests does: the strip goes on screen.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct HiddenStripTests {
    let recorder: RecordingEndTests
    var engine: RecordingEndTests.Engine { recorder.engine }
    var toolbar: RecorderToolbarController { recorder.toolbar }
    var model: RecorderToolbarModel { toolbar.model }
    var isOnScreen: Bool { toolbar.panel.isVisible }

    @MainActor final class Asked {
        var times = 0
    }

    init() throws { recorder = try RecordingEndTests() }

    /// Records and puts the strip away.
    func recordHidden() async throws {
        try await recorder.record()
        try await recorder.wait { model.saysRecording }
        toolbar.hide()
        #expect(!toolbar.isVisible)
        try await recorder.wait { !isOnScreen }
        #expect(model.phase == .recording)
    }

    func end() {
        engine.onEnded?(.nothingFilmed)
        toolbar.hide()
    }

    @Test func itGoesAndComesBackWhereItWas() async throws {
        try await recorder.record()
        try await recorder.wait { model.saysRecording }
        toolbar.panel.setFrameOrigin(NSPoint(x: toolbar.barFrame.minX + 30, y: toolbar.barFrame.minY + 40))
        let place = toolbar.barFrame
        toolbar.hide()
        try await recorder.wait { !isOnScreen }
        #expect(model.phase == .recording)
        #expect(model.stripIsHidden)
        toolbar.show(takingFocus: true)
        #expect(isOnScreen && toolbar.isVisible)
        try await recorder.wait { toolbar.panel.alphaValue == 1 }
        #expect(toolbar.barFrame == place)
        #expect(model.showsStrip)
        // Put away and brought back at once, it stays.
        toolbar.hide()
        toolbar.show(takingFocus: false)
        try await Task.sleep(for: .milliseconds(400))
        #expect(isOnScreen)
        #expect(toolbar.panel.alphaValue == 1)
        end()
    }

    @Test func hidingItWithTheDiscardQuestionUpKeepsTheRecording() async throws {
        try await recorder.record()
        try await recorder.wait { model.saysRecording }
        let width = toolbar.barFrame.width
        toolbar.panel.onCommandPeriod?()
        #expect(model.phase == .confirmingDiscard)
        try await recorder.wait { toolbar.barFrame.width != width }
        toolbar.hide()
        #expect(model.phase == .recording)
        try await recorder.wait { !isOnScreen }
        // It comes back as the strip, not as wide as the question.
        toolbar.show(takingFocus: false)
        #expect(toolbar.barFrame.width == width)
        try await Task.sleep(for: .milliseconds(300))
        #expect(toolbar.barFrame.width == width)
        end()
    }

    @Test func stoppingOpensTheEditorAndTheNextRecordingShowsTheStrip() async throws {
        try await recordHidden()
        engine.stopsAs = .saved(.other, length: .seconds(2))
        toolbar.toggleRecording()
        try await recorder.wait { recorder.opened.editors == [[true, false]] }
        #expect(!isOnScreen)
        #expect(!model.stripIsHidden)
        toolbar.toggleRecording()
        try await recorder.wait { model.phase == .recording }
        #expect(isOnScreen && toolbar.isVisible)
        #expect(!model.stripIsHidden)
        end()
    }

    @Test func aSlowSaveBringsItBack() async throws {
        try await recordHidden()
        engine.holdsStop = true
        engine.stopsAs = .saved(.other, length: .seconds(2))
        toolbar.stopRecording()
        #expect(!isOnScreen)
        // Nothing to show yet, and ⇧⌘1 has nothing to do once it is stopping.
        toolbar.show(takingFocus: true)
        #expect(!isOnScreen)
        try await recorder.wait { model.phase == .stopping(showsSaving: true) }
        #expect(isOnScreen)
        try await recorder.wait { engine.isStopping != nil }
        engine.isStopping?.resume()
        try await recorder.wait { !isOnScreen }
        #expect(recorder.opened.editors == [[true, false]])
    }

    @Test func lowDiskBringsItBackOncePerWarning() async throws {
        let asked = Asked()
        toolbar.takeKeyboard = { asked.times += 1 }
        toolbar.diskCheckInterval = .milliseconds(50)
        engine.free = 50_000_000_000
        try await recordHidden()
        try await Task.sleep(for: .milliseconds(200))
        #expect(!isOnScreen)
        // Long enough for the line to say how many minutes are left.
        model.recordingStartedAt = .now.addingTimeInterval(-60)
        engine.written = 90_000_000
        engine.free = 1_800_000_000
        try await recorder.wait { isOnScreen }
        #expect(model.diskWarning?.minutesLeft != nil)
        #expect(asked.times == 0)
        // Wide enough for the line from the start.
        #expect(toolbar.barFrame.width > 600)

        toolbar.hide()
        try await recorder.wait { !isOnScreen }
        engine.free = 1_500_000_000
        try await recorder.wait { model.diskWarning?.freeBytes == 1_500_000_000 }
        #expect(!isOnScreen, "the same warning with another number")
        engine.free = 50_000_000_000
        try await recorder.wait { model.diskWarning == nil }
        #expect(!isOnScreen)
        engine.free = 1_800_000_000
        try await recorder.wait { isOnScreen }
        end()
    }

    /// The line about the folder goes first, so the low disk line, and the strip, come after it.
    @Test func lowDiskAfterTheFolderLineBringsItBackToo() async throws {
        engine.skippedFolder = URL(filePath: "/Volumes/Archive/Clips", directoryHint: .isDirectory)
        engine.folder = CaptureEngine.moviesFolder
        engine.free = 1_800_000_000
        toolbar.folderNoticeLasts = .milliseconds(700)
        try await recorder.record()
        toolbar.hide()
        #expect(!toolbar.isVisible)
        #expect(model.folderNotice != nil)
        try await recorder.wait { toolbar.isVisible }
        #expect(model.folderNotice == nil)
        #expect(model.diskWarning != nil)
        end()
    }

    @Test func aRecordingThatStopsByItselfBringsItBack() async throws {
        let asked = Asked()
        toolbar.takeKeyboard = { asked.times += 1 }
        try await recordHidden()
        engine.onEnded?(.saved(.diskFull, length: .seconds(58)))
        #expect(isOnScreen)
        #expect(model.stopNotice?.sentence == "Disk full. Saved up to 0:58.")
        #expect(asked.times == 0)
        toolbar.hide()
    }

    @Test func aSaveThatFailsBringsTheToolbarBack() async throws {
        try await recordHidden()
        engine.onEnded?(.unsaved(.diskFull))
        #expect(isOnScreen && toolbar.isVisible)
        #expect(!model.showsStrip)
        #expect(model.status.shown == .saveFailed(try #require(engine.package), diskFull: true))
        #expect(toolbar.barFrame.width == ToolbarPlacement.barSize.width)
        try await recorder.wait { toolbar.panel.alphaValue == 1 }
        toolbar.hide()
    }

    /// The display it was on can go, or get smaller, while it is away.
    @Test(arguments: [CGPoint(x: 90_000, y: 90_000), CGPoint(x: -500, y: -80)])
    func itComesBackOnADisplayThatIsThere(place: CGPoint) async throws {
        try await recordHidden()
        toolbar.panel.setFrameOrigin(place)
        toolbar.displaysChanged()
        toolbar.show(takingFocus: false)
        #expect(NSScreen.screens.contains { $0.visibleFrame.contains(toolbar.barFrame) }, "\(toolbar.barFrame)")
        end()
    }

    /// Capture can notice that the display went before macOS says that the displays changed, so
    /// the strip is back by then, with its sentence.
    @Test func itMovesToADisplayThatIsThereAfterComingBack() async throws {
        try await recordHidden()
        toolbar.panel.setFrameOrigin(CGPoint(x: 90_000, y: 90_000))
        engine.onEnded?(.saved(.displayGone, length: .seconds(58)))
        #expect(isOnScreen)
        toolbar.displaysChanged()
        #expect(NSScreen.screens.contains { $0.visibleFrame.contains(toolbar.barFrame) }, "\(toolbar.barFrame)")
        toolbar.hide()
    }

    /// ⇧⌘1 and the menu leave the keyboard with the app being filmed, unless the person gets
    /// about with it. A click in the Dock is for ClipCut.
    @Test func itTakesTheKeyboardOnlyWhereItIsNeeded() async throws {
        try await recordHidden()
        let asked = Asked()
        toolbar.takeKeyboard = { asked.times += 1 }
        toolbar.movesByKeyboard = { false }
        toolbar.show(takingFocus: true)
        #expect(isOnScreen)
        #expect(asked.times == 0)
        toolbar.hide()
        toolbar.movesByKeyboard = { true }
        toolbar.show(takingFocus: true)
        #expect(asked.times == 1)
        // No part has the focus box, so Space can't stop the recording.
        #expect(model.keyFocus == nil)
        toolbar.hide()
        toolbar.movesByKeyboard = { false }
        toolbar.showStrip(takingFocus: true)
        #expect(asked.times == 2)
        end()
    }
}

@MainActor @Suite struct MenuBarMarkTests {
    @Test func itTurnsRedWhileRecording() throws {
        #expect(MenuBarMark.image.isTemplate)
        #expect(MenuBarMark.image.accessibilityDescription == "ClipCut")
        let mark = MenuBarMark.recording
        #expect(!mark.isTemplate)
        #expect(mark.accessibilityDescription == "ClipCut, recording")
        let picture = try Picture(of: Image(nsImage: mark))
        #expect((picture.width, picture.height) == (24, 18))
        // The tile, with the mark in splice-ink on it.
        #expect(picture.count(Palette.splice) > 24 * 18 / 2)
        #expect(picture.count(Palette.spliceInk) > 40)
    }

    @Test(arguments: [
        (RecordingFlow.Phase.idle, false), (.countdown(2), false), (.starting, false), (.recording, true),
        (.confirmingDiscard, true), (.stopping(showsSaving: false), false), (.stopNotice, false),
    ])
    func onlyWhileCaptureRuns(phase: RecordingFlow.Phase, isRed: Bool) throws {
        let model = RecorderToolbarModel()
        model.phase = phase
        model.stripIsHidden = true
        #expect(try (Picture(of: MenuBarLabel(model: model)).count(Palette.splice) > 100) == isRed)
    }
}

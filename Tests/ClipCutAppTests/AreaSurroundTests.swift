import AVFoundation
import AppKit
import ClipCutCapture
import ClipCutDesign
import ClipCutTestSupport
import Foundation
import Testing

@testable import ClipCutApp

/// Where the dark and the brackets around a recorded area go.
@Suite struct AreaSurroundPlacesTests {
    // The second display, right of the main one.
    let display = CGRect(x: 1512, y: 100, width: 1000, height: 800)

    func surround(_ area: CGRect) -> AreaSurround { AreaSurround(display: display, area: area) }

    /// Every bracket arm drawn, in the display's points.
    func arms(_ surround: AreaSurround) -> [CGRect] {
        surround.sides.flatMap { side in
            surround.arms(in: side).edges.map { $0.offsetBy(dx: side.minX, dy: side.minY) }
        }
    }

    @Test(arguments: [
        CGRect(x: 200, y: 150, width: 400, height: 300), CGRect(x: 0, y: 150, width: 400, height: 300),
        CGRect(x: 600, y: 500, width: 400, height: 300), CGRect(x: 0, y: 300, width: 1000, height: 64),
        CGRect(x: 3, y: 2, width: 990, height: 795), CGRect(x: 0, y: 0, width: 1000, height: 800),
    ])
    func theDarkCoversTheRestOfTheDisplayAndNothingElse(area: CGRect) {
        let sides = surround(area).sides
        let covered = sides.reduce(0) { $0 + $1.width * $1.height }
        #expect(covered + area.width * area.height == 800_000)
        for (index, side) in sides.enumerated() {
            #expect(CGRect(x: 0, y: 0, width: 1000, height: 800).contains(side))
            for other in [area] + sides.dropFirst(index + 1) {
                let shared = side.intersection(other)
                #expect(shared.width == 0 || shared.height == 0)
            }
        }
        for arm in arms(surround(area)) {
            let shared = arm.intersection(area)
            #expect(shared.width == 0 || shared.height == 0)
        }
    }

    @Test func theBracketsAreThePickersOwn() {
        let area = CGRect(x: 200, y: 150, width: 400, height: 300)
        let picker = AreaSelection.bracketArms(around: area)
        #expect(picker.count == 8)
        #expect(picker.contains(CGRect(x: 194, y: 450, width: 36, height: 6)))
        #expect(picker.contains(CGRect(x: 194, y: 420, width: 6, height: 36)))
        let size = { (rects: [CGRect]) in rects.reduce(0) { $0 + $1.width * $1.height } }
        #expect(size(arms(surround(area))) == size(picker))
        // The keyline is 1 pt on each side.
        let left = CGRect(x: 0, y: 150, width: 200, height: 300)
        let drawn = surround(area).arms(in: left)
        #expect(drawn.edges.contains(CGRect(x: 194, y: 270, width: 6, height: 30)))
        #expect(drawn.fills.contains(CGRect(x: 195, y: 271, width: 4, height: 29)))
    }

    @Test func noArmWhereTheAreaMeetsTheEdgeOfTheDisplay() {
        let atTheLeft = arms(surround(CGRect(x: 0, y: 150, width: 400, height: 300)))
        #expect(atTheLeft.allSatisfy { $0.minX >= 0 })
        #expect(atTheLeft.contains(CGRect(x: 0, y: 450, width: 30, height: 6)))
        #expect(!atTheLeft.contains { $0.maxX <= 6 })
        #expect(arms(surround(CGRect(x: 0, y: 0, width: 1000, height: 800))).isEmpty)
    }
}

/// The dark around an area from Record until the recording stops. Runs on the macOS CI jobs,
/// as LaunchTests does: it goes on screen.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: LaunchTests.isAskedFor))
struct AreaSurroundTests {
    static let area = CGRect(x: 200, y: 200, width: 300, height: 200)
    static let raised = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    let engine = RecordingEndTests.Engine()
    let toolbar: RecorderToolbarController
    let screen: NSScreen
    let notifications = NotificationCenter()
    var model: RecorderToolbarModel { toolbar.model }
    var surround: SurroundController { toolbar.surround }

    init() throws {
        _ = NSApplication.shared
        screen = try #require(NSScreen.screens.first)
        let defaults = try #require(UserDefaults(suiteName: "AreaSurroundTests-\(UUID().uuidString)"))
        defaults.set(true, forKey: RecorderToolbarModel.screenAskSeenKey)
        AreaMemory(defaults: defaults).save(Self.area, forDisplay: try #require(screen.displayIdentifier))
        let model = RecorderToolbarModel(defaults: defaults)
        model.countdownOn = false
        model.mode = .area
        toolbar = RecorderToolbarController(model: model, defaults: defaults, notifications: notifications)
        toolbar.engine = engine
        toolbar.readScreen = { .allowed }
        toolbar.show(takingFocus: false)
    }

    func wait(until done: () -> Bool) async throws {
        for _ in 0..<100 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(done())
    }

    func record() async throws {
        toolbar.toggleRecording()
        try await wait { model.phase == .recording }
    }

    /// The colour of the brackets on screen.
    var color: DesignColor? {
        let colors = Set(surround.panels.compactMap(\.bracketColor))
        #expect(colors.count <= 1)
        return colors.first
    }

    func isGone() async throws {
        #expect(surround.shown == nil)
        #expect(color == nil)
        try await wait { !surround.isOnScreen }
        #expect(toolbar.panel.level == .floating)
    }

    @Test func itIsUpWhileAnAreaIsRecordedAndGoesAtStop() async throws {
        engine.holdsStop = true
        try await record()
        #expect(surround.shown == AreaSurround(display: screen.frame, area: Self.area).panes)
        #expect(color == Palette.splice)
        #expect(surround.panels.count == 4)
        for panel in surround.panels {
            #expect(panel.isVisible && panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canHide)
            #expect(panel.sharingType == .none)
            #expect(panel.isAccessibilityHidden())
            #expect(panel.level == .statusBar)
            // Under the menus and the strip.
            #expect(panel.level.rawValue < min(toolbar.panel.level.rawValue, NSWindow.Level.popUpMenu.rawValue))
            #expect(screen.frame.contains(panel.frame))
            #expect(!panel.frame.intersects(Self.area.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)))
        }
        // The Discard question and putting the strip away leave it.
        toolbar.panel.onCommandPeriod?()
        #expect(model.phase == .confirmingDiscard)
        #expect(color == Palette.splice)
        toolbar.hide()
        try await wait { !toolbar.panel.isVisible }
        #expect(color == Palette.splice)
        // It goes at the press, before the recording is saved.
        toolbar.toggleRecording()
        try await isGone()
        try await wait { engine.isStopping != nil }
        engine.isStopping?.resume()
        try await wait { model.phase == .idle }
        toolbar.hide()
    }

    @Test func itIsYellowUntilTheRecordingBegins() async throws {
        model.countdownOn = true
        engine.holdsStart = true
        toolbar.toggleRecording()
        try await wait { if case .countdown = model.phase { true } else { false } }
        #expect(color == Palette.marker)
        // The toolbar is raised over the dark, and the numbers stay above it.
        #expect(toolbar.countdown.isVisible)
        #expect(toolbar.countdown.level.rawValue > toolbar.panel.level.rawValue)
        toolbar.escapeCountdown()
        try await isGone()

        model.countdownOn = false
        toolbar.toggleRecording()
        try await wait { engine.isStarting != nil }
        #expect(color == Palette.marker)
        let before = surround.panels
        engine.isStarting?.resume(returning: true)
        engine.isStarting = nil
        try await wait { model.phase == .recording }
        #expect(color == Palette.splice)
        #expect(surround.panels == before)
        // One that stops by itself.
        engine.onEnded?(.saved(.other, length: .seconds(5)))
        try await isGone()
        toolbar.hide()
    }

    @Test func itTakesOverFromThePicker() async throws {
        engine.holdsStart = true
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        toolbar.readScreen = {
            for await _ in answers { break }
            return .allowed
        }
        toolbar.pickerDarkLasts = .seconds(30)
        model.choose(.area)
        #expect(toolbar.isPicking)
        toolbar.toggleRecording()
        #expect(!toolbar.isPicking)
        #expect(color == Palette.marker)
        #expect(toolbar.panel.level == Self.raised)
        let before = surround.panels
        #expect(before.allSatisfy { !$0.isFading })
        answer.yield()
        try await wait { engine.isStarting != nil }
        #expect(surround.panels == before)
        toolbar.escapeCountdown()
        try await isGone()
        toolbar.hide()
    }

    /// Reads of the screen that macOS has not answered yet.
    @MainActor final class Reads {
        var waiting: [CheckedContinuation<RecorderToolbarController.ScreenAnswer, Never>] = []
    }

    func holdReads() -> Reads {
        let reads = Reads()
        toolbar.readScreen = { await withCheckedContinuation { reads.waiting.append($0) } }
        return reads
    }

    @Test func nothingIsDarkWhileMacOSMayBeAsking() async throws {
        let reads = holdReads()
        // Without the picker, not before the answer.
        toolbar.toggleRecording()
        try await wait { reads.waiting.count == 1 }
        #expect(!surround.isOnScreen)
        model.mode = .display
        model.mode = .area
        // From the picker, not for long.
        toolbar.pickerDarkLasts = .milliseconds(50)
        model.choose(.area)
        toolbar.toggleRecording()
        #expect(surround.isOnScreen)
        try await wait { surround.shown == nil }
        try await isGone()
        // The read still waits, and its answer still counts.
        try await wait { reads.waiting.count == 2 }
        #expect(model.phase == .idle)
        reads.waiting[1].resume(returning: .allowed)
        try await wait { model.phase == .recording }
        #expect(color == Palette.splice)
        reads.waiting[0].resume(returning: .refused)
        engine.onEnded?(.nothingFilmed)
        try await isGone()
        toolbar.hide()
    }

    /// The area is confirmed while macOS has yet to answer an earlier press, so nothing new begins.
    @Test func aReadFromBeforeDoesNotKeepThePickersDark() async throws {
        let reads = holdReads()
        toolbar.pickerDarkLasts = .seconds(30)
        toolbar.answerWait = .seconds(30)
        toolbar.toggleRecording()
        try await wait { reads.waiting.count == 1 }
        model.choose(.area)
        #expect(toolbar.isPicking)
        toolbar.toggleRecording()
        #expect(!toolbar.isPicking)
        try await isGone()
        #expect(reads.waiting.count == 1)
        reads.waiting[0].resume(returning: .refused)
        toolbar.hide()
    }

    /// The screen can be read just after the dark began to go.
    @Test func askedForAgainWhileItFadesItDoesNotStartOver() async throws {
        let controller = SurroundController()
        controller.reducesMotion = { false }
        let place = AreaSurround(display: screen.frame, area: Self.area).panes
        controller.show(place, color: Palette.marker, fades: false)
        let panels = controller.panels
        controller.hide()
        controller.show(place, color: Palette.splice, fades: true)
        #expect(controller.panels == panels)
        // A fade begins only when the main thread is next free, which on a busy Mac takes a while.
        try await wait { !panels.contains { $0.isFading } }
        #expect(controller.panels == panels && panels.allSatisfy { $0.isVisible })
        #expect(panels.allSatisfy { $0.bracketColor == Palette.splice })
        controller.hide()
        #expect(panels.allSatisfy { $0.isVisible && $0.isFading })
        try await wait { !controller.isOnScreen }
        #expect(!panels.contains { $0.isVisible })
        // With Reduce Motion it comes and goes at once.
        controller.reducesMotion = { true }
        controller.show(place, color: Palette.marker, fades: true)
        #expect(controller.panels.allSatisfy { $0.isVisible && !$0.isFading })
        controller.hide()
        #expect(!controller.isOnScreen)
    }

    @Test func aWholeDisplayHasNone() async throws {
        model.mode = .display
        try await record()
        #expect(!surround.isOnScreen)
        #expect(toolbar.panel.level == .floating)
        engine.onEnded?(.nothingFilmed)
        toolbar.hide()
    }

    @Test(arguments: [false, true]) func itGoesWithItsDisplayOrAtAnotherResolution(staysConnected: Bool) async throws {
        try await record()
        #expect(surround.isOnScreen)
        var display = try #require(toolbar.displays().first { $0.id == screen.displayIdentifier })
        display.frame.size.height -= 100
        toolbar.displays = { [display] in staysConnected ? [display] : [] }
        notifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try await isGone()
        engine.onEnded?(.nothingFilmed)
        toolbar.hide()
    }

    /// Two recordings of the same part of a real screen, one with the dark and the brackets
    /// around it, have the same picture.
    @Test(.enabled(if: CGPreflightScreenCaptureAccess())) func noneOfItIsInTheRecording() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The toolbar's windows and the dark are never shared anyway, and other tests in the
        // process look for theirs on screen.
        let real = CaptureEngine(folder: folder, ownWindows: OwnWindowSharing { [] })
        toolbar.engine = real
        // Another app's window can come or go in between, so a pair that differs is taken again.
        // Anything of the dark or the brackets in the picture would be in every pair.
        var changed = 1
        for _ in 0..<2 where changed > 0 {
            try #require(await real.start(.area(Self.area, on: try #require(screen.displayNumber))))
            try await Task.sleep(for: .seconds(1))
            _ = await real.stop()
            let plain = try #require(try await pictures(real.package).last)

            toolbar.toggleRecording()
            for _ in 0..<500 where model.phase != .recording { try await Task.sleep(for: .milliseconds(20)) }
            #expect(color == Palette.splice)
            try await Task.sleep(for: .seconds(1))
            toolbar.stopRecording()
            try await wait { model.phase == .idle }
            let frames = try await pictures(real.package)
            try #require(!frames.isEmpty && frames.allSatisfy { $0.count == plain.count })
            changed = frames.map { zip($0, plain).count { abs(Int($0) - Int($1)) > 24 } }.max() ?? 0
        }
        #expect(changed == 0)
        toolbar.hide()
    }

    /// Each frame's pixels, without the padding at the end of a row.
    func pictures(_ package: URL?) async throws -> [[UInt8]] {
        let movie = AVURLAsset(url: try #require(package).appending(path: Recorder.videoPath))
        let track = try #require(try await movie.loadTracks(withMediaType: .video).first)
        return try MovieFrames.read(track, of: movie) { buffer, _ in
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddress(buffer))
            return (0..<CVPixelBufferGetHeight(buffer)).flatMap { row in
                UnsafeRawBufferPointer(
                    start: base + row * CVPixelBufferGetBytesPerRow(buffer), count: CVPixelBufferGetWidth(buffer) * 4)
            }
        }
    }
}

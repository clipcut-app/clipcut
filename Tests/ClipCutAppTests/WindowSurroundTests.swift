import AVFoundation
import AppKit
import ClipCutCapture
import ClipCutDesign
import ClipCutTestSupport
import Foundation
import Testing

@testable import ClipCutApp

/// Where the dark and the brackets around a recorded window go.
@Suite struct WindowSurroundPlacesTests {
    static let main = CGRect(x: 0, y: 0, width: 1000, height: 800)
    /// Right of the main display, its bottom 100 points higher.
    static let second = CGRect(x: 1000, y: 100, width: 1000, height: 800)
    static let window = CGRect(x: 200, y: 150, width: 400, height: 300)

    func surround(_ window: CGRect, under covers: [CGRect] = []) -> WindowSurround {
        WindowSurround(display: Self.main, window: window, covers: covers)
    }

    func size(_ rects: [CGRect]) -> CGFloat { rects.reduce(0) { $0 + $1.width * $1.height } }

    func overlap(_ one: CGRect, _ two: CGRect) -> Bool {
        let shared = one.intersection(two)
        return shared.width > 0 && shared.height > 0
    }

    @Test(
        arguments: [
            (window, [], 120_000),
            // Its left half, then also its bottom half, then the same again from a window in between.
            (window, [CGRect(x: 0, y: 0, width: 400, height: 800)], 60_000),
            (
                window, [CGRect(x: 0, y: 0, width: 400, height: 800), CGRect(x: 100, y: 100, width: 900, height: 200)],
                30_000
            ),
            (
                window,
                [CGRect(x: 300, y: 200, width: 100, height: 100), CGRect(x: 350, y: 250, width: 100, height: 100)],
                102_500
            ),
            (
                window,
                [CGRect(x: 300, y: 200, width: 100, height: 100), CGRect(x: 310, y: 210, width: 20, height: 20)],
                110_000
            ),
            // Beside it, and all over it.
            (window, [CGRect(x: 600, y: 150, width: 100, height: 300)], 120_000),
            (window, [CGRect(x: 100, y: 100, width: 600, height: 600)], 0),
            // Partly off the display, and as wide as it.
            (CGRect(x: 900, y: 700, width: 400, height: 300), [], 10_000),
            (
                CGRect(x: -50, y: 300, width: 1100, height: 100), [CGRect(x: -50, y: 300, width: 550, height: 50)],
                75_000
            ),
        ] as [(CGRect, [CGRect], CGFloat)])
    func onlyWhatCanBeSeenOfTheWindowIsBright(window: CGRect, covers: [CGRect], bright: CGFloat) {
        let dark = surround(window, under: covers).dark
        #expect(size(dark) == 800_000 - bright)
        for (index, part) in dark.enumerated() {
            #expect(Self.main.contains(part))
            #expect(!dark.dropFirst(index + 1).contains { overlap($0, part) })
            // Dark is outside the window or under those in front: nothing of it is left without them.
            let over = [part.intersection(window)].filter { $0.width > 0 && $0.height > 0 }
            #expect(covers.reduce(over) { left, cover in left.flatMap { $0.without(cover) } }.isEmpty)
        }
    }

    /// It is worked out on every frame while something moves.
    @Test func manyWindowsInFrontGiveFewDarkParts() {
        let cascade = (0..<30).map { CGRect(x: 210 + $0 * 5, y: 160 + $0 * 5, width: 200, height: 120) }
        let dark = surround(Self.window, under: cascade).dark
        // Four around the window, and one for each row between two edges.
        #expect(dark.count <= 4 + 2 * cascade.count)
        for (index, part) in dark.enumerated() {
            #expect(!dark.dropFirst(index + 1).contains { overlap($0, part) })
        }
        // The display without the window, then 200 by 120 and a strip of 5 along two sides for
        // each of the others.
        let expected: CGFloat = 680_000 + 24_000 + 29 * 1_575
        #expect(size(dark) == expected)
    }

    @Test func theBracketsStayAtTheWindowsCorners() {
        let pane = surround(Self.window).pane
        #expect(pane.arms.edges.count == 8)
        #expect(pane.arms.edges.contains(CGRect(x: 194, y: 450, width: 36, height: 6)))
        #expect(!pane.arms.edges.contains { overlap($0, Self.window) })
        #expect(pane.frame == Self.main)
        // Also where other windows cover them.
        #expect(surround(Self.window, under: [Self.main]).pane.arms == pane.arms)
        // None at a corner off the display, and an arm ends at its edge.
        let corner = surround(CGRect(x: -100, y: -100, width: 120, height: 120)).pane.arms.edges
        #expect(corner == [CGRect(x: 0, y: 20, width: 26, height: 6), CGRect(x: 20, y: 0, width: 6, height: 26)])
        // Nor a piece of one at the edge, when the corner is only just off it.
        let near = surround(CGRect(x: -10, y: 150, width: 400, height: 300)).pane.arms.edges
        #expect(near.count == 4 && near.allSatisfy { $0.minX > 350 })
        // At the edge it is still on the display.
        #expect(surround(CGRect(x: 0, y: 150, width: 400, height: 300)).pane.arms.edges.count == 6)
    }

    static func display(_ frame: CGRect, notch: CGFloat = 0) -> BarDisplay {
        BarDisplay(id: "\(frame)", name: "", frame: frame, visible: frame, notch: notch)
    }

    /// From the top left of the main display, as the window server says it.
    func all(_ bounds: CGRect, spansDisplays: Bool = false) -> [WindowSurround] {
        WindowSurround.all(
            around: WindowPlace(bounds: bounds, covers: [bounds.insetBy(dx: 50, dy: 50)]),
            displays: [Self.display(Self.main), Self.display(Self.second)], mainDisplayHeight: 800,
            spansDisplays: spansDisplays)
    }

    @Test func theDarkIsOnTheDisplayThatShowsTheWindow() {
        let bounds = CGRect(x: 1100, y: 200, width: 400, height: 300)
        let second = WindowSurround(
            display: Self.second, window: CGRect(x: 100, y: 200, width: 400, height: 300),
            covers: [CGRect(x: 150, y: 250, width: 300, height: 200)])
        #expect(all(bounds) == [second])
        #expect(all(bounds, spansDisplays: true) == [second])
        // Off every display, as well as filling one, leaves nothing to mark.
        #expect(all(CGRect(x: 0, y: 3000, width: 400, height: 300)).isEmpty)
        #expect(all(CGRect(x: 0, y: 0, width: 1000, height: 800)).isEmpty)
    }

    @Test func inFullScreenNothingIsDarkBesideTheCamera() {
        let shown = { (bounds: CGRect) in
            WindowSurround.all(
                around: WindowPlace(bounds: bounds), displays: [Self.display(Self.main, notch: 32)],
                mainDisplayHeight: 800, spansDisplays: false)
        }
        #expect(shown(CGRect(x: 0, y: 32, width: 1000, height: 768)).isEmpty)
        #expect(shown(CGRect(x: 0, y: 32, width: 1000, height: 700)).count == 1)
    }

    @Test func acrossTwoDisplaysEachThatShowsItIsDark() {
        // 100 points of it on the main display and 300 on the second.
        let bounds = CGRect(x: 900, y: 200, width: 400, height: 300)
        #expect(all(bounds).map(\.display) == [Self.second])
        let both = all(bounds, spansDisplays: true)
        #expect(both.map(\.display) == [Self.main, Self.second])
        #expect(
            both.map(\.window) == [
                CGRect(x: 900, y: 300, width: 400, height: 300), CGRect(x: -100, y: 200, width: 400, height: 300),
            ])
        // As much on one as on the other is still one display.
        #expect(all(CGRect(x: 800, y: 200, width: 400, height: 300)).count == 1)
    }

    @Test func whatIsInFrontOfTheWindow() throws {
        func window(_ id: UInt32, pid: Int32 = 10, layer: Int = 0) -> ScreenWindow {
            ScreenWindow(
                id: id, processID: pid, layer: layer, bounds: CGRect(x: Int(id), y: 0, width: 100, height: 100),
                app: "", title: "")
        }
        let windows = [
            // A clear window over the display, a menu, the Dock, and the Dock's for Mission Control.
            window(1, layer: 1000), window(2, layer: 101), window(3, pid: 2, layer: 20), window(4, pid: 2, layer: 18),
            // ClipCut's strip, a palette of the recorded app, another app's window and its palette.
            window(5, pid: 1, layer: 3), window(6, layer: 3), window(7, pid: 20), window(8, pid: 20, layer: 3),
            // One that is beside the window, ClipCut's editor, a sheet, then the window and what is behind it.
            window(200, pid: 20), window(12, pid: 1), window(9), window(10), window(11, pid: 20),
        ]
        let place = try #require(
            WindowPlace(of: 10, ownedBy: 10, in: windows, ownProcess: 1, displays: [Self.main]))
        #expect(place.bounds.minX == 10)
        #expect(place.covers.map(\.minX) == [7, 8, 12])
        // Closed, and its number another process's now.
        #expect(WindowPlace(of: 13, ownedBy: 10, in: windows, ownProcess: 1, displays: []) == nil)
        #expect(WindowPlace(of: 10, ownedBy: 20, in: windows, ownProcess: 1, displays: []) == nil)
    }

    /// Some apps draw on a clear window over all of a display. One that isn't clear would hide
    /// the recorded window, and is at the layer of ordinary windows.
    @Test func aFloatingWindowOverAWholeDisplayIsNotInFront() throws {
        func window(_ id: UInt32, pid: Int32 = 20, layer: Int, _ bounds: CGRect) -> ScreenWindow {
            ScreenWindow(id: id, processID: pid, layer: layer, bounds: bounds, app: "", title: "")
        }
        let windows = [
            window(1, layer: 3, Self.main), window(2, layer: 3, Self.main.insetBy(dx: -5, dy: -5)),
            window(3, layer: 3, Self.window), window(4, layer: 0, Self.main),
            window(10, pid: 10, layer: 0, Self.window),
        ]
        let place = try #require(
            WindowPlace(of: 10, ownedBy: 10, in: windows, ownProcess: 1, displays: [Self.second, Self.main]))
        #expect(place.covers == [Self.window, Self.main])
    }

    @MainActor @Test func itsPlaceIsReadWithoutNamesOrWindowsNobodySees() {
        let info = { (id: UInt32, alpha: Double) -> [String: Any] in
            [
                kCGWindowNumber as String: id, kCGWindowOwnerPID as String: Int32(10), kCGWindowLayer as String: 0,
                kCGWindowAlpha as String: alpha, kCGWindowOwnerName as String: "Notes",
                kCGWindowName as String: "Diary",
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 10, height: 10).dictionaryRepresentation,
            ]
        }
        let windows = WindowPickerController.windows([info(1, 0), info(2, 1)], named: false)
        #expect(windows.map(\.id) == [2])
        #expect(windows.allSatisfy { $0.title.isEmpty && $0.app.isEmpty })
        #expect(WindowPickerController.windows([info(2, 1)]).first?.title == "Diary")
    }
}

/// The dark around a window from Record until the recording stops. Runs on the macOS CI jobs,
/// as LaunchTests does: it goes on screen.
@MainActor @Suite(.serialized, .timeLimit(.minutes(2)), .enabled(if: LaunchTests.isAskedFor))
struct WindowSurroundTests {
    static let bounds = CGRect(x: 200, y: 150, width: 300, height: 200)

    /// What the window server would say.
    @MainActor final class Server {
        var place: WindowPlace? = WindowPlace(bounds: bounds)
        var reads = 0
    }

    let engine = RecordingEndTests.Engine()
    let server = Server()
    let toolbar: RecorderToolbarController
    let screen: NSScreen
    var model: RecorderToolbarModel { toolbar.model }
    var surround: SurroundController { toolbar.surround }

    init() throws {
        _ = NSApplication.shared
        screen = try #require(NSScreen.screens.first)
        let defaults = try #require(UserDefaults(suiteName: "WindowSurroundTests-\(UUID().uuidString)"))
        defaults.set(true, forKey: RecorderToolbarModel.screenAskSeenKey)
        let model = RecorderToolbarModel(defaults: defaults)
        model.countdownOn = false
        model.mode = .window
        toolbar = RecorderToolbarController(model: model, defaults: defaults, notifications: NotificationCenter())
        toolbar.engine = engine
        toolbar.readScreen = { .allowed }
        toolbar.follower.read = { [server] _ in
            server.reads += 1
            return server.place
        }
        toolbar.show(takingFocus: false)
    }

    func wait(until done: () -> Bool) async throws {
        for _ in 0..<250 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        #expect(done())
    }

    /// Records a window that is open, which Record checks: the toolbar's own.
    func record() async throws {
        let window = WindowChoice(
            id: UInt32(toolbar.panel.windowNumber), processID: getpid(), app: "Notes", title: "")
        try await wait { WindowPickerController.exists(window) }
        model.window = window
        toolbar.toggleRecording()
        try await wait { model.phase == .recording }
    }

    /// What should be up for a window at `bounds`.
    func panes(_ bounds: CGRect, under covers: [CGRect] = []) -> [SurroundPane] {
        WindowSurround.all(
            around: WindowPlace(bounds: bounds, covers: covers),
            displays: [WindowSurroundPlacesTests.display(screen.frame)],
            mainDisplayHeight: screen.frame.height, spansDisplays: false
        ).map(\.pane)
    }

    func isGone() async throws {
        #expect(surround.shown == nil)
        try await wait { !surround.isOnScreen }
        #expect(toolbar.panel.level == .floating)
    }

    @Test func itIsUpWhileAWindowIsRecordedAndGoesAtStop() async throws {
        engine.holdsStart = true
        engine.holdsStop = true
        #expect(!toolbar.follower.isFollowing)
        let window = WindowChoice(
            id: UInt32(toolbar.panel.windowNumber), processID: getpid(), app: "Notes", title: "")
        try await wait { WindowPickerController.exists(window) }
        model.window = window
        toolbar.toggleRecording()
        try await wait { engine.isStarting != nil }
        #expect(surround.shown == panes(Self.bounds))
        let panel = try #require(surround.panels.first)
        #expect(surround.panels.count == 1)
        #expect(panel.bracketColor == Palette.marker)
        #expect(panel.frame == screen.frame)
        #expect(panel.isVisible && panel.ignoresMouseEvents && !panel.canBecomeKey && !panel.canHide)
        #expect(panel.sharingType == .none)
        #expect(panel.isAccessibilityHidden())
        #expect(panel.level == .statusBar && toolbar.panel.level.rawValue > panel.level.rawValue)
        // On the window's Space only, and not in Mission Control or over a full-screen app.
        #expect(panel.collectionBehavior == [.transient, .ignoresCycle])
        engine.isStarting?.resume(returning: true)
        engine.isStarting = nil
        try await wait { model.phase == .recording }
        #expect(surround.panels == [panel])
        #expect(panel.bracketColor == Palette.splice)
        // It goes at the press, and nothing is read after it.
        toolbar.toggleRecording()
        try await isGone()
        #expect(!toolbar.follower.isFollowing && !toolbar.follower.isFast)
        let reads = server.reads
        try await wait { engine.isStopping != nil }
        engine.isStopping?.resume()
        try await wait { model.phase == .idle }
        #expect(server.reads == reads)
        toolbar.hide()
    }

    @Test func itFollowsTheWindowInTheSamePanel() async throws {
        try await record()
        let panels = surround.panels
        // However long this takes, until it is set back.
        toolbar.follower.settles = .infinity
        for step in 1...5 {
            let bounds = Self.bounds.offsetBy(dx: CGFloat(step) * 10, dy: 5)
            server.place = WindowPlace(bounds: bounds)
            try await wait { surround.shown == panes(bounds) }
            // Read on every frame while it moves.
            #expect(toolbar.follower.isFast)
        }
        // Another window comes in front of it.
        let cover = CGRect(x: 0, y: 0, width: 300, height: 300)
        server.place?.covers = [cover]
        let bounds = try #require(server.place?.bounds)
        try await wait { surround.shown == panes(bounds, under: [cover]) }
        #expect(surround.panels == panels)
        toolbar.follower.settles = 0.1
        // Ten times a second once it stays put, if nobody is pressing a mouse button.
        try await wait { !toolbar.follower.isFast || NSEvent.pressedMouseButtons != 0 }
        #expect(toolbar.follower.isFollowing)
        engine.onEnded?(.nothingFilmed)
        toolbar.hide()
    }

    @Test func nothingIsDarkWhileTheWindowCannotBeSeen() async throws {
        try await record()
        // Minimised, hidden or on another Space.
        server.place = nil
        try await wait { surround.shown == nil }
        try await isGone()
        #expect(model.phase == .recording && toolbar.follower.isFollowing)
        server.place = WindowPlace(bounds: Self.bounds)
        try await wait { surround.shown == panes(Self.bounds) }
        #expect(surround.panels.first?.bracketColor == Palette.splice)
        // As large as its display.
        server.place = WindowPlace(bounds: CGRect(origin: .zero, size: screen.frame.size))
        try await wait { surround.shown == nil }
        server.place = WindowPlace(bounds: Self.bounds)
        try await wait { surround.shown != nil }
        // It closed, and the recording ends by itself a little later.
        server.place = nil
        try await wait { surround.shown == nil }
        engine.onEnded?(.saved(.windowClosed, length: .seconds(5)))
        try await isGone()
        #expect(!toolbar.follower.isFollowing)
        toolbar.hide()
    }

    @Test func aWindowIsNotFollowedWhileADisplayIsRecorded() async throws {
        model.window = WindowChoice(
            id: UInt32(toolbar.panel.windowNumber), processID: getpid(), app: "Notes", title: "")
        model.mode = .display
        toolbar.toggleRecording()
        try await wait { model.phase == .recording }
        #expect(!toolbar.follower.isFollowing && !surround.isOnScreen && server.reads == 0)
        engine.onEnded?(.nothingFilmed)
        toolbar.hide()
    }

    /// Another app's window that moves, with a palette of that app and the windows of a third
    /// app in front of it: the dark follows it and covers the third app's windows, and every frame
    /// of its recording holds nothing but the window's own colour. A sheet on it is recorded, so
    /// it isn't dark. Run by `EditorInFrontTests`.
    func noneOfItIsInTheRecordingButASheetIs() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "clipcut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = try OtherApp()
        defer { app.quit() }
        // Hiding this process's windows would hide those that other tests look for on screen.
        let real = CaptureEngine(folder: folder, ownWindows: OwnWindowSharing { [] })
        toolbar.engine = real
        toolbar.follower.read = WindowFollower.find
        for _ in 0..<1500 where app.windows.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let window = try #require(app.windows.first, "the other app shows no window")
        model.window = WindowPick.choice(for: window)
        app.show("palette")
        let third = try OtherApp()
        defer { third.quit() }
        for _ in 0..<1500 where third.windows.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        third.show("palette")
        try await startRecording()
        // Other tests may have windows of this process there too.
        let covers = { (size: CGSize) in toolbar.follower.place?.covers.filter { $0.size == size }.count ?? 0 }
        try await wait { covers(OtherApp.size) == 1 && covers(OtherApp.paletteSize) == 1 }
        var places: Set<CGFloat> = []
        try await wait {
            if let place = toolbar.follower.place { places.insert(place.bounds.minX) }
            return places.count > 10
        }
        let moved = try #require(toolbar.follower.place)
        #expect(covers(OtherApp.size) == 1 && covers(OtherApp.paletteSize) == 1)
        #expect(
            surround.shown
                == WindowSurround.all(
                    around: moved, displays: toolbar.displays(), mainDisplayHeight: screen.frame.height,
                    spansDisplays: !NSScreen.screensHaveSeparateSpaces
                ).map(\.pane))
        #expect(surround.panels.first?.bracketColor == Palette.splice)
        // Long enough to be filmed if it ever is.
        try await Task.sleep(for: .seconds(1))
        toolbar.stopRecording()
        try await wait { model.phase == .idle }
        let others = try await counts(real.package) { pixel in
            (0..<3).contains { abs(Int(pixel[$0]) - OtherApp.blueGreenRed[$0]) > 24 }
        }
        print("QA recorded window: \(others.count) frames, \(others.max() ?? 0) pixels of another colour at most")
        #expect(others.count > 10)
        #expect(others.allSatisfy { $0 == 0 })

        third.quit()
        app.show("sheet")
        try await wait { app.windows.contains { $0.bounds.size == OtherApp.sheetSize } }
        try await startRecording()
        try await wait {
            toolbar.follower.place != nil && covers(OtherApp.size) == 0 && covers(OtherApp.sheetSize) == 0
                && covers(OtherApp.paletteSize) == 0
        }
        try await Task.sleep(for: .seconds(1))
        toolbar.stopRecording()
        try await wait { model.phase == .idle }
        let red = try await counts(real.package) { $0[2] > 200 && $0[1] < 70 && $0[0] < 70 }
        let sheet = OtherApp.sheetSize.width * OtherApp.sheetSize.height * pow(screen.backingScaleFactor, 2)
        print("QA sheet: \(red.max() ?? 0) red pixels of \(sheet)")
        #expect(CGFloat(red.max() ?? 0) > sheet * 0.8)
        toolbar.hide()
    }

    func startRecording() async throws {
        toolbar.toggleRecording()
        for _ in 0..<500 where model.phase != .recording { try await Task.sleep(for: .milliseconds(20)) }
        try #require(model.phase == .recording)
    }

    /// How many pixels of each frame are `wanted`, given as blue, green, red and alpha.
    func counts(_ package: URL?, _ wanted: (UnsafeRawBufferPointer) -> Bool) async throws -> [Int] {
        let movie = AVURLAsset(url: try #require(package).appending(path: Recorder.videoPath))
        let track = try #require(try await movie.loadTracks(withMediaType: .video).first)
        return try MovieFrames.read(track, of: movie) { buffer, _ in
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddress(buffer))
            var count = 0
            for y in 0..<CVPixelBufferGetHeight(buffer) {
                let row = UnsafeRawBufferPointer(
                    start: base + y * CVPixelBufferGetBytesPerRow(buffer), count: CVPixelBufferGetWidth(buffer) * 4)
                for x in 0..<CVPixelBufferGetWidth(buffer)
                where wanted(UnsafeRawBufferPointer(rebasing: row[x * 4..<x * 4 + 4])) {
                    count += 1
                }
            }
            return count
        }
    }
}

extension EditorInFrontTests {
    /// Here too because of its windows: the capture tests would film them as they move.
    @MainActor @Test(.enabled(if: isAskedFor && CGPreflightScreenCaptureAccess()), .timeLimit(.minutes(2)))
    func theDarkAroundAWindowIsNotInItsRecording() async throws {
        try await WindowSurroundTests().noneOfItIsInTheRecordingButASheetIs()
    }
}

/// The other app, in a process that runs only this.
@Suite struct OtherAppProcess {
    @MainActor @Test(.enabled(if: OtherApp.isThisProcess)) func anotherAppsWindow() async throws {
        try await OtherApp.run()
    }
}

/// An app with a plain blue window that moves, near the top right of the main display. Its blue
/// changes a little with every step, since a window that only moves is hardly filmed.
@MainActor final class OtherApp {
    nonisolated static let key = "CLIPCUT_TEST_OTHER_APP"
    nonisolated static var isThisProcess: Bool { ProcessInfo.processInfo.environment[key] != nil }
    static let blueGreenRed = [204, 102, 51]
    static let size = CGSize(width: 240, height: 180)
    static let sheetSize = CGSize(width: 120, height: 80)
    static let paletteSize = CGSize(width: 60, height: 40)

    private static var step = 0.0

    private let process = TestRun.process(running: "anotherAppsWindow", environment: [OtherApp.key: "1"])
    private let input = Pipe()

    init() throws {
        process.standardInput = input
        // Its lines would read as this run's own.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Its windows, without the palette, front to back.
    var windows: [ScreenWindow] {
        WindowPickerController.screenWindows().filter { $0.processID == process.processIdentifier && $0.layer == 0 }
    }

    /// Shows its "palette" or its "sheet".
    func show(_ name: String) { input.fileHandleForWriting.write(Data("\(name)\n".utf8)) }

    func quit() { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }

    static func run() async throws -> Never {
        // From the run loop, so that the main queue is free: a sheet needs it to appear.
        RunLoop.main.perform { MainActor.assumeIsolated { start() } }
        while true { try await Task.sleep(for: .seconds(60)) }
    }

    private static func blue(more: Int = 0) -> NSColor {
        NSColor(
            srgbRed: CGFloat(blueGreenRed[2]) / 255, green: CGFloat(blueGreenRed[1]) / 255,
            blue: CGFloat(blueGreenRed[0] + more) / 255, alpha: 1)
    }

    private static func start() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let plain = { (rect: NSRect, color: NSColor) in
            let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.hasShadow = false
            window.backgroundColor = color
            return window
        }
        let screen = NSScreen.screens[0].visibleFrame
        let home = NSPoint(x: screen.maxX - 360, y: screen.maxY - 220)
        let window = plain(NSRect(origin: home, size: size), blue())
        let sheet = plain(NSRect(origin: .zero, size: sheetSize), .red)
        // macOS 26 gives a sheet a background of its own.
        let red = NSBox(frame: NSRect(origin: .zero, size: sheetSize))
        red.boxType = .custom
        red.borderWidth = 0
        red.fillColor = .red
        sheet.contentView = red
        let palette = plain(NSRect(origin: NSPoint(x: home.x + 90, y: home.y + 20), size: paletteSize), .yellow)
        palette.level = .floating
        window.orderFrontRegardless()
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                step += 1
                window.setFrameOrigin(NSPoint(x: home.x + 50 * sin(step / 10), y: home.y))
                window.backgroundColor = blue(more: Int(step) % 2 * 6)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        Thread.detachNewThread {
            while let name = readLine() {
                RunLoop.main.perform(inModes: [.common]) {
                    MainActor.assumeIsolated {
                        if name == "sheet" { window.beginSheet(sheet) } else { palette.orderFrontRegardless() }
                    }
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
            // The test has ended without stopping this.
            exit(0)
        }
        app.run()
    }
}

import AppKit
import ClipCutCore
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Testing

@testable import ClipCutCapture

/// ClipCut's own windows (toolbar, countdown, area picker) must never be in a recording,
/// including ones it opens after the recording started, and whether or not it had a
/// window when it started. Checked with a window filled with a marker green, which a
/// screenshot of everything on the display must show and the recording must not.
@Suite(.serialized, .enabled(if: RealCapture.isAskedFor), .timeLimit(.minutes(1)))
struct OwnWindowCaptureTests {
    /// A process the system does not list, as with no window open, cannot be left out, so
    /// the recording does not start. Asked of the system's real list, for a process in it
    /// and one that is not, since whether this test process is listed depends on the
    /// suites running beside it.
    @Test(.enabled(if: RealCapture.isAllowed)) func aProcessThatIsNotListedIsRefused() async throws {
        await KeeperWindow.ensure()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let own = ProcessInfo.processInfo.processIdentifier
        let found = try DisplayCaptureSource.ownApplications(among: content.applications)
        #expect(found.map(\.processID) == [own])
        #expect(throws: CaptureError.ownWindowsNotHidden) {
            try DisplayCaptureSource.ownApplications(among: content.applications, process: -1)
        }
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func windowsOpenedWhileRecordingAreLeftOut() async throws {
        await KeeperWindow.ensure()
        let display = CGMainDisplayID()
        let source = try DisplayCaptureSource(.init(displayID: display, framesPerSecond: 30))
        let samples = try await source.start()
        let started = ContinuousClock.now
        let watching = Task { try await Self.markerFrames(in: samples, since: started) }
        try await Task.sleep(for: .milliseconds(300))

        let window = await MarkerWindow(on: display)
        let opened = ContinuousClock.now - started
        try await Task.sleep(for: .milliseconds(600))
        let asked = ContinuousClock.now - started
        let shown = try await Self.markerInScreenshot(of: display)
        let taken = ContinuousClock.now - started
        print("QA own windows: marker in a screenshot of the display: \(shown)")
        #expect(shown > Self.markerMinimum, "the marker window is not on screen, so this test proves nothing")
        try await Task.sleep(for: .milliseconds(600))
        await window.close()
        await source.stop()

        let (frames, marked) = try await watching.value
        print("QA own windows: \(frames) frames, \(marked.count) with the marker")
        #expect(frames > 0)
        #expect(marked.isEmpty, "window opened \(opened) after the start, screenshot from \(asked) to \(taken)")
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func aWindowOpenBeforeTheStartIsLeftOut() async throws {
        let display = CGMainDisplayID()
        let window = await MarkerWindow(on: display)
        try await Task.sleep(for: .milliseconds(300))
        let source = try DisplayCaptureSource(.init(displayID: display, framesPerSecond: 30))
        let samples = try await source.start()
        let started = ContinuousClock.now
        let watching = Task { try await Self.markerFrames(in: samples, since: started) }
        try await Task.sleep(for: .milliseconds(800))
        let asked = ContinuousClock.now - started
        let shown = try await Self.markerInScreenshot(of: display)
        let taken = ContinuousClock.now - started
        #expect(shown > Self.markerMinimum, "the marker window is not on screen, so this test proves nothing")
        await window.close()
        await source.stop()

        let (frames, marked) = try await watching.value
        #expect(frames > 0)
        #expect(marked.isEmpty, "of \(frames) frames, screenshot from \(asked) to \(taken) after the start")
    }

    /// Window mode films one window wherever it is, its own content included, and the
    /// recording ends when the window closes.
    @Test(.enabled(if: RealCapture.isAllowed)) func aWindowIsFilmedUntilItCloses() async throws {
        let display = CGMainDisplayID()
        var marker: MarkerWindow? = await MarkerWindow(on: display)
        let number = await marker?.window.windowNumber
        let id = CGWindowID(try #require(number))
        let window = DisplayCaptureSource.Window(id: id, processID: getpid())
        let side = await marker!.window.frame.width
        let scale = await marker!.window.backingScaleFactor
        try await Self.wait(for: window, toBeListed: true)
        try await Task.sleep(for: .milliseconds(300))
        note("listed")
        let source = try DisplayCaptureSource(Self.ownWindow(window))
        let samples = try await source.start()
        let clock = ContinuousClock()
        note("started")
        let (filmed, seen) = AsyncStream.makeStream(of: Void.self)
        let watching = Task { () -> (frames: Int, marked: Int, size: (Int, Int)?, ended: CaptureError?) in
            defer { seen.finish() }
            var frames = 0
            var marked = 0
            var size: (Int, Int)?
            do {
                for try await sample in samples {
                    guard case .frame(let frame) = sample else { continue }
                    frames += 1
                    note("frame \(frames) green \(Self.markerSamples(in: frame.pixelBuffer))")
                    size = (CVPixelBufferGetWidth(frame.pixelBuffer), CVPixelBufferGetHeight(frame.pixelBuffer))
                    if Self.markerSamples(in: frame.pixelBuffer) > Self.markerMinimum { marked += 1 }
                    if marked > 0 { seen.finish() }
                }
            } catch let error as CaptureError {
                return (frames, marked, size, error)
            }
            return (frames, marked, size, nil)
        }
        // The window closes once it is in a frame, or once the recording has ended without it.
        for await _ in filmed {}
        note("filmed")
        if bug("wait-800") { try await Task.sleep(for: .milliseconds(800)) }
        await marker?.close()
        marker = nil
        if bug("flush") { await MainActor.run { CATransaction.flush() } }
        note("closed")
        let polling = Task.detached {
            for round in 0..<40 {
                try await Task.sleep(for: .milliseconds(500))
                note("listed \(String(describing: DisplayCaptureSource.windowState(window)))")
                if round == 8 { await MainActor.run { CATransaction.flush() }; note("flushed") }
                if round == 14 { await MainActor.run { autoreleasepool {} }; await source.stop(); note("stopped") }
            }
        }
        defer { polling.cancel() }
        let closed = clock.now
        let result = try await watching.value
        print(
            "QA window: \(result.frames) frames, \(result.marked) with the marker, size \(String(describing: result.size)), "
                + "ended \(clock.now - closed) after the close with \(String(describing: result.ended))")
        #expect(result.frames > 0)
        #expect(result.marked > 0, "the window's own green is in the recording")
        let pixels = Int((side * scale / 2).rounded()) * 2
        #expect(result.size?.0 == pixels)
        #expect(result.ended == .sourceUnavailable("the window closed"))
        #expect(clock.now - closed < .seconds(5))
        await source.stop()
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func aWindowNumberOwnedByAnotherProcessIsNotFilmed() async throws {
        let marker = await MarkerWindow(on: CGMainDisplayID())
        let id = CGWindowID(await marker.window.windowNumber)
        let own = DisplayCaptureSource.Window(id: id, processID: getpid())
        try await Self.wait(for: own, toBeListed: true)
        // The same number, said to belong to another process, as a reused number would.
        let other = DisplayCaptureSource.Window(id: id, processID: getpid() + 1)
        #expect(DisplayCaptureSource.windowBounds(other) == nil)
        let source = try DisplayCaptureSource(Self.ownWindow(other))
        await #expect(throws: CaptureError.sourceUnavailable("the window is not open")) {
            _ = try await source.start()
        }
        await marker.close()
    }

    /// A window made twice as wide, or twice as tall, while it records.
    @Test(.enabled(if: RealCapture.isAllowed), arguments: [(2.0, 1.0), (1.0, 2.0)])
    func aResizedWindowIsScaledToFitFromTheTopLeft(wider: Double, taller: Double) async throws {
        let display = CGMainDisplayID()
        let marker = await MarkerWindow(on: display)
        let window = DisplayCaptureSource.Window(id: CGWindowID(await marker.window.windowNumber), processID: getpid())
        try await Self.wait(for: window, toBeListed: true)
        try await Task.sleep(for: .milliseconds(300))
        let source = try DisplayCaptureSource(Self.ownWindow(window))
        let samples = try await source.start()
        let watching = Task { () -> (size: (Int, Int)?, marker: CGRect?) in
            var last: CaptureFrame?
            for try await sample in samples {
                if case .frame(let frame) = sample { last = frame }
            }
            return (
                last.map { (CVPixelBufferGetWidth($0.pixelBuffer), CVPixelBufferGetHeight($0.pixelBuffer)) },
                last.flatMap { Self.markerBounds(in: $0.pixelBuffer) }
            )
        }
        try await Task.sleep(for: .milliseconds(600))
        // Half the scale, with room on the right or below.
        await MainActor.run {
            var frame = marker.window.frame
            frame.origin.x -= frame.width * (wider - 1) / 2
            frame.origin.y -= frame.height * (taller - 1) / 2
            frame.size.width *= wider
            frame.size.height *= taller
            marker.window.setFrame(frame, display: true)
            CATransaction.flush()
        }
        try await Task.sleep(for: .milliseconds(800))
        let bounds = try #require(DisplayCaptureSource.windowBounds(window))
        await source.stop()
        await marker.close()
        let result = try await watching.value
        let size = try #require(result.size)
        let seen = try #require(result.marker, "the window's green is in the last frame")
        let place = try #require(CaptureRegion.placement(of: bounds, width: size.0, height: size.1))
        // Where pointer positions put the window's corners.
        let expected = CGRect(
            x: (Double(bounds.minX) - place.originX) * place.scale,
            y: (Double(bounds.minY) - place.originY) * place.scale,
            width: Double(bounds.width) * place.scale, height: Double(bounds.height) * place.scale)
        print("QA resized window: frame \(size), marker at \(seen), pointer maths says \(expected)")
        let slack = Double(size.1) / 25
        #expect(abs(seen.minX - expected.minX) < slack && abs(seen.maxX - expected.maxX) < slack)
        #expect(abs(seen.minY - expected.minY) < slack && abs(seen.maxY - expected.maxY) < slack)
    }

    /// The smallest rectangle around the marker green, in pixels, or `nil` with none.
    static func markerBounds(in picture: CVPixelBuffer) -> CGRect? {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard CVPixelBufferGetPlaneCount(picture) == 2, let base = CVPixelBufferGetBaseAddressOfPlane(picture, 1)
        else { return nil }
        let width = CVPixelBufferGetWidthOfPlane(picture, 1)
        let height = CVPixelBufferGetHeightOfPlane(picture, 1)
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 1)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var (left, top, right, bottom) = (width, height, -1, -1)
        for y in 0..<height {
            for x in 0..<width where bytes[y * row + 2 * x] < 80 && bytes[y * row + 2 * x + 1] < 70 {
                (left, top, right, bottom) = (min(left, x), min(top, y), max(right, x), max(bottom, y))
            }
        }
        guard right >= left, bottom >= top else { return nil }
        // Each chroma sample covers two pixels each way.
        return CGRect(x: left * 2, y: top * 2, width: (right - left + 1) * 2, height: (bottom - top + 1) * 2)
    }

    /// A test films a window of its own, which ClipCut never does.
    static func ownWindow(_ window: DisplayCaptureSource.Window) -> DisplayCaptureSource.Configuration {
        var configuration = DisplayCaptureSource.Configuration(window: window, framesPerSecond: 30)
        configuration.allowsOwnWindow = true
        return configuration
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func clipCutsOwnWindowsAreRefused() async throws {
        let marker = await MarkerWindow(on: CGMainDisplayID())
        let window = DisplayCaptureSource.Window(id: CGWindowID(await marker.window.windowNumber), processID: getpid())
        let source = try DisplayCaptureSource(.init(window: window, framesPerSecond: 30))
        await #expect(throws: CaptureError.invalidConfiguration("ClipCut's own windows are not recorded")) {
            _ = try await source.start()
        }
        await marker.close()
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func readingWhereAWindowIsIsCheapAndThrottled() async throws {
        let marker = await MarkerWindow(on: CGMainDisplayID())
        let window = DisplayCaptureSource.Window(id: CGWindowID(await marker.window.windowNumber), processID: getpid())
        while DisplayCaptureSource.windowState(window)?.isOnScreen != true {
            try await Task.sleep(for: .milliseconds(20))
        }
        // One window is asked about, however many are open.
        #expect(DisplayCaptureSource.windowInfo(window.id).count == 1)
        let clock = ContinuousClock()
        let calls = 200
        let each = (0..<calls).map { _ in clock.measure { _ = DisplayCaptureSource.windowState(window) } }.sorted()
        print("QA window state: fastest \(each[0]), median \(each[calls / 2]), slowest \(each[calls - 1]) per read")
        // Other work on the machine makes reads slower and never faster, so the fastest one
        // says what a read costs.
        #expect(each[0] < .milliseconds(2))

        // The pointer listener asks every few milliseconds, but reads at most ten times a second.
        let placement = WindowPlacement(window: window, width: 512, height: 512)
        let first = placement.current(now: 1_000_000_000)
        #expect(first != .nothingShown)
        await marker.close()
        // From here on a read finds no window.
        try await Self.wait(for: window, toBeListed: false)
        #expect(placement.current(now: 1_099_000_000) == first, "read again within 100 ms")
        #expect(placement.current(now: 1_100_000_000) == .nothingShown, "read again after 100 ms: closed")
    }

    /// Waits until the window server lists `window`, or no longer does. That comes a moment
    /// after the window opens or closes, and seconds after on a busy machine, so only the
    /// test's time limit ends the wait.
    static func wait(for window: DisplayCaptureSource.Window, toBeListed listed: Bool) async throws {
        while (DisplayCaptureSource.windowBounds(window) != nil) != listed {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Chroma samples of marker green that make a patch of it, well under the window's own.
    static let markerMinimum = 400

    static func isOwnProcessListed() async throws -> Bool {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let own = ProcessInfo.processInfo.processIdentifier
        return content.applications.contains { $0.processID == own }
    }

    /// A recorded frame that holds a patch of the marker.
    struct MarkedFrame: CustomStringConvertible {
        /// Counted from 1.
        let number: Int
        /// On the recording's clock, and when it was read, counted from the end of the start.
        let time: MediaTime
        let read: Duration
        let samples: Int

        var description: String {
            "frame \(number) at \(Double(time.nanoseconds) / 1e6) ms, read \(read) after the start, "
                + "\(samples) marker samples"
        }
    }

    /// Frames read until the samples end, and those that hold a patch of the marker.
    static func markerFrames(
        in samples: LiveSamples, since started: ContinuousClock.Instant
    ) async throws -> (frames: Int, marked: [MarkedFrame]) {
        var frames = 0
        var marked: [MarkedFrame] = []
        for try await sample in samples {
            guard case .frame(let frame) = sample else { continue }
            let read = ContinuousClock.now - started
            frames += 1
            let green = markerSamples(in: frame.pixelBuffer)
            if green > markerMinimum {
                marked.append(MarkedFrame(number: frames, time: frame.time, read: read, samples: green))
            }
        }
        return (frames, marked)
    }

    /// The marker in a picture of everything on the display, taken in the recording's own
    /// format, so the same check reads both.
    static func markerInScreenshot(of display: CGDirectDisplayID) async throws -> Int {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let screen = try #require(content.displays.first { $0.displayID == display })
        let filter = SCContentFilter(display: screen, excludingWindows: [])
        let settings = SCStreamConfiguration()
        settings.width = Int(screen.width) / 2 * 2
        settings.height = Int(screen.height) / 2 * 2
        settings.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        settings.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.showsCursor = false
        let buffer = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: settings)
        let picture = try #require(buffer.imageBuffer)
        return markerSamples(in: picture)
    }

    /// Chroma samples of a 4:2:0 picture close to marker green. Pure green is far from
    /// neutral on both chroma axes, which a desktop picture or a window frame rarely is.
    static func markerSamples(in picture: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard CVPixelBufferGetPlaneCount(picture) == 2, let base = CVPixelBufferGetBaseAddressOfPlane(picture, 1)
        else { return 0 }
        let width = CVPixelBufferGetWidthOfPlane(picture, 1)
        let height = CVPixelBufferGetHeightOfPlane(picture, 1)
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 1)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var count = 0
        for y in 0..<height {
            for x in 0..<width {
                let cb = bytes[y * row + 2 * x]
                let cr = bytes[y * row + 2 * x + 1]
                if cb < 80, cr < 70 { count += 1 }
            }
        }
        return count
    }
}

/// A borderless window filled with pure green, in the middle of a display and above
/// other windows.
@MainActor final class MarkerWindow {
    static let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    let window: NSWindow

    init(on display: CGDirectDisplayID) {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited { app.setActivationPolicy(.accessory) }
        let screen =
            NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
            } ?? NSScreen.screens[0]
        let side = min(320, screen.frame.width / 3, screen.frame.height / 3)
        let frame = NSRect(x: screen.frame.midX - side / 2, y: screen.frame.midY - side / 2, width: side, height: side)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = Self.green
        window.level = .screenSaver
        window.orderFrontRegardless()
        window.display()
        CATransaction.flush()
    }

    func close() {
        window.orderOut(nil)
        window.close()
    }
}

/// A small window kept open for the rest of the test process, as ClipCut keeps its
/// toolbar, so the system lists the process and its windows can be left out.
@MainActor enum KeeperWindow {
    private static var window: NSWindow?

    static func ensure() async {
        if window == nil {
            let app = NSApplication.shared
            if app.activationPolicy() == .prohibited { app.setActivationPolicy(.accessory) }
            let keeper = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 24, height: 24), styleMask: .borderless, backing: .buffered,
                defer: false)
            keeper.isReleasedWhenClosed = false
            keeper.backgroundColor = .gray
            keeper.orderFrontRegardless()
            keeper.display()
            CATransaction.flush()
            window = keeper
        }
        // The system's list of windows catches up a moment later. The time limit of the test
        // that asks cancels its task.
        while !Task.isCancelled, (try? await OwnWindowCaptureTests.isOwnProcessListed()) != true {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

func note(_ text: String) { print("NOTE \(DispatchTime.now().uptimeNanoseconds / 1_000_000) \(text)") }

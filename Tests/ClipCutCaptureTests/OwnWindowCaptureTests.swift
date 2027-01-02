import AppKit
import ClipCutCore
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Synchronization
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
        let isFilming = Atomic(false)
        let watching = Task {
            try await Self.markerFrames(in: samples, since: started) { isFilming.store(true, ordering: .relaxed) }
        }
        try await Self.wait { isFilming.load(ordering: .relaxed) }
        try await Task.sleep(for: .milliseconds(300))

        let window = await MarkerWindow(on: display)
        let opened = ContinuousClock.now - started
        try await Task.sleep(for: .milliseconds(600))
        let asked = ContinuousClock.now - started
        let shown = try await Self.waitForMarker(on: display)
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
        let before = try await Self.waitForMarker(on: display)
        let source = try DisplayCaptureSource(.init(displayID: display, framesPerSecond: 30))
        let samples = try await source.start()
        let started = ContinuousClock.now
        let isFilming = Atomic(false)
        let watching = Task {
            try await Self.markerFrames(in: samples, since: started) { isFilming.store(true, ordering: .relaxed) }
        }
        try await Self.wait { isFilming.load(ordering: .relaxed) }
        try await Task.sleep(for: .milliseconds(800))
        let asked = ContinuousClock.now - started
        let shown = try await Self.markerInScreenshot(of: display)
        let taken = ContinuousClock.now - started
        #expect(before > Self.markerMinimum, "the marker window was not on screen before the start")
        #expect(shown > Self.markerMinimum, "the marker window is not on screen, so this test proves nothing")
        await window.close()
        await source.stop()

        let (frames, marked) = try await watching.value
        #expect(frames > 0)
        #expect(marked.isEmpty, "of \(frames) frames, screenshot from \(asked) to \(taken) after the start")
    }

    /// The picture that is taken if the stream sends no first one shows just what the stream
    /// would: the chosen part of the display, without ClipCut's own windows.
    @Test(.enabled(if: RealCapture.isAllowed)) func aPictureThatIsAskedForShowsTheAreaWithoutOwnWindows() async throws {
        await KeeperWindow.ensure()
        let display = CGMainDisplayID()
        let marker = await MarkerWindow(on: display)
        // Around the window, with some of the desktop on every side.
        let area = await marker.window.frame.insetBy(dx: -40, dy: -40)
        let before = try await Self.waitForMarker(on: display)
        #expect(before > Self.markerMinimum, "the marker window is not on screen, so this test proves nothing")
        var (off, offIfWhole) = (Double.infinity, 0.0)
        // Another app's window can open or close between the two pictures.
        for _ in 0..<5 where off > 3 {
            let picture = try await Self.askedFor(.init(displayID: display, area: area))
            let whole = try await Self.askedFor(.init(displayID: display))
            #expect(Self.markerSamples(in: picture) <= Self.markerMinimum)
            #expect(Self.markerSamples(in: whole) <= Self.markerMinimum)
            let bounds = CGDisplayBounds(display)
            let part = CGRect(
                x: area.minX / bounds.width, y: 1 - area.maxY / bounds.height, width: area.width / bounds.width,
                height: area.height / bounds.height)
            off = Self.difference(picture, whole, part: part)
            offIfWhole = Self.difference(picture, whole, part: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let after = try await Self.markerInScreenshot(of: display)
        await marker.close()
        print("QA asked for: \(off) levels from the area of the display, \(offIfWhole) from all of it")
        #expect(after > Self.markerMinimum, "the marker window is not on screen, so this test proves nothing")
        #expect(off <= 3)
        #expect(offIfWhole > 3, "the desktop is too plain to tell an area from all of it")
    }

    /// The first frame of a recording whose stream is never started, so sends no picture.
    static func askedFor(_ configuration: DisplayCaptureSource.Configuration) async throws -> CVPixelBuffer {
        let output = DisplayCaptureSource.StreamOutput(channel: SampleChannel {})
        let stream = try await DisplayCaptureSource.makeScreenStream(configuration, output: output)
        defer {
            output.pointer.end()
            output.first.end()
        }
        // As if the stream had said that nothing has changed. From a silent one no picture is taken.
        output.receive(.idle, at: DisplayCaptureSource.StreamOutput.now(), picture: nil)
        await output.first.askNow()
        withExtendedLifetime(stream) {}
        output.queue.sync {}
        try #require(output.channel.hasPicture, "no picture came of the ask")
        var iterator = LiveSamples(output.channel).makeAsyncIterator()
        while let sample = try await iterator.next() {
            if case .frame(let frame) = sample { return frame.pixelBuffer }
        }
        throw CaptureError.interrupted("the samples ended without a picture")
    }

    /// How far apart the brightness of a picture and of `part` of another one is on average,
    /// in levels of 255. `part` is a share of the other one's width and height.
    static func difference(_ picture: CVPixelBuffer, _ other: CVPixelBuffer, part: CGRect) -> Double {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        CVPixelBufferLockBaseAddress(other, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(other, .readOnly)
            CVPixelBufferUnlockBaseAddress(picture, .readOnly)
        }
        guard let one = CVPixelBufferGetBaseAddressOfPlane(picture, 0),
            let two = CVPixelBufferGetBaseAddressOfPlane(other, 0)
        else { return .infinity }
        let (width, height) = (CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
        let (otherWidth, otherHeight) = (CVPixelBufferGetWidth(other), CVPixelBufferGetHeight(other))
        let (row, otherRow) = (
            CVPixelBufferGetBytesPerRowOfPlane(picture, 0), CVPixelBufferGetBytesPerRowOfPlane(other, 0)
        )
        var sum = 0
        for y in 0..<height {
            let share = part.minY + part.height * (Double(y) + 0.5) / Double(height)
            let otherY = min(Int(share * Double(otherHeight)), otherHeight - 1)
            for x in 0..<width {
                let share = part.minX + part.width * (Double(x) + 0.5) / Double(width)
                let otherX = min(Int(share * Double(otherWidth)), otherWidth - 1)
                let a = one.load(fromByteOffset: y * row + x, as: UInt8.self)
                let b = two.load(fromByteOffset: otherY * otherRow + otherX, as: UInt8.self)
                sum += abs(Int(a) - Int(b))
            }
        }
        return Double(sum) / Double(width * height)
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
        try await Self.waitUntilListed(window)
        try await Task.sleep(for: .milliseconds(300))
        let source = try DisplayCaptureSource(Self.ownWindow(window))
        let samples = try await source.start()
        let clock = ContinuousClock()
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
                    size = (CVPixelBufferGetWidth(frame.pixelBuffer), CVPixelBufferGetHeight(frame.pixelBuffer))
                    if frames == 1 { #expect(frame.pixelsPerPoint == Double(scale)) }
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
        await marker?.close()
        marker = nil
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
        try await Self.waitUntilListed(own)
        // The same number, said to belong to another process, as a reused number would.
        let other = DisplayCaptureSource.Window(id: id, processID: getpid() + 1)
        #expect(DisplayCaptureSource.windowBounds(other) == nil)
        let source = try DisplayCaptureSource(Self.ownWindow(other))
        await #expect(throws: CaptureError.sourceUnavailable("the window is not open")) {
            _ = try await source.start()
        }
        await marker.close()
    }

    /// A window made twice as wide, twice as tall, or smaller both ways, while it records.
    @Test(.enabled(if: RealCapture.isAllowed), arguments: [(2.0, 1.0), (1.0, 2.0), (0.5, 0.25)])
    func aResizedWindowIsScaledToFitFromTheTopLeft(wider: Double, taller: Double) async throws {
        let display = CGMainDisplayID()
        let marker = await MarkerWindow(on: display)
        let window = DisplayCaptureSource.Window(id: CGWindowID(await marker.window.windowNumber), processID: getpid())
        try await Self.waitUntilListed(window)
        try await Task.sleep(for: .milliseconds(300))
        let source = try DisplayCaptureSource(Self.ownWindow(window))
        let samples = try await source.start()
        let newest = Mutex<MarkerPicture?>(nil)
        let watching = Task {
            for try await sample in samples {
                guard case .frame(let frame) = sample else { continue }
                let picture = MarkerPicture(frame.pixelBuffer)
                newest.withLock { $0 = picture }
            }
        }
        try await Self.wait { newest.withLock { $0?.marker } != nil }
        let first = newest.withLock { $0?.marker }
        // Half the scale, with room on the right or below, or twice the scale with room below.
        let side = await MainActor.run {
            var frame = marker.window.frame
            frame.origin.x -= frame.width * (wider - 1) / 2
            frame.origin.y -= frame.height * (taller - 1) / 2
            frame.size.width *= wider
            frame.size.height *= taller
            marker.window.setFrame(frame, display: true)
            CATransaction.flush()
            return frame.size
        }
        // The new picture is sent once macOS has drawn it, which takes a while on a busy Mac.
        // One that never comes leaves the old size in the last frame.
        let resized = ContinuousClock.now
        try await Self.wait {
            let bounds = DisplayCaptureSource.windowBounds(window)
            return Self.isAbout(bounds?.size, side) && newest.withLock { $0?.showsWindow(at: bounds) } == true
        }
        let waited = ContinuousClock.now - resized
        // A picture that is right at first has to stay so.
        try await Task.sleep(for: .milliseconds(800))
        let now = DisplayCaptureSource.windowBounds(window)
        await source.stop()
        await marker.close()
        try await watching.value
        let bounds = try #require(now)
        let last = try #require(newest.withLock { $0 })
        let expected = try #require(last.place(of: bounds))
        print("QA resized window: after \(waited), \(last), pointer maths says \(expected)")
        #expect(first != nil, "no picture came before the resize")
        #expect(Self.isAbout(bounds.size, side))
        #expect(last.showsWindow(at: bounds), "\(last), expected \(expected), \(waited) after the resize")
    }

    /// A window attached to the recorded one, as a sheet is, reaches past its left edge and its
    /// top, and a part of it is inside. The window keeps its size and place, which is also where
    /// pointer positions put it, and what is inside is recorded. Also when it closes just after
    /// another window of the app has opened, which has all that is filmed measured again.
    @Test(.enabled(if: RealCapture.isAllowed), arguments: [nil, 60, 90, 120, 150, 180])
    func whatReachesOutOfAWindowIsCutOff(afterAnotherOpened milliseconds: Int?) async throws {
        let marker = await MarkerWindow(on: CGMainDisplayID())
        let window = DisplayCaptureSource.Window(id: CGWindowID(await marker.window.windowNumber), processID: getpid())
        try await Self.waitUntilListed(window)
        try await Task.sleep(for: .milliseconds(300))
        var configuration = Self.ownWindow(window)
        configuration.longestHold = 20_000_000_000
        let source = try DisplayCaptureSource(configuration)
        let samples = try await source.start()
        let pictures = Mutex<[(picture: MarkerPicture, marked: Int)]>([])
        let watching = Task {
            for try await sample in samples {
                guard case .frame(let frame) = sample else { continue }
                let picture = (MarkerPicture(frame.pixelBuffer), Self.markerSamples(in: frame.pixelBuffer))
                pictures.withLock { $0.append(picture) }
            }
        }
        try await Self.wait { pictures.withLock { $0.last?.picture.marker } != nil }
        let whole = pictures.withLock { $0.last?.marked } ?? 0
        let attached = await MainActor.run {
            let frame = marker.window.frame
            let attached = NSWindow(
                contentRect: NSRect(x: frame.minX - 60, y: frame.maxY - 50, width: 120, height: 90),
                styleMask: .borderless, backing: .buffered, defer: false)
            attached.isReleasedWhenClosed = false
            attached.backgroundColor = .red
            attached.level = marker.window.level
            marker.window.addChildWindow(attached, ordered: .above)
            CATransaction.flush()
            return attached
        }
        // The corner that is inside covers some of the green.
        try await Self.wait { pictures.withLock { ($0.last?.marked ?? whole) < whole * 99 / 100 } }
        try await Task.sleep(for: .milliseconds(500))
        let bounds = try #require(DisplayCaptureSource.windowBounds(window))
        let during = pictures.withLock { $0 }
        let other = await MainActor.run { () -> NSWindow? in
            guard milliseconds != nil else { return nil }
            let frame = marker.window.frame
            let other = NSWindow(
                contentRect: NSRect(x: frame.maxX - 20, y: frame.minY - 60, width: 100, height: 70),
                styleMask: .borderless, backing: .buffered, defer: false)
            other.isReleasedWhenClosed = false
            other.orderFrontRegardless()
            CATransaction.flush()
            return other
        }
        if let milliseconds { try await Task.sleep(for: .milliseconds(milliseconds)) }
        await MainActor.run {
            marker.window.removeChildWindow(attached)
            attached.close()
            CATransaction.flush()
        }
        try await Self.wait { pictures.withLock { ($0.last?.marked ?? 0) >= whole * 999 / 1000 } }
        try await Task.sleep(for: .milliseconds(500))
        await source.stop()
        await other?.close()
        await marker.close()
        try await watching.value
        // From when the window was first in a frame.
        let all = pictures.withLock { Array($0.drop { $0.picture.marker == nil }) }
        let wrong = all.filter { !$0.picture.showsWindow(at: bounds) }
        print(
            "QA attached window: \(during.count) then \(all.count) frames, \(wrong.count) with the window elsewhere, "
                + "last \(all.last as Any)")
        #expect((during.last?.marked ?? whole) < whole * 99 / 100, "the attached window is not in the recording")
        #expect((all.last?.marked ?? 0) >= whole * 999 / 1000, "the attached window is still in the recording")
        #expect(wrong.isEmpty, "\(wrong.first as Any)")
    }

    /// Whether a window has the size it was given, to a point: the system can round it.
    static func isAbout(_ size: CGSize?, _ asked: CGSize) -> Bool {
        size.map { abs($0.width - asked.width) <= 1 && abs($0.height - asked.height) <= 1 } ?? false
    }

    /// The size of a frame, and where the marker window is in it.
    struct MarkerPicture: Sendable {
        let width: Int
        let height: Int
        let marker: CGRect?

        init(_ picture: CVPixelBuffer) {
            width = CVPixelBufferGetWidth(picture)
            height = CVPixelBufferGetHeight(picture)
            marker = OwnWindowCaptureTests.markerBounds(in: picture)
        }

        /// Where pointer positions put the corners of a window at `bounds`.
        func place(of bounds: CGRect) -> CGRect? {
            guard let place = CaptureRegion.placement(of: bounds, width: width, height: height) else { return nil }
            return CGRect(
                x: (Double(bounds.minX) - place.originX) * place.scale,
                y: (Double(bounds.minY) - place.originY) * place.scale,
                width: Double(bounds.width) * place.scale, height: Double(bounds.height) * place.scale)
        }

        /// Whether each side of the marker is where pointer positions put it.
        func showsWindow(at bounds: CGRect?) -> Bool {
            guard let marker, let expected = bounds.flatMap(place) else { return false }
            let slack = Double(height) / 25
            return abs(marker.minX - expected.minX) < slack && abs(marker.maxX - expected.maxX) < slack
                && abs(marker.minY - expected.minY) < slack && abs(marker.maxY - expected.maxY) < slack
        }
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
        #expect(DisplayCaptureSource.isOnAwakeDisplay(try #require(DisplayCaptureSource.windowBounds(window))))
        #expect(DisplayCaptureSource.isOnAwakeDisplay(CGRect(x: -90_000, y: -90_000, width: 10, height: 10)))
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
        // From here on a read finds no window on screen, though it may still be listed.
        while DisplayCaptureSource.windowState(window)?.isOnScreen == true {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(placement.current(now: 1_099_000_000) == first, "read again within 100 ms")
        #expect(placement.current(now: 1_100_000_000) == .nothingShown, "read again after 100 ms: closed")
    }

    /// Waits until the window server lists `window`. That comes a moment after it opens, and
    /// can take seconds on a busy machine, so only the test's time limit ends the wait.
    static func waitUntilListed(_ window: DisplayCaptureSource.Window) async throws {
        while DisplayCaptureSource.windowBounds(window) == nil {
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
    /// `onFrame` is called after each frame.
    static func markerFrames(
        in samples: LiveSamples, since started: ContinuousClock.Instant, onFrame: () -> Void = {}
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
            onFrame()
        }
        return (frames, marked)
    }

    /// Waits until `holds`, for up to 20 seconds. A test checks what it waited for once it has
    /// stopped the recording and closed its window, so neither is left for the next test.
    static func wait(until holds: () -> Bool) async throws {
        let asked = ContinuousClock.now
        while !holds(), ContinuousClock.now - asked < .seconds(20) { try await Task.sleep(for: .milliseconds(20)) }
    }

    /// Takes screenshots until the marker is in one, for up to 20 seconds: a window can take
    /// a while to be on screen. Returns how much of it the last one showed.
    static func waitForMarker(on display: CGDirectDisplayID) async throws -> Int {
        let asked = ContinuousClock.now
        while true {
            let shown = try await markerInScreenshot(of: display)
            if shown > markerMinimum || ContinuousClock.now - asked > .seconds(20) { return shown }
            try await Task.sleep(for: .milliseconds(100))
        }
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

/// The test process as an app that can show windows. What shows one or listens for events
/// starts it first. When a listener ran before that, macOS did not list the first window made
/// after it, and a test that films that window waited for good.
@MainActor enum TestApp {
    static func start() {
        let app = NSApplication.shared
        if app.activationPolicy() == .prohibited { app.setActivationPolicy(.accessory) }
    }
}

/// A borderless window filled with pure green, in the middle of a display and above
/// other windows.
@MainActor final class MarkerWindow {
    static let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
    let window: NSWindow

    init(on display: CGDirectDisplayID) {
        TestApp.start()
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
            TestApp.start()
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

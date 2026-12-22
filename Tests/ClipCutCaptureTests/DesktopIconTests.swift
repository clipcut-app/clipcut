import ClipCutCore
import CoreGraphics
import CoreVideo
import Foundation
import ScreenCaptureKit
import Synchronization
import Testing

@testable import ClipCutCapture

struct DesktopIconWatchTests {
    /// The looks at which an update was made, and the windows that were left out before it.
    private struct Updates: Equatable {
        var looks: [Int] = []
        var before: [Set<CGWindowID>] = []
    }

    /// Follows `looks`, and answers each update with the next of `answers`, or the last one.
    private func follow(
        _ looks: [Set<CGWindowID>], leftOut: Set<CGWindowID>, answers: [Result<Set<CGWindowID>, CaptureError>]
    ) async -> Updates {
        var look = 0
        var updates = Updates()
        await DesktopIconWatch.follow(leftOut: leftOut) {
            looks[look - 1]
        } update: { open, before in
            #expect(open == looks[look - 1])
            updates.looks.append(look)
            updates.before.append(before)
            return try answers[min(updates.looks.count, answers.count) - 1].get()
        } wait: {
            guard look < looks.count else { throw CancellationError() }
            look += 1
        }
        return updates
    }

    /// Finder quits and comes back with a new window. The first update fails, the second
    /// comes before the system lists the window, and the third leaves it out.
    @Test func aNewWindowIsLeftOutOnceTheSystemHasIt() async {
        let updates = await follow(
            [[1], [], [2], [2], [2], [2], [2], [2], [2], [2, 3], [2, 3]], leftOut: [1],
            answers: [.failure(.interrupted("busy")), .success([]), .success([2]), .success([2, 3])])
        #expect(updates == Updates(looks: [3, 5, 9, 10], before: [[1], [1], [], [2]]))
    }

    /// A window that opens meanwhile does not wait for the next try.
    @Test func aWindowThatNeverGetsListedIsAskedForLessAndLess() async {
        let one = [Set<CGWindowID>](repeating: [1], count: 32)
        let two = [Set<CGWindowID>](repeating: [1, 2], count: 3)
        let updates = await follow(one + two, leftOut: [], answers: [.success([])])
        #expect(updates.looks == [1, 3, 7, 15, 23, 31, 33, 35])
    }

    @Test func theLooksStopAtTheEnd() async throws {
        let looks = Mutex(0)
        let watch = DesktopIconWatch()
        watch.start(leftOut: []) {
            looks.withLock { $0 += 1 }
            return []
        } update: { _, leftOut in
            leftOut
        }
        let limit = ContinuousClock.now + .seconds(20)
        while looks.withLock({ $0 }) == 0, ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        watch.end()
        // One can be under way.
        try await Task.sleep(for: .milliseconds(100))
        let atTheEnd = looks.withLock { $0 }
        #expect(atTheEnd > 0)
        try await Task.sleep(for: DesktopIconWatch.pause * 3)
        #expect(looks.withLock { $0 } == atTheEnd)
    }

    /// Window 3 gets its level only after it is first seen, and 4 is never one with icons.
    @Test func onlyNewWindowsAreLookedAt() {
        let open = Mutex<Set<CGWindowID>>([1, 2])
        let icons = Mutex<Set<CGWindowID>>([1])
        let asked = Mutex<[Set<CGWindowID>]>([])
        let windows = DesktopIconWindows {
            open.withLock { $0 }
        } icons: { windows in
            asked.withLock { $0.append(windows) }
            return icons.withLock { $0.intersection(windows) }
        }
        #expect(windows.now() == [1])
        #expect(windows.now() == [1])
        #expect(windows.now() == [1])
        open.withLock { $0 = [2, 3, 4] }
        #expect(windows.now() == [])
        icons.withLock { $0 = [3] }
        #expect(windows.now() == [3])
        #expect(windows.now() == [3])
        #expect(asked.withLock { $0 } == [[1, 2], [1, 2], [3, 4], [3, 4]])
    }

    @Test func nothingIsWatchedAfterTheEnd() async throws {
        let watch = DesktopIconWatch()
        watch.end()
        watch.start(leftOut: []) {
            Issue.record("looked for windows after the end")
            return []
        } update: { _, leftOut in
            leftOut
        }
        try await Task.sleep(for: DesktopIconWatch.pause * 2)
    }
}

/// Records the desktop with a file on it. Finder's window with the icons is looked at on its
/// own first, to know where on the screen an icon is.
extension OwnWindowCaptureTests {
    @Test(.enabled(if: RealCapture.isAllowed)) func findersIconWindowsAreFound() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let numbers = DesktopIconWindows().now()
        let found = content.windows.filter { numbers.contains($0.windowID) }
        print("QA desktop icons: \(found.count) windows")
        let display = CGDisplayBounds(CGMainDisplayID())
        #expect(found.contains { $0.frame == display })
        #expect(found.allSatisfy { $0.owningApplication?.bundleIdentifier == "com.apple.finder" })
        #expect(found.allSatisfy { $0.windowLayer < 0 }, "an ordinary window of Finder's is among them")
    }

    @Test(.enabled(if: RealCapture.isAllowed)) func desktopIconsAreLeftOutWhenAsked() async throws {
        try await Self.withFileOnDesktop { icons in
            var everywhere: [CGPoint] = []
            for y in 0..<36 {
                for x in 0..<64 {
                    everywhere.append(CGPoint(x: (Double(x) + 0.5) / 64, y: (Double(y) + 0.5) / 36))
                }
            }
            let settings = DisplayCaptureSource.Configuration(displayID: CGMainDisplayID(), framesPerSecond: 30)
            var hiding = settings
            hiding.hidesDesktopIcons = true
            let shown = try #require(try await Self.brightness(settings, at: icons + everywhere).last)
            let hidden = try #require(try await Self.brightness(hiding, at: icons + everywhere).last)
            let gone = Self.changed(shown.prefix(icons.count), hidden.prefix(icons.count))
            let elsewhere = Self.changed(shown.dropFirst(icons.count), hidden.dropFirst(icons.count))
            print("QA desktop icons: \(gone) of \(icons.count) points on icons changed, \(elsewhere) of the screen")
            #expect(gone > 0.5)
            // The desktop picture, the menu bar and other apps' windows stay.
            #expect(elsewhere < 0.1)
        }
    }

    /// Finder's window is only given as one with icons once the recording runs, as its new
    /// window is after Finder restarts.
    @Test(.enabled(if: RealCapture.isAllowed)) func iconsInAWindowThatOpensWhileRecordingAreLeftOut() async throws {
        try await Self.withFileOnDesktop { icons in
            let isOpen = Mutex(false)
            let looks = Mutex(0)
            let recorded = try await Self.brightness(
                .init(displayID: CGMainDisplayID(), framesPerSecond: 30, hidesDesktopIcons: true), at: icons,
                iconWindows: {
                    looks.withLock { $0 += 1 }
                    return isOpen.withLock { $0 } ? DesktopIconWindows().now() : []
                },
                during: { isOpen.withLock { $0 = true } })
            let gone = try Self.changed(#require(recorded.first)[...], #require(recorded.last)[...])
            print("QA desktop icons: \(gone) of \(icons.count) points on icons changed while recording")
            #expect(gone > 0.5)
            // Nothing goes on looking once the recording has stopped.
            try await Task.sleep(for: .milliseconds(100))
            let atTheEnd = looks.withLock { $0 }
            try await Task.sleep(for: DesktopIconWatch.pause * 3)
            #expect(looks.withLock { $0 } == atTheEnd)
        }
    }

    /// Calls `body` with the places on the main display where an icon is, from 0 to 1.
    static func withFileOnDesktop(_ body: ([CGPoint]) async throws -> Void) async throws {
        await KeeperWindow.ensure()
        let file = URL(filePath: NSHomeDirectory()).appending(path: "Desktop/clipcut-\(UUID().uuidString)")
        try Data(count: 64).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        // Finder draws a new file a moment later. Icons fade in, so the last look counts.
        let end = ContinuousClock.now + .seconds(20)
        var icons: [CGPoint] = []
        while icons.isEmpty, ContinuousClock.now < end {
            try await Task.sleep(for: .seconds(1))
            icons = try await placesOfIcons()
        }
        try #require(!icons.isEmpty, "Finder has drawn no icon, so this test proves nothing")
        try await Task.sleep(for: .seconds(1))
        try await body(placesOfIcons())
    }

    /// Where Finder's window with the icons, taken on its own, has something drawn in it.
    static func placesOfIcons() async throws -> [CGPoint] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let numbers = DesktopIconWindows().now()
        let display = CGDisplayBounds(CGMainDisplayID())
        guard let window = content.windows.first(where: { numbers.contains($0.windowID) && $0.frame == display })
        else { return [] }
        let settings = SCStreamConfiguration()
        settings.width = Int(display.width)
        settings.height = Int(display.height)
        settings.backgroundColor = .clear
        settings.showsCursor = false
        let picture = try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: settings)
        // Drawn into memory of a known layout, to read how solid each point is.
        let (width, height) = (picture.width, picture.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        var places: [CGPoint] = []
        for y in stride(from: 2, to: height, by: 4) {
            for x in stride(from: 2, to: width, by: 4) where pixels[(y * width + x) * 4 + 3] > 230 {
                places.append(CGPoint(x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height)))
            }
        }
        return places
    }

    /// The brightness at `places` in each frame of a recording of about three seconds.
    /// `during` is called once the first frame is in.
    static func brightness(
        _ configuration: DisplayCaptureSource.Configuration, at places: [CGPoint],
        iconWindows: @escaping @Sendable () -> Set<CGWindowID> = DesktopIconWindows().now,
        during: @Sendable () -> Void = {}
    ) async throws -> [[UInt8]] {
        let source = try DisplayCaptureSource(configuration) { configuration, output async throws(CaptureError) in
            try await DisplayCaptureSource.makeScreenStream(configuration, output: output, iconWindows: iconWindows)
        }
        let samples = try await source.start()
        let (first, seen) = AsyncStream.makeStream(of: Void.self)
        let watching = Task { () -> [[UInt8]] in
            defer { seen.finish() }
            var frames: [[UInt8]] = []
            for try await sample in samples {
                guard case .frame(let frame) = sample else { continue }
                frames.append(brightness(of: frame.pixelBuffer, at: places))
                seen.finish()
            }
            return frames
        }
        for await _ in first {}
        during()
        try await Task.sleep(for: .seconds(3))
        await source.stop()
        return try await watching.value
    }

    static func brightness(of picture: CVPixelBuffer, at places: [CGPoint]) -> [UInt8] {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(picture, 0) else { return [] }
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let (width, height) = (CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        return places.map { place in
            let (x, y) = (Int(place.x * Double(width)), Int(place.y * Double(height)))
            return bytes[y * row + x]
        }
    }

    /// The share of places whose brightness differs, from 0 to 1.
    static func changed(_ before: ArraySlice<UInt8>, _ after: ArraySlice<UInt8>) -> Double {
        let differing = zip(before, after).count { abs(Int($0) - Int($1)) > 8 }
        return Double(differing) / Double(max(before.count, 1))
    }
}

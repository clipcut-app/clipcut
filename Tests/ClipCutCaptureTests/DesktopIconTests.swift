import ClipCutCore
import CoreGraphics
import CoreVideo
import Foundation
import ScreenCaptureKit
import Synchronization
import Testing

@testable import ClipCutCapture

struct DesktopIconWatchTests {
    /// Finder quits and comes back with a new window. The first update fails, the second
    /// comes before the system lists the window, and the third leaves it out.
    @Test func aNewWindowIsLeftOutOnceTheSystemHasIt() async {
        var looks: [Set<CGWindowID>] = [[1], [], [2], [2], [2], [2], [2, 3]]
        var updates: [Result<Set<CGWindowID>, CaptureError>] = [
            .failure(.interrupted("busy")), .success([]), .success([2]), .success([2, 3]),
        ]
        var pauses: [Duration] = []
        await DesktopIconWatch.follow(leftOut: [1]) {
            looks.removeFirst()
        } update: {
            try updates.removeFirst().get()
        } wait: { pause in
            guard !looks.isEmpty else { throw CancellationError() }
            pauses.append(pause)
        }
        #expect(updates.isEmpty)
        let short = DesktopIconWatch.pause
        #expect(pauses == [short, short, short, short * 2, short * 4, short, short])
    }

    @Test func aWindowThatNeverGetsListedIsAskedForLessAndLess() async {
        var pauses: [Duration] = []
        await DesktopIconWatch.follow(leftOut: []) {
            [1]
        } update: {
            []
        } wait: { pause in
            guard pauses.count < 7 else { throw CancellationError() }
            pauses.append(pause)
        }
        #expect(pauses.first == DesktopIconWatch.pause)
        #expect(pauses.suffix(2) == [DesktopIconWatch.longestPause, DesktopIconWatch.longestPause])
    }

    @Test func nothingIsWatchedAfterTheEnd() async throws {
        let watch = DesktopIconWatch()
        watch.end()
        watch.start(leftOut: []) {
            Issue.record("looked for windows after the end")
            return []
        } update: {
            []
        }
        try await Task.sleep(for: DesktopIconWatch.pause * 2)
    }
}

/// Records the desktop with a file on it. Finder's window with the icons is looked at on its
/// own first, to know where on the screen an icon is.
extension OwnWindowCaptureTests {
    @Test(.enabled(if: RealCapture.isAllowed)) func findersIconWindowsAreFound() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let numbers = DesktopIconWatch.openWindows()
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
            let recorded = try await Self.brightness(
                .init(displayID: CGMainDisplayID(), framesPerSecond: 30, hidesDesktopIcons: true), at: icons,
                iconWindows: { isOpen.withLock { $0 } ? DesktopIconWatch.openWindows() : [] },
                during: { isOpen.withLock { $0 = true } })
            let gone = try Self.changed(#require(recorded.first)[...], #require(recorded.last)[...])
            print("QA desktop icons: \(gone) of \(icons.count) points on icons changed while recording")
            #expect(gone > 0.5)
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
        let numbers = DesktopIconWatch.openWindows()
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
        iconWindows: @escaping @Sendable () -> Set<CGWindowID> = DesktopIconWatch.openWindows,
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
        let all = try await watching.value
        let ends = (all.first?.prefix(24) ?? [], all.last?.prefix(24) ?? [])
        print("TRIAL \(all.count) frames, \(places.count) places, first \(ends.0), last \(ends.1)")
        return all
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

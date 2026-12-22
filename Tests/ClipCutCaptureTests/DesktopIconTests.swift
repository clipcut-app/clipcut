import ClipCutCore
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

/// What a real screen can show without icons on it, which a CI machine's desktop never has:
/// the windows are found, and a window of another app is left out while all else stays.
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

    /// With the icons left out, the desktop picture, the menu bar and other apps' windows stay.
    @Test(.enabled(if: RealCapture.isAllowed)) func onlyTheIconsAreLeftOut() async throws {
        await KeeperWindow.ensure()
        let all = try await Self.brightness(.init(displayID: CGMainDisplayID(), framesPerSecond: 30))
        let hidden = try await Self.brightness(
            .init(displayID: CGMainDisplayID(), framesPerSecond: 30, hidesDesktopIcons: true))
        let changed = try Self.changed(#require(all.last), #require(hidden.last))
        print("QA desktop icons: \(changed) of the picture differs with the icons left out")
        #expect(changed < 0.1)
    }

    /// The window with the desktop picture stands in for one with icons, because its going
    /// can be seen. It is only listed as one once the recording runs, as Finder's new window
    /// is after Finder restarts.
    @Test(.enabled(if: RealCapture.isAllowed)) func aWindowOfAnotherAppIsLeftOutWhileRecording() async throws {
        await KeeperWindow.ensure()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let display = CGDisplayBounds(CGMainDisplayID())
        let pictures = content.windows.filter {
            $0.windowLayer < 0 && $0.frame == display && $0.owningApplication?.bundleIdentifier == "com.apple.dock"
        }
        let numbers = Set(pictures.map(\.windowID))
        try #require(!numbers.isEmpty, "the desktop picture's window was not found")
        let isOpen = Mutex(false)
        let recorded = try await Self.brightness(
            .init(displayID: CGMainDisplayID(), framesPerSecond: 30, hidesDesktopIcons: true),
            iconWindows: { isOpen.withLock { $0 } ? numbers : [] },
            during: { isOpen.withLock { $0 = true } })
        let changed = try Self.changed(#require(recorded.first), #require(recorded.last))
        print("QA desktop icons: \(changed) of the picture went with the desktop picture's window")
        #expect(changed > 0.5)
    }

    /// The brightness across each frame of a recording of about two seconds. `during` is
    /// called once the first frame is in.
    static func brightness(
        _ configuration: DisplayCaptureSource.Configuration,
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
                frames.append(brightness(of: frame.pixelBuffer))
                seen.finish()
            }
            return frames
        }
        for await _ in first {}
        during()
        try await Task.sleep(for: .seconds(2))
        await source.stop()
        return try await watching.value
    }

    /// The brightness at 64 by 36 points spread over a picture.
    static func brightness(of picture: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(picture, 0) else { return [] }
        let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
        let (width, height) = (CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        return (0..<36).flatMap { y in
            (0..<64).map { x in bytes[(2 * y + 1) * height / 72 * row + (2 * x + 1) * width / 128] }
        }
    }

    /// The share of points whose brightness differs, from 0 to 1.
    static func changed(_ before: [UInt8], _ after: [UInt8]) -> Double {
        let differing = zip(before, after).count { abs(Int($0) - Int($1)) > 8 }
        return Double(differing) / Double(max(before.count, 1))
    }
}

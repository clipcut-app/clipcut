import CoreGraphics
import Foundation
import Testing

@testable import ClipCutCapture

@Suite(.serialized) struct LossTrial {
    @Test func manyStarts() async throws {
        await KeeperWindow.ensure()
        let yes = (0..<24).map { _ in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/yes")
            process.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
            return process
        }
        for process in yes { try process.run() }
        defer { for process in yes { process.terminate() } }
        let window = await MarkerWindow(on: CGMainDisplayID())
        let id = DisplayCaptureSource.Window(id: CGWindowID(await window.window.windowNumber), processID: getpid())
        try await OwnWindowCaptureTests.waitUntilListed(id)
        let clock = ContinuousClock()
        let begun = clock.now
        var (count, asked, failed) = (0, [Duration](), 0)
        var slowest = Duration.zero
        while clock.now - begun < .seconds(270), failed < 8 {
            count += 1
            let isWindow = count.isMultiple(of: 3)
            let source = try DisplayCaptureSource(
                isWindow
                    ? OwnWindowCaptureTests.ownWindow(id)
                    : .init(displayID: CGMainDisplayID(), area: CGRect(x: 100, y: 120, width: 400, height: 300), framesPerSecond: 30))
            let samples = try await source.start()
            let started = clock.now
            do {
                for try await sample in samples { if case .frame = sample { break } }
                let took = clock.now - started
                slowest = max(slowest, took)
                if took > .milliseconds(240) {
                    asked.append(took)
                    print("LOSS \(count) \(isWindow ? "window" : "area"): the picture came after \(took)")
                }
            } catch {
                failed += 1
                print("LOSS \(count) \(isWindow ? "window" : "area"): \(error) after \(clock.now - started)")
            }
            await source.stop()
        }
        await window.close()
        print("LOSS in all: \(count) starts, \(asked.count) later than 240 ms, slowest \(slowest), \(failed) without a picture")
    }
}

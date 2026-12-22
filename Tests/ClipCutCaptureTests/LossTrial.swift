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
        // Every how many starts films the window, and the pause after a stop.
        let phases: [(String, Int, Duration)] = [
            ("windows only", 1, .zero), ("windows only, paused", 1, .milliseconds(700)),
            ("alternating", 2, .zero), ("alternating, paused", 2, .milliseconds(700)),
        ]
        for (name, every, pause) in phases {
            let begun = clock.now
            var (count, asked, failed) = (0, 0, 0)
            while clock.now - begun < .seconds(110), failed < 4 {
                count += 1
                let isWindow = count.isMultiple(of: every)
                let source = try DisplayCaptureSource(
                    isWindow
                        ? OwnWindowCaptureTests.ownWindow(id)
                        : .init(
                            displayID: CGMainDisplayID(), area: CGRect(x: 100, y: 120, width: 400, height: 300),
                            framesPerSecond: 30))
                let samples = try await source.start()
                let started = clock.now
                do {
                    for try await sample in samples { if case .frame = sample { break } }
                    let took = clock.now - started
                    if took > .milliseconds(240) {
                        asked += 1
                        print("LOSS \(name) \(count) \(isWindow ? "window" : "area"): the picture came after \(took)")
                    }
                } catch {
                    failed += 1
                    let state = DisplayCaptureSource.windowState(id)
                    print("LOSS \(name) \(count) \(isWindow ? "window" : "area"): \(error) after \(clock.now - started), window \(String(describing: state))")
                }
                await source.stop()
                if pause > .zero { try await Task.sleep(for: pause) }
            }
            print("LOSS === \(name): \(count) starts, \(asked) later than 240 ms, \(failed) without a picture")
        }
        await window.close()
    }
}

import Darwin
import Foundation
import Synchronization
import Testing

/// TEMPORARY: writes how long the main thread, and a line of output, take during the run.
@Suite struct MainThreadProbe {
    @Test func trialProbe() {
        guard let path = ProcessInfo.processInfo.environment["CLIPCUT_PROBE"] else { return }
        let file = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        let clock = ContinuousClock()
        let start = clock.now
        @Sendable func note(_ text: String) {
            let seconds = Double((clock.now - start).components.seconds)
            let line = "PROBE \(seconds) \(text)\n"
            _ = line.withCString { write(file, $0, strlen($0)) }
        }
        for (name, output) in [("stdout", STDOUT_FILENO), ("stderr", STDERR_FILENO)] {
            Thread.detachNewThread {
                while true {
                    let before = clock.now
                    _ = write(output, "\n", 1)
                    let took = clock.now - before
                    if took > .milliseconds(20) { note("\(name) write \(took)") }
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
        Thread.detachNewThread {
            while true {
                let before = clock.now
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let took = clock.now - before
                if took > .milliseconds(200) { note("main \(took)") }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
        Thread.detachNewThread {
            while true {
                let before = clock.now
                let done = DispatchSemaphore(value: 0)
                Task.detached { done.signal() }
                done.wait()
                let took = clock.now - before
                if took > .milliseconds(200) { note("pool \(took)") }
                Thread.sleep(forTimeInterval: 0.1)
            }
        }
    }
}

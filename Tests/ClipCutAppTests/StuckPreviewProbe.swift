import AVFoundation
import ClipCutCore
import Foundation
import QuartzCore
import Testing

@testable import ClipCutApp

/// Not for main. Repeats the test of #445 on a busy Mac and prints every step of a slow round.
extension PreviewMovieTests {
    @Test func stuckPreview() async throws {
        let stop = Stop()
        for _ in 0..<8 {
            Thread.detachNewThread {
                var x = 1.0
                while !stop.isSet { for _ in 0..<100_000 { x = (x * 1.000001).truncatingRemainder(dividingBy: 7) } }
                if x < 0 { print(x) }
            }
        }
        defer { stop.isSet = true }
        let end = ContinuousClock.now + .seconds(840)
        var (rounds, slow, longest) = (0, 0, 0.0)
        while ContinuousClock.now < end, slow < 12 {
            for time in [Int64(730), 1_220] {
                rounds += 1
                var lines: [String] = []
                let began = CACurrentMediaTime()
                let movie = try await PreviewMovie(url: movieURL)
                movie.trace = { lines.append(String(format: "%.1f ", (CACurrentMediaTime() - began) * 1000) + $0) }
                try show(Timeline(sourceDuration: .milliseconds(2_000)), in: movie)
                var worst = 0.0
                func wait(_ name: String, for time: MediaTime) async throws {
                    let start = CACurrentMediaTime()
                    let sought = Flag()
                    movie.seek(to: time) { sought.isSet = true }
                    while CACurrentMediaTime() - start < 6 {
                        if sought.isSet, let frame = movie.frame(forHostTime: CACurrentMediaTime()), frame.time <= time,
                            time - frame.time < .milliseconds(100)
                        {
                            break
                        }
                        try await Task.sleep(for: .milliseconds(1))
                    }
                    let took = CACurrentMediaTime() - start
                    worst = max(worst, took)
                    lines.append("\(name) took \(took), ended \(sought.isSet); \(movie.state)")
                }
                try await wait("first", for: .milliseconds(100))
                var passedOver = false
                movie.isEmpty = { buffer in
                    defer { passedOver = true }
                    return !passedOver || PreviewMovie.isEmpty(buffer)
                }
                movie.seek(to: .milliseconds(710)) {}
                let limit = ContinuousClock.now + .seconds(6)
                while !passedOver, ContinuousClock.now < limit {
                    _ = movie.frame(forHostTime: CACurrentMediaTime())
                    await Task.yield()
                }
                if !passedOver { worst = 6 }
                try await wait("second", for: .milliseconds(time))
                longest = max(longest, worst)
                if worst > 1.5 {
                    slow += 1
                    print("PROBE slow round \(rounds) at \(time), worst \(worst)")
                    for line in lines { print("PROBE   \(line)") }
                }
                if rounds == 1 { for line in lines { print("PROBE one  \(line)") } }
                if rounds % 100 == 0 { print("PROBE \(rounds) rounds, \(slow) slow, longest \(longest)") }
            }
        }
        print("PROBE end: \(rounds) rounds, \(slow) slow, longest \(longest)")
    }

    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }
}

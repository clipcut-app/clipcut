import Dispatch
import Foundation
import Synchronization

/// Lets a command clean up when it is told to stop: with Control-C, by closing its
/// terminal, or with `kill`. Told a second time, the program ends at once: a disk that has
/// stopped answering can keep it from ever cleaning up.
final class StopSignals {
    /// The signal that came, or 0.
    private final class Received: Sendable {
        let number = Atomic<Int32>(0)
    }

    private let received = Received()
    private var sources: [any DispatchSourceSignal] = []

    /// `stop` is called on a thread of its own when a signal comes.
    init(stop: @escaping @Sendable () -> Void) {
        for number in [SIGINT, SIGTERM, SIGHUP] {
            // One that is already ignored stays so: `nohup` and scripts rely on it.
            guard !Self.isIgnored(signal(number, SIG_IGN)) else { continue }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { @Sendable [received] in
                received.number.store(number, ordering: .relaxed)
                signal(number, SIG_DFL)
                stop()
            }
            source.resume()
            sources.append(source)
        }
    }

    /// Ends the program with the signal that came, if one did. A shell then knows it was
    /// stopped, and does not go on to the next command in a loop.
    func endIfStopped() {
        let number = received.number.load(ordering: .relaxed)
        guard number != 0 else { return }
        raise(number)
    }

    /// Handlers can't be compared in Swift. They are addresses, and `SIG_IGN` is one of a kind.
    private static func isIgnored<Handler>(_ handler: Handler) -> Bool {
        withUnsafeBytes(of: handler) { $0.load(as: Int.self) } == withUnsafeBytes(of: SIG_IGN) { $0.load(as: Int.self) }
    }
}

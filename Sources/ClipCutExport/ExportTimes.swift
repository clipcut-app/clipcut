/// How long an export spent on each step, to tell which one a slow export waits for.
///
/// For one export, on the queue it runs on.
final class ExportTimes: CustomStringConvertible {
    enum Step: String, CaseIterable {
        /// The project's pointer events, the arrow, the shader and the encoder, before the first frame.
        case preparing
        /// Decoding the recording.
        case reading
        /// Until the GPU has finished a frame.
        case drawing
        /// Looking whether a finished frame is in its buffer.
        case checking
        /// Getting a buffer from the encoder, and waiting until it takes the frame.
        case encoding
        /// Completing the video after its last frame.
        case finishing
        /// Flushing the file to the disk and giving it its name.
        case moving
    }

    private let started = ContinuousClock.now
    private var spent: [Step: Duration] = [:]
    /// The part of `drawing` that the GPU was at work.
    private var onGPU = Duration.zero

    /// Adds the time since `start` to `step`.
    func add(_ step: Step, since start: ContinuousClock.Instant) { add(step, ContinuousClock.now - start) }

    func add(_ step: Step, _ time: Duration) { spent[step, default: .zero] += time }

    func addGPU(seconds: Double) {
        // Metal gives 0 for both ends of a frame it did not time.
        if seconds > 0 { onGPU += .seconds(seconds) }
    }

    /// The steps one after the other. What is missing from the whole is the time in between.
    var description: String {
        let steps = Step.allCases.map { step in
            let time = "\(step.rawValue) \(Self.seconds(spent[step, default: .zero]))"
            return step == .drawing ? "\(time) (GPU \(Self.seconds(onGPU)))" : time
        }
        return steps.joined(separator: ", ")
    }

    /// What the log says of an export that saved `result`. It holds times, sizes and counts only.
    func summary(of result: ExportResult, recording: (width: Int, height: Int), framesRead: Int) -> String {
        "\(result.frameCount) frames, \(result.width)x\(result.height) at \(result.framesPerSecond) a second, "
            + "from \(framesRead) frames read, \(recording.width)x\(recording.height), "
            + "in \(Self.seconds(ContinuousClock.now - started)) s: \(self)"
    }

    /// In hundredths, with a point in every language.
    private static func seconds(_ time: Duration) -> String {
        let hundredths = Int((time / .milliseconds(10)).rounded())
        return "\(hundredths / 100).\(hundredths % 100 < 10 ? "0" : "")\(hundredths % 100)"
    }
}

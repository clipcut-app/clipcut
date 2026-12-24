import ClipCutCapture
import ClipCutCore
import ClipCutExport
import ClipCutRender
import CoreVideo
import Foundation
import Metal

/// Times what a person waits for, on a 4K recording from the synthetic source.
///
///     clipcut-benchmarks record <package>   makes the recording
///     clipcut-benchmarks export <package>   saves it as an MP4
///     clipcut-benchmarks preview            draws frames as the editor's preview does
///
/// `export` and `preview` print one line of JSON: a number for each measurement, lower is
/// better. scripts/compare-benchmarks.py runs two builds of this in turn.
enum Fixture {
    static let width = 3840
    static let height = 2160
    static let framesPerSecond = 60
    /// Ten seconds: long enough for memory that grows with each frame to show.
    static let frameCount = 600
}

struct Failure: Error, CustomStringConvertible {
    var description: String
}

func milliseconds(_ body: () throws -> Void) rethrows -> Double {
    let time = try ContinuousClock().measure(body)
    return time / .milliseconds(1)
}

/// The most memory this process has had, as Activity Monitor counts it.
func peakMegabytes() throws -> Double {
    var usage = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
    }
    guard status == 0 else { throw Failure(description: "could not read this process's memory") }
    return Double(usage.ri_lifetime_max_phys_footprint) / 1_000_000
}

func report(_ measurements: [String: Double]) throws {
    let line = try JSONSerialization.data(withJSONObject: measurements, options: .sortedKeys)
    print(String(decoding: line, as: UTF8.self))
}

func record(to package: URL) async throws {
    let source = try SyntheticCaptureSource(
        .init(
            width: Fixture.width, height: Fixture.height, framesPerSecond: Fixture.framesPerSecond,
            frameCount: Fixture.frameCount))
    let outcome = try await Recorder.record(source, to: package, settings: .init(dropsFramesWhenBusy: false))
    guard outcome.writtenFrames == Fixture.frameCount else { throw Failure(description: "frames are missing") }
}

func export(_ package: URL) async throws {
    let project = try ProjectFile.load(package: package)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    var settings = ExportSettings()
    settings.savesWithoutArrow = true
    let start = ContinuousClock.now
    _ = try await Exporter.export(project, in: package, toFolder: folder, name: "benchmark", settings: settings)
    let time = ContinuousClock.now - start
    try report(["export, seconds": time / .seconds(1), "export, peak MB": peakMegabytes()])
}

/// The time from a decoded frame to a finished picture, as large as the editor shows it.
func preview() throws {
    let device = try RenderDevice()
    let compositor = try Compositor(device: device)
    let textures = try FrameTextures(device: device.device)
    let target = try compositor.makeTarget(width: 1600, height: 900)
    let plan = CompositionPlan(
        project: Project(
            recording: Recording(video: "none.mov", pixelWidth: Fixture.width, pixelHeight: Fixture.height),
            duration: MediaTime(nanoseconds: 1_000_000_000)))
    let attributes: [String: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    var made: CVPixelBuffer?
    CVPixelBufferCreate(
        nil, Fixture.width, Fixture.height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &made)
    guard let buffer = made else { throw Failure(description: "no buffer for a frame") }

    var times: [Double] = []
    for _ in 0..<300 {
        try times.append(
            milliseconds {
                guard let commands = device.queue.makeCommandBuffer() else {
                    throw Failure(description: "no command buffer")
                }
                let frame = try textures.texture(for: buffer)
                try compositor.encode(plan, frame: frame.texture, at: .zero, into: target, on: commands)
                commands.commit()
                commands.waitUntilCompleted()
                if let error = commands.error { throw error }
                withExtendedLifetime(frame) {}
            })
    }
    times.sort()
    try report(["preview frame, median ms": times[times.count / 2]])
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch (arguments.first, arguments.count) {
    case ("record", 2): try await record(to: URL(fileURLWithPath: arguments[1]))
    case ("export", 2): try await export(URL(fileURLWithPath: arguments[1]))
    case ("preview", 1): try preview()
    default: throw Failure(description: "usage: clipcut-benchmarks record|export <package>, or preview")
    }
} catch {
    FileHandle.standardError.write(Data("clipcut-benchmarks: \(error)\n".utf8))
    exit(1)
}

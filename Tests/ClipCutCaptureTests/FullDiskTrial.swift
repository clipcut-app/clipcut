import AVFoundation
import ClipCutCore
import CoreVideo
import Foundation
import Synchronization
import Testing

@testable import ClipCutCapture

/// Records onto a small disk until it is full. Prints numbers only.
@Suite(.serialized) struct FullDiskTrial {
    struct Run: Sendable, CustomStringConvertible {
        var system: String
        var film: String
        /// Seconds from the moment the disk is full to Stop, or nil to let the writing fail.
        var stopAfter: Double?
        var description: String {
            "FULL \(system), \(film) film, \(stopAfter.map { "stopped \($0) s after full" } ?? "not stopped")"
        }
    }

    static let runs: [Run] = ["APFS", "HFS+", "ExFAT"].flatMap { system in
        [
            Run(system: system, film: "busy", stopAfter: 0), Run(system: system, film: "busy", stopAfter: 0),
            Run(system: system, film: "busy", stopAfter: 0.7), Run(system: system, film: "busy", stopAfter: nil),
            Run(system: system, film: "plain", stopAfter: 0), Run(system: system, film: "plain", stopAfter: nil),
        ]
    }

    @Test(arguments: runs) func untilFull(_ run: Run) async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "full-\(UUID().uuidString)")
        let mount = base.appending(path: "mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let image = base.appending(path: "disk.dmg")
        #expect(
            tool("/usr/bin/hdiutil", "create", "-size", "200m", "-fs", run.system, "-volname", "Full", image.path) == 0)
        #expect(tool("/usr/bin/hdiutil", "attach", "-nobrowse", "-mountpoint", mount.path, image.path) == 0)
        defer {
            _ = tool("/usr/bin/hdiutil", "detach", "-force", mount.path)
            try? FileManager.default.removeItem(at: base)
        }
        let package = mount.appending(path: "Full.clipcut")
        let movie = package.appending(path: "media/screen.mov")
        let source = BusySource(
            inner: try SyntheticCaptureSource(
                .init(
                    width: 1280, height: 720, framesPerSecond: 30, frameCount: 1_500,
                    pointerEvents: (0..<2000).map {
                        InputEvent(time: .milliseconds(Int64($0) * 20), kind: .move(x: Double($0 % 1200), y: 100))
                    }, pacing: .realTime)), isBusy: run.film == "busy")
        let isFull = Atomic(false)
        let filling = Thread { [self] in
            Thread.sleep(forTimeInterval: 7)
            let filler = open(mount.appending(path: "filler").path, O_WRONLY | O_CREAT, 0o600)
            let block = [UInt8](repeating: 7, count: 8 << 20)
            var size = block.count
            while size >= 4096 {
                if free(mount) < size || write(filler, block, size) != size { size /= 2 }
            }
            fsync(filler)
            say("\(run): filled, free \(free(mount)), movie \(bytes(movie))")
            isFull.store(true, ordering: .sequentiallyConsistent)
            close(filler)
        }
        filling.start()
        if let after = run.stopAfter {
            Task {
                while !isFull.load(ordering: .sequentiallyConsistent) { try await Task.sleep(for: .milliseconds(5)) }
                try await Task.sleep(for: .seconds(after))
                await source.stop()
            }
        }
        let began = ContinuousClock.now
        let ended = await Limited.run(for: .seconds(60)) { () async -> String in
            do {
                let outcome = try await Recorder.record(
                    source, to: package, settings: .init(dropsFramesWhenBusy: true))
                return "whole, \(outcome.project.timeline.sourceDuration.seconds) s"
            } catch {
                return "\(error)"
            }
        }
        say("\(run): after \(ContinuousClock.now - began) \(ended ?? "STILL RECORDING"), movie \(bytes(movie)), free \(free(mount))")
        if ended?.hasPrefix("whole") != true {
            do {
                let project = try await RecordingRecovery.recover(package)
                say("\(run): RECOVERED \(project.timeline.sourceDuration.seconds) s, events \(project.recording.events ?? "none")")
            } catch {
                say("\(run): NOT RECOVERED \(error), free \(free(mount))")
            }
        }
        say("\(run): plays \(await frames(movie)) frames, project \(bytes(package.appending(path: "project.json")))")
    }

    /// Decodes the whole movie.
    private func frames(_ url: URL) async -> String {
        do {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { return "no" }
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track,
                outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            reader.startReading()
            var count = 0
            while output.copyNextSampleBuffer() != nil { count += 1 }
            return "\(count) (\(reader.status == .completed ? "to the end" : "stopped: \(String(describing: reader.error))"))"
        } catch {
            return "no (\(error))"
        }
    }

    private func bytes(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? -1
    }

    private func say(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }

    private func free(_ url: URL) -> Int {
        var info = statfs()
        guard statfs(url.path, &info) == 0 else { return -1 }
        return Int(info.f_bavail) * Int(info.f_bsize)
    }

    private func tool(_ tool: String, _ arguments: String...) -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

/// Synthetic frames painted over with new noise each time, which no encoder makes small.
struct BusySource: CaptureSource {
    let inner: SyntheticCaptureSource
    let isBusy: Bool
    static let noise: [UInt8] = (0..<(8 << 20)).map { _ in .random(in: 0...255) }

    func start() async throws(CaptureError) -> Samples { Samples(inner: try await inner.start(), isBusy: isBusy) }
    func stop() async { await inner.stop() }

    struct Samples: AsyncSequence, Sendable {
        typealias Element = CaptureSample
        typealias Failure = CaptureError
        let inner: SyntheticCaptureSource.Samples
        let isBusy: Bool
        func makeAsyncIterator() -> Iterator { Iterator(inner: inner.makeAsyncIterator(), isBusy: isBusy) }

        struct Iterator: AsyncIteratorProtocol {
            var inner: SyntheticCaptureSource.Samples.AsyncIterator
            let isBusy: Bool
            mutating func next() async throws(CaptureError) -> CaptureSample? {
                let sample = try await inner.next()
                if isBusy, case .frame(let frame)? = sample { BusySource.paint(frame.pixelBuffer) }
                return sample
            }
        }
    }

    static func paint(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let size = min(CVPixelBufferGetDataSize(buffer), noise.count / 2)
        noise.withUnsafeBytes { _ = memcpy(base, $0.baseAddress! + Int.random(in: 0..<(noise.count / 2)), size) }
    }
}
